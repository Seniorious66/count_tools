import 'dart:async';
import 'dart:convert';
import 'package:sqflite/sqflite.dart';
import '../domain/live_event_contract.dart';
import 'catalog_contract.dart';
import 'catalog_schema.dart';
import 'catalog_store.dart';
import 'event_schema.dart';
import 'record_store.dart';

class LiveEventStore {
  LiveEventStore(this.database, {DateTime Function()? clock})
    : clock = clock ?? DateTime.now;

  final Future<Database> Function() database;
  final DateTime Function() clock;

  static final _changes = StreamController<void>.broadcast();
  static Stream<void> get changes => _changes.stream;
  static void invalidateReads() {
    if (!_changes.isClosed) _changes.add(null);
  }

  Future<List<LiveEvent>> listEvents() async {
    final db = await database();
    return db.transaction((tx) async {
      final eventRows = await tx.query(
        LiveEventSchema.events,
        orderBy: "COALESCE(occurred_on, '') DESC, created_at DESC, id DESC",
      );
      final slotRows = await tx.query(
        LiveEventSchema.slots,
        orderBy: 'event_id, sort_order, id',
      );
      final byEvent = <String, List<LiveEventSlot>>{};
      for (final row in slotRows) {
        final slot = LiveEventSlot.fromRow(row);
        (byEvent[slot.eventId] ??= []).add(slot);
      }
      return [
        for (final row in eventRows)
          LiveEvent.fromRow(row, slots: byEvent[row['id'] as String] ?? const []),
      ];
    });
  }

  Future<LiveEvent?> getEvent(String id) async {
    final db = await database();
    return db.transaction((tx) async {
      final rows = await tx.query(
        LiveEventSchema.events,
        where: 'id=?',
        whereArgs: [id],
      );
      if (rows.isEmpty) return null;
      final slotRows = await tx.query(
        LiveEventSchema.slots,
        where: 'event_id=?',
        whereArgs: [id],
        orderBy: 'sort_order, id',
      );
      return LiveEvent.fromRow(
        rows.single,
        slots: slotRows.map(LiveEventSlot.fromRow).toList(),
      );
    });
  }

  Future<Map<String, GroupMeta>> listGroupMeta() async {
    final db = await database();
    final rows = await db.query(LiveEventSchema.groupMeta);
    return {for (final r in rows) r['group_id'] as String: GroupMeta.fromRow(r)};
  }

  /// Sets or clears the user's manual 3-letter (or custom) group abbreviation.
  Future<void> setGroupShortName(String groupId, String? shortName) async {
    final db = await database();
    final cleaned = shortName?.trim();
    final normalized = (cleaned == null || cleaned.isEmpty) ? null : cleaned;
    final stamp = actionStamp(clock());
    await db.transaction((tx) async {
      final existing = await tx.query(
        LiveEventSchema.groupMeta,
        where: 'group_id=?',
        whereArgs: [groupId],
      );
      if (existing.isEmpty) {
        await tx.insert(LiveEventSchema.groupMeta, {
          'group_id': groupId,
          'short_name': normalized,
          'origin': 'manual',
          'source_event_id': null,
          'updated_at': stamp,
        });
      } else {
        await tx.update(
          LiveEventSchema.groupMeta,
          {'short_name': normalized, 'updated_at': stamp},
          where: 'group_id=?',
          whereArgs: [groupId],
        );
      }
    });
    RecordStore.invalidateReads();
    invalidateReads();
  }

  /// Creates or updates/reparses a live event and its timetable slots in one
  /// atomic transaction. Automatically fuzzy-matches performing groups, creates
  /// missing groups via the immutable CatalogSchema audit chain, and cleans up
  /// unreferenced orphan auto-created groups on update/reparse.
  Future<LiveEvent> saveEvent(
    LiveEventDraft draft, {
    String? eventId,
    String? operationId,
    bool autoCreateGroups = true,
    String action = 'create',
  }) async {
    final title = draft.title.trim();
    if (title.isEmpty) throw const FormatException('活动名称不能为空');
    final opId = (operationId != null && operationId.trim().isNotEmpty)
        ? operationId.trim()
        : newOperationId();
    final priceRaw =
        draft.ticketPriceRaw == null || draft.ticketPriceRaw!.trim().isEmpty
        ? null
        : validateDecimalAmount(draft.ticketPriceRaw!);
    final occurredOn =
        draft.occurredOn == null || draft.occurredOn!.trim().isEmpty
        ? null
        : draft.occurredOn!.trim();

    final db = await database();
    final saved = await db.transaction((tx) async {
      final stamp = actionStamp(clock());
      Map<String, Object?>? beforeEvent;
      List<Map<String, Object?>> beforeSlots = const [];
      final targetId = eventId ?? newOperationId();

      if (eventId != null) {
        final rows = await tx.query(
          LiveEventSchema.events,
          where: 'id=?',
          whereArgs: [eventId],
        );
        if (rows.isEmpty) throw StateError('偶活场次不存在');
        beforeEvent = rows.single;
        beforeSlots = await tx.query(
          LiveEventSchema.slots,
          where: 'event_id=?',
          whereArgs: [eventId],
          orderBy: 'sort_order, id',
        );
      }

      final revision = beforeEvent == null
          ? 1
          : (beforeEvent['revision'] as int) + 1;

      final eventRow = <String, Object?>{
        'id': targetId,
        'title': title,
        'occurred_on': occurredOn,
        'venue': _nullIfBlank(draft.venue),
        'open_time': _nullIfBlank(draft.openTime),
        'start_time': _nullIfBlank(draft.startTime),
        'poster_thumb_path':
            draft.posterThumbPath ?? beforeEvent?['poster_thumb_path'],
        'poster_original_path':
            draft.posterOriginalPath ?? beforeEvent?['poster_original_path'],
        'poster_remote_ref':
            draft.posterRemoteRef ?? beforeEvent?['poster_remote_ref'],
        'poster_archived_at':
            draft.posterArchivedAt ?? beforeEvent?['poster_archived_at'],
        'interested': draft.interested ? 1 : 0,
        'ticket_purchased': draft.ticketPurchased ? 1 : 0,
        'ticket_price_raw': priceRaw,
        'attended': draft.attended ? 1 : 0,
        'parse_model_label':
            draft.parseModelLabel ?? beforeEvent?['parse_model_label'],
        'note': _nullIfBlank(draft.note),
        'created_at': beforeEvent == null ? stamp : beforeEvent['created_at'],
        'updated_at': stamp,
        'revision': revision,
        'ext_json': beforeEvent?['ext_json'],
      };

      if (beforeEvent == null) {
        await tx.insert(LiveEventSchema.events, eventRow);
      } else {
        await tx.update(
          LiveEventSchema.events,
          eventRow,
          where: 'id=?',
          whereArgs: [targetId],
        );
        await tx.delete(
          LiveEventSchema.slots,
          where: 'event_id=?',
          whereArgs: [targetId],
        );
      }

      // Load current catalog groups & meta for fuzzy matching / auto creation.
      final existingGroups = (await tx.query(
        CatalogKind.group.table,
        orderBy: 'created_at, id',
      )).map(CatalogEntity.fromRow).toList();
      final metaRows = await tx.query(LiveEventSchema.groupMeta);
      final metaByGroupId = {
        for (final r in metaRows) r['group_id'] as String: GroupMeta.fromRow(r),
      };

      // Sort slots chronologically by extended start minutes while keeping
      // original order for ties or undated slots.
      final indexedDrafts = [
        for (var i = 0; i < draft.slots.length; i++) (i, draft.slots[i]),
      ]..sort((a, b) {
        final am = a.$2.liveStartMin;
        final bm = b.$2.liveStartMin;
        if (am != null && bm != null && am != bm) return am.compareTo(bm);
        if (am != null && bm == null) return -1;
        if (am == null && bm != null) return 1;
        return a.$1.compareTo(b.$1);
      });

      final builtSlots = <LiveEventSlot>[];
      for (var i = 0; i < indexedDrafts.length; i++) {
        final s = indexedDrafts[i].$2;
        final cleanRaw = s.rawName.trim();
        if (cleanRaw.isEmpty) continue;
        String? resolvedGroupId = s.groupId;
        var matchKind = LiveEventMatchKind.none;

        if (s.kind == LiveEventSlotKind.group) {
          if (resolvedGroupId != null) {
            matchKind = LiveEventMatchKind.manual;
          } else {
            final matched = matchExistingGroup(
              cleanRaw,
              existingGroups,
              metaByGroupId: metaByGroupId,
            );
            if (matched != null) {
              resolvedGroupId = matched.id;
              matchKind = LiveEventMatchKind.matched;
              if (!matched.active) {
                final reactivated = await _editGroupAudited(
                  tx,
                  original: matched,
                  name: matched.knownName ?? matched.name,
                  active: true,
                  stamp: stamp,
                  opId: '$opId:reactivate:$i',
                );
                final idx = existingGroups.indexWhere((g) => g.id == matched.id);
                if (idx >= 0) existingGroups[idx] = reactivated;
              }
            } else if (autoCreateGroups) {
              final created = await _createGroupAudited(
                tx,
                name: cleanRaw,
                stamp: stamp,
                opId: '$opId:group:$i',
              );
              existingGroups.add(created);
              final meta = GroupMeta(
                groupId: created.id,
                origin: 'event_parse',
                sourceEventId: targetId,
                updatedAt: stamp,
              );
              await tx.insert(LiveEventSchema.groupMeta, meta.toRow());
              metaByGroupId[created.id] = meta;
              resolvedGroupId = created.id;
              matchKind = LiveEventMatchKind.autoCreated;
            }
          }
        }

        final slot = LiveEventSlot(
          id: s.id ?? newOperationId(),
          eventId: targetId,
          sortOrder: i,
          kind: s.kind,
          rawName: cleanRaw,
          groupId: s.kind == LiveEventSlotKind.interlude
              ? null
              : resolvedGroupId,
          matchKind: s.kind == LiveEventSlotKind.interlude
              ? LiveEventMatchKind.none
              : matchKind,
          liveStartMin: s.liveStartMin,
          liveEndMin: s.liveEndMin,
          meetStartMin: s.meetStartMin,
          meetEndMin: s.meetEndMin,
          starred: s.starred,
        );
        await tx.insert(LiveEventSchema.slots, slot.toRow());
        builtSlots.add(slot);
      }

      if (beforeEvent != null) {
        await _cleanupOrphanAutoGroups(
          tx,
          sourceEventId: targetId,
          stamp: stamp,
          opPrefix: '$opId:cleanup',
        );
      }

      final revAction = beforeEvent == null
          ? 'create'
          : (action == 'reparse' ? 'reparse' : 'update');
      await tx.insert(LiveEventSchema.revisions, {
        'event_id': targetId,
        'operation_id': opId,
        'action': revAction,
        'before_json': beforeEvent == null
            ? null
            : jsonEncode({'event': beforeEvent, 'slots': beforeSlots}),
        'after_json': jsonEncode({
          'event': eventRow,
          'slots': builtSlots.map((s) => s.toRow()).toList(),
        }),
        'created_at': stamp,
      });

      return LiveEvent.fromRow(eventRow, slots: builtSlots);
    });

    RecordStore.invalidateReads();
    invalidateReads();
    return saved;
  }

  Future<LiveEvent> updateEventStatus(
    String eventId, {
    bool? interested,
    bool? ticketPurchased,
    String? ticketPriceRaw,
    bool clearTicketPrice = false,
    bool? attended,
  }) async {
    final current = await getEvent(eventId);
    if (current == null) throw StateError('偶活场次不存在');
    final nextPrice = clearTicketPrice
        ? null
        : (ticketPriceRaw ?? current.ticketPriceRaw);
    return saveEvent(
      LiveEventDraft(
        title: current.title,
        occurredOn: current.occurredOn,
        venue: current.venue,
        openTime: current.openTime,
        startTime: current.startTime,
        posterThumbPath: current.posterThumbPath,
        posterOriginalPath: current.posterOriginalPath,
        posterRemoteRef: current.posterRemoteRef,
        posterArchivedAt: current.posterArchivedAt,
        interested: interested ?? current.interested,
        ticketPurchased: ticketPurchased ?? current.ticketPurchased,
        ticketPriceRaw: nextPrice,
        attended: attended ?? current.attended,
        parseModelLabel: current.parseModelLabel,
        note: current.note,
        slots: [
          for (final s in current.slots)
            LiveEventSlotDraft(
              id: s.id,
              rawName: s.rawName,
              kind: s.kind,
              groupId: s.groupId,
              liveStartMin: s.liveStartMin,
              liveEndMin: s.liveEndMin,
              meetStartMin: s.meetStartMin,
              meetEndMin: s.meetEndMin,
              starred: s.starred,
            ),
        ],
      ),
      eventId: eventId,
      autoCreateGroups: false,
      action: 'update',
    );
  }

  Future<void> toggleSlotStar(String eventId, String slotId, bool starred) async {
    final db = await database();
    await db.update(
      LiveEventSchema.slots,
      {'starred': starred ? 1 : 0},
      where: 'id=? AND event_id=?',
      whereArgs: [slotId, eventId],
    );
    invalidateReads();
  }

  Future<void> clearOriginalPosterPath(String eventId) async {
    final db = await database();
    await db.update(
      LiveEventSchema.events,
      {'poster_original_path': null, 'updated_at': actionStamp(clock())},
      where: 'id=?',
      whereArgs: [eventId],
    );
    invalidateReads();
  }

  Future<void> markPosterArchived(
    String eventId, {
    required String remoteRef,
    required String archivedAt,
  }) async {
    final db = await database();
    await db.update(
      LiveEventSchema.events,
      {
        'poster_remote_ref': remoteRef,
        'poster_archived_at': archivedAt,
        'updated_at': actionStamp(clock()),
      },
      where: 'id=?',
      whereArgs: [eventId],
    );
    invalidateReads();
  }

  Future<List<String>> listActiveGroupNames() async {
    final db = await database();
    final rows = await db.query(
      CatalogKind.group.table,
      columns: ['name'],
      where: 'active=1',
      orderBy: 'updated_at DESC, name ASC',
    );
    return [
      for (final row in rows)
        if ((row['name'] as String?)?.trim().isNotEmpty == true)
          (row['name'] as String).trim(),
    ];
  }

  /// Deletes an event and deactivates any orphan auto-created catalog groups
  /// that have no members, tickets, or other event slot references.
  Future<int> deleteEvent(String eventId, {String? operationId}) async {
    final opId = (operationId != null && operationId.trim().isNotEmpty)
        ? operationId.trim()
        : newOperationId();
    final db = await database();
    final cleaned = await db.transaction((tx) async {
      final rows = await tx.query(
        LiveEventSchema.events,
        where: 'id=?',
        whereArgs: [eventId],
      );
      if (rows.isEmpty) return 0;
      final slots = await tx.query(
        LiveEventSchema.slots,
        where: 'event_id=?',
        whereArgs: [eventId],
      );
      final stamp = actionStamp(clock());
      await tx.delete(
        LiveEventSchema.slots,
        where: 'event_id=?',
        whereArgs: [eventId],
      );
      await tx.delete(
        LiveEventSchema.events,
        where: 'id=?',
        whereArgs: [eventId],
      );
      await tx.insert(LiveEventSchema.revisions, {
        'event_id': eventId,
        'operation_id': opId,
        'action': 'delete',
        'before_json': jsonEncode({'event': rows.single, 'slots': slots}),
        'after_json': null,
        'created_at': stamp,
      });
      return _cleanupOrphanAutoGroups(
        tx,
        sourceEventId: eventId,
        stamp: stamp,
        opPrefix: '$opId:cleanup',
      );
    });
    RecordStore.invalidateReads();
    invalidateReads();
    return cleaned;
  }

  Future<CatalogEntity> _createGroupAudited(
    Transaction tx, {
    required String name,
    required String stamp,
    required String opId,
  }) async {
    final cleaned = name.trim();
    final id = newOperationId();
    final row = <String, Object?>{
      'id': id,
      'name': cleaned,
      'active': 1,
      'created_at': stamp,
      'updated_at': stamp,
      'revision': 1,
      'source': 'user',
      'ext': null,
    };
    final request = jsonEncode({
      'kind': CatalogKind.group.name,
      'action': 'create',
      'id': null,
      'revision': null,
      'name': cleaned,
      'active': true,
    });
    final afterJson = encodeSqlRow(row);
    await tx.insert(CatalogKind.group.table, row);
    await tx.insert(CatalogSchema.operations, {
      'id': opId,
      'kind': CatalogKind.group.name,
      'entity_id': id,
      'request_json': request,
      'result_json': afterJson,
      'created_at': stamp,
    });
    await tx.insert(CatalogSchema.history, {
      'kind': CatalogKind.group.name,
      'entity_id': id,
      'operation_id': opId,
      'before_json': null,
      'after_json': afterJson,
      'created_at': stamp,
    });
    return CatalogEntity.fromRow(row);
  }

  Future<CatalogEntity> _editGroupAudited(
    Transaction tx, {
    required CatalogEntity original,
    required String name,
    required bool active,
    required String stamp,
    required String opId,
  }) async {
    final rows = await tx.query(
      CatalogKind.group.table,
      where: 'id=?',
      whereArgs: [original.id],
    );
    final before = rows.single;
    final safeStamp = stamp.compareTo(before['updated_at'] as String) < 0
        ? before['updated_at'] as String
        : stamp;
    final after = <String, Object?>{
      ...before,
      'name': name.trim(),
      'active': active ? 1 : 0,
      'updated_at': safeStamp,
      'revision': (before['revision'] as int) + 1,
    };
    final request = jsonEncode({
      'kind': CatalogKind.group.name,
      'action': 'edit',
      'id': original.id,
      'revision': before['revision'],
      'name': name.trim(),
      'active': active,
    });
    final afterJson = encodeSqlRow(after);
    await tx.update(
      CatalogKind.group.table,
      after,
      where: 'id=?',
      whereArgs: [original.id],
    );
    await tx.insert(CatalogSchema.operations, {
      'id': opId,
      'kind': CatalogKind.group.name,
      'entity_id': original.id,
      'request_json': request,
      'result_json': afterJson,
      'created_at': safeStamp,
    });
    await tx.insert(CatalogSchema.history, {
      'kind': CatalogKind.group.name,
      'entity_id': original.id,
      'operation_id': opId,
      'before_json': encodeSqlRow(before),
      'after_json': afterJson,
      'created_at': safeStamp,
    });
    return CatalogEntity.fromRow(after);
  }

  Future<int> _cleanupOrphanAutoGroups(
    Transaction tx, {
    required String sourceEventId,
    required String stamp,
    required String opPrefix,
  }) async {
    final candidates = await tx.query(
      LiveEventSchema.groupMeta,
      where: "origin='event_parse' AND source_event_id=?",
      whereArgs: [sourceEventId],
    );
    var deactivated = 0;
    for (var i = 0; i < candidates.length; i++) {
      final groupId = candidates[i]['group_id'] as String;
      final slotRefs = Sqflite.firstIntValue(
        await tx.rawQuery(
          'SELECT COUNT(*) FROM ${LiveEventSchema.slots} WHERE group_id=?',
          [groupId],
        ),
      );
      if ((slotRefs ?? 0) > 0) continue;

      final memberRefs = Sqflite.firstIntValue(
        await tx.rawQuery(
          'SELECT COUNT(*) FROM cheki_members WHERE group_id=?',
          [groupId],
        ),
      );
      if ((memberRefs ?? 0) > 0) continue;

      final ticketDefs = await tx.query(
        'cheki_ticket_objects',
        columns: ['information_json'],
        where: "kind='definition'",
      );
      final hasTicketRef = ticketDefs.any((row) {
        final raw = row['information_json'];
        if (raw is! String) return false;
        try {
          final decoded = jsonDecode(raw);
          return decoded is Map && decoded['group_id'] == groupId;
        } catch (_) {
          return false;
        }
      });
      if (hasTicketRef) continue;

      final groupRows = await tx.query(
        CatalogKind.group.table,
        where: 'id=?',
        whereArgs: [groupId],
      );
      if (groupRows.isEmpty) continue;
      final entity = CatalogEntity.fromRow(groupRows.single);
      if (!entity.active) continue;
      await _editGroupAudited(
        tx,
        original: entity,
        name: entity.knownName ?? entity.name,
        active: false,
        stamp: stamp,
        opId: '$opPrefix:$i',
      );
      deactivated++;
    }
    return deactivated;
  }

  String? _nullIfBlank(String? value) {
    if (value == null) return null;
    final t = value.trim();
    return t.isEmpty ? null : t;
  }
}
