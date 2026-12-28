import 'dart:math' as math;
import '../data/catalog_contract.dart';
import 'record_contract.dart';

/// Extended 24h+ clock helpers (DEC-103).
///
/// An event belongs to a single start day (`occurredOn`). Times after midnight
/// continue accumulating hours without resetting (e.g. `24:15`, `25:30`,
/// `28:00`, day-3 `49:30`). Stored as integer minutes offset from 00:00 of the
/// event's start day.
int? parseExtendedMinutes(String? raw) {
  if (raw == null) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final match = RegExp(r'^(\d{1,2}):([0-5]\d)$').firstMatch(trimmed);
  if (match == null) return null;
  final hours = int.parse(match.group(1)!);
  final mins = int.parse(match.group(2)!);
  return hours * 60 + mins;
}

String formatExtendedMinutes(int minutes) {
  if (minutes < 0) {
    throw ArgumentError.value(minutes, 'minutes', '分钟数不能为负');
  }
  final hours = minutes ~/ 60;
  final mins = minutes % 60;
  return '${hours.toString().padLeft(2, '0')}:${mins.toString().padLeft(2, '0')}';
}

String formatExtendedRange(int? startMin, int? endMin) {
  if (startMin == null && endMin == null) return '';
  if (startMin != null && endMin != null) {
    return '${formatExtendedMinutes(startMin)}–${formatExtendedMinutes(endMin)}';
  }
  return formatExtendedMinutes((startMin ?? endMin)!);
}

enum LiveEventSlotKind {
  group('group'),
  interlude('interlude');

  const LiveEventSlotKind(this.wire);
  final String wire;
  static LiveEventSlotKind parse(Object? raw) => values.singleWhere(
    (k) => k.wire == raw,
    orElse: () => throw const FormatException('偶活时段类型无效'),
  );
}

enum LiveEventMatchKind {
  matched('matched'),
  autoCreated('auto_created'),
  manual('manual'),
  none('none');

  const LiveEventMatchKind(this.wire);
  final String wire;
  static LiveEventMatchKind parse(Object? raw) => values.singleWhere(
    (k) => k.wire == raw,
    orElse: () => throw const FormatException('团体匹配类型无效'),
  );
}

final class LiveEventSlot {
  LiveEventSlot({
    required this.id,
    required this.eventId,
    required this.sortOrder,
    required this.kind,
    required this.rawName,
    this.groupId,
    this.matchKind = LiveEventMatchKind.none,
    this.liveStartMin,
    this.liveEndMin,
    this.meetStartMin,
    this.meetEndMin,
    this.starred = false,
  }) {
    if (id.trim().isEmpty || rawName.trim().isEmpty) {
      throw const FormatException('偶活时段名称不能为空');
    }
    for (final v in [liveStartMin, liveEndMin, meetStartMin, meetEndMin]) {
      if (v != null && v < 0) {
        throw const FormatException('偶活时段分钟数不能为负');
      }
    }
  }

  factory LiveEventSlot.fromRow(Map<String, Object?> row) => LiveEventSlot(
    id: row['id'] as String,
    eventId: row['event_id'] as String,
    sortOrder: row['sort_order'] as int,
    kind: LiveEventSlotKind.parse(row['kind']),
    rawName: row['raw_name'] as String,
    groupId: row['group_id'] as String?,
    matchKind: LiveEventMatchKind.parse(row['match_kind']),
    liveStartMin: row['live_start_min'] as int?,
    liveEndMin: row['live_end_min'] as int?,
    meetStartMin: row['meet_start_min'] as int?,
    meetEndMin: row['meet_end_min'] as int?,
    starred: (row['starred'] as int? ?? 0) == 1,
  );

  final String id;
  final String eventId;
  final int sortOrder;
  final LiveEventSlotKind kind;
  final String rawName;
  final String? groupId;
  final LiveEventMatchKind matchKind;
  final int? liveStartMin;
  final int? liveEndMin;
  final int? meetStartMin;
  final int? meetEndMin;
  final bool starred;

  bool get isInterlude => kind == LiveEventSlotKind.interlude;
  bool get hasMeet => meetStartMin != null || meetEndMin != null;
  bool get isOver24h =>
      (liveStartMin ?? 0) >= 1440 ||
      (liveEndMin ?? 0) >= 1440 ||
      (meetStartMin ?? 0) >= 1440 ||
      (meetEndMin ?? 0) >= 1440;

  LiveEventSlot copyWith({
    String? id,
    String? eventId,
    int? sortOrder,
    LiveEventSlotKind? kind,
    String? rawName,
    String? groupId,
    bool clearGroupId = false,
    LiveEventMatchKind? matchKind,
    int? liveStartMin,
    bool clearLiveStart = false,
    int? liveEndMin,
    bool clearLiveEnd = false,
    int? meetStartMin,
    bool clearMeetStart = false,
    int? meetEndMin,
    bool clearMeetEnd = false,
    bool? starred,
  }) => LiveEventSlot(
    id: id ?? this.id,
    eventId: eventId ?? this.eventId,
    sortOrder: sortOrder ?? this.sortOrder,
    kind: kind ?? this.kind,
    rawName: rawName ?? this.rawName,
    groupId: clearGroupId ? null : (groupId ?? this.groupId),
    matchKind: matchKind ?? this.matchKind,
    liveStartMin: clearLiveStart ? null : (liveStartMin ?? this.liveStartMin),
    liveEndMin: clearLiveEnd ? null : (liveEndMin ?? this.liveEndMin),
    meetStartMin: clearMeetStart ? null : (meetStartMin ?? this.meetStartMin),
    meetEndMin: clearMeetEnd ? null : (meetEndMin ?? this.meetEndMin),
    starred: starred ?? this.starred,
  );

  Map<String, Object?> toRow() => {
    'id': id,
    'event_id': eventId,
    'sort_order': sortOrder,
    'kind': kind.wire,
    'raw_name': rawName,
    'group_id': groupId,
    'match_kind': matchKind.wire,
    'live_start_min': liveStartMin,
    'live_end_min': liveEndMin,
    'meet_start_min': meetStartMin,
    'meet_end_min': meetEndMin,
    'starred': starred ? 1 : 0,
  };
}

final class LiveEvent {
  LiveEvent({
    required this.id,
    required this.title,
    this.occurredOn,
    this.venue,
    this.openTime,
    this.startTime,
    this.posterThumbPath,
    this.posterOriginalPath,
    this.posterRemoteRef,
    this.posterArchivedAt,
    this.interested = true,
    this.ticketPurchased = false,
    this.ticketPriceRaw,
    this.attended = false,
    this.parseModelLabel,
    this.note,
    required this.createdAt,
    required this.updatedAt,
    required this.revision,
    this.extJson,
    List<LiveEventSlot> slots = const [],
  }) : slots = List.unmodifiable(slots) {
    if (id.trim().isEmpty || title.trim().isEmpty) {
      throw const FormatException('偶活名称不能为空');
    }
    if (occurredOn != null) OccurredOn.parse(occurredOn!);
    if (ticketPriceRaw != null) validateDecimalAmount(ticketPriceRaw!);
  }

  factory LiveEvent.fromRow(
    Map<String, Object?> row, {
    List<LiveEventSlot> slots = const [],
  }) => LiveEvent(
    id: row['id'] as String,
    title: row['title'] as String,
    occurredOn: row['occurred_on'] as String?,
    venue: row['venue'] as String?,
    openTime: row['open_time'] as String?,
    startTime: row['start_time'] as String?,
    posterThumbPath: row['poster_thumb_path'] as String?,
    posterOriginalPath: row['poster_original_path'] as String?,
    posterRemoteRef: row['poster_remote_ref'] as String?,
    posterArchivedAt: row['poster_archived_at'] as String?,
    interested: (row['interested'] as int? ?? 1) == 1,
    ticketPurchased: (row['ticket_purchased'] as int? ?? 0) == 1,
    ticketPriceRaw: row['ticket_price_raw'] as String?,
    attended: (row['attended'] as int? ?? 0) == 1,
    parseModelLabel: row['parse_model_label'] as String?,
    note: row['note'] as String?,
    createdAt: row['created_at'] as String,
    updatedAt: row['updated_at'] as String,
    revision: row['revision'] as int,
    extJson: row['ext_json'] as String?,
    slots: slots,
  );

  final String id;
  final String title;
  final String? occurredOn;
  final String? venue;
  final String? openTime;
  final String? startTime;
  final String? posterThumbPath;
  final String? posterOriginalPath;
  final String? posterRemoteRef;
  final String? posterArchivedAt;
  final bool interested;
  final bool ticketPurchased;
  final String? ticketPriceRaw;
  final bool attended;
  final String? parseModelLabel;
  final String? note;
  final String createdAt;
  final String updatedAt;
  final int revision;
  final String? extJson;
  final List<LiveEventSlot> slots;

  /// True if any slot crosses midnight (extended 24h+ >= 24:00) -> badge "彻夜".
  bool get isOvernight => slots.any((s) => s.isOver24h);
  int get groupCount => slots.where((s) => !s.isInterlude).length;
  int get starredCount => slots.where((s) => s.starred).length;
  bool get hasMeetSlots => slots.any((s) => s.hasMeet);
  double? get ticketPriceNumber =>
      ticketPriceRaw == null ? null : double.tryParse(ticketPriceRaw!);

  DateTime? get startDayLocal {
    if (occurredOn == null) return null;
    final parts = occurredOn!.split('-');
    if (parts.length != 3) return null;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(parts[2]);
    if (y == null || m == null || d == null) return null;
    return DateTime(y, m, d);
  }

  /// Earliest minute offset from `startDayLocal 00:00` (considering OPEN, START, and slots).
  int? get earliestMinute {
    int? best;
    void take(int? v) {
      if (v == null) return;
      if (best == null || v < best!) best = v;
    }

    take(parseExtendedMinutes(openTime));
    take(parseExtendedMinutes(startTime));
    for (final s in slots) {
      take(s.liveStartMin);
      take(s.liveEndMin);
      take(s.meetStartMin);
      take(s.meetEndMin);
    }
    return best;
  }

  /// Latest minute offset from `startDayLocal 00:00` across all slots (or START/OPEN fallback).
  int? get latestMinute {
    int? best;
    void take(int? v) {
      if (v == null) return;
      if (best == null || v > best!) best = v;
    }

    for (final s in slots) {
      take(s.liveEndMin);
      take(s.meetEndMin);
      take(s.liveStartMin);
      take(s.meetStartMin);
    }
    if (best == null) {
      take(parseExtendedMinutes(startTime));
      take(parseExtendedMinutes(openTime));
    }
    return best;
  }

  /// Latest Live-only minute (excluding Meet).
  int? get latestLiveMinute {
    int? best;
    for (final s in slots) {
      final v = s.liveEndMin ?? s.liveStartMin;
      if (v != null && (best == null || v > best)) best = v;
    }
    return best;
  }

  /// Exact cutoff timestamp when this event transitions from 未结束 -> 已结束:
  /// 04:00 AM of the calendar day AFTER the last group finishes.
  DateTime? get finishedCutoffAt {
    final day = startDayLocal;
    if (day == null) return null;
    final endMin = latestMinute ?? (23 * 60 + 59);
    final lastEnd = day.add(Duration(minutes: endMin));
    return DateTime(lastEnd.year, lastEnd.month, lastEnd.day + 1, 4, 0);
  }

  bool isFinishedAt(DateTime now) {
    final cutoff = finishedCutoffAt;
    if (cutoff == null) return false;
    return !now.isBefore(cutoff);
  }

  /// Elapsed minutes from `occurredOn 00:00` (e.g. 25*60+30 = 1530 at next-day 01:30).
  int? elapsedMinutesAt(DateTime now) {
    final day = startDayLocal;
    if (day == null) return null;
    return now.difference(day).inMinutes;
  }

  /// True while real time is inside this event's active live/meet window.
  bool isLiveActiveAt(DateTime now) {
    final elapsed = elapsedMinutesAt(now);
    final startMin = earliestMinute;
    final endMin = latestMinute;
    if (elapsed == null || startMin == null || endMin == null) return false;
    return elapsed >= startMin && elapsed <= endMin;
  }

  /// Comparable start timestamp for sorting (falls back to far-future if undated).
  DateTime get sortStartKey {
    final day = startDayLocal;
    if (day == null) return DateTime(9999, 12, 31);
    return day.add(Duration(minutes: earliestMinute ?? 0));
  }

  Map<String, Object?> toRow() => {
    'id': id,
    'title': title,
    'occurred_on': occurredOn,
    'venue': venue,
    'open_time': openTime,
    'start_time': startTime,
    'poster_thumb_path': posterThumbPath,
    'poster_original_path': posterOriginalPath,
    'poster_remote_ref': posterRemoteRef,
    'poster_archived_at': posterArchivedAt,
    'interested': interested ? 1 : 0,
    'ticket_purchased': ticketPurchased ? 1 : 0,
    'ticket_price_raw': ticketPriceRaw,
    'attended': attended ? 1 : 0,
    'parse_model_label': parseModelLabel,
    'note': note,
    'created_at': createdAt,
    'updated_at': updatedAt,
    'revision': revision,
    'ext_json': extJson,
  };
}

final class LiveEventSlotDraft {
  const LiveEventSlotDraft({
    this.id,
    required this.rawName,
    this.kind = LiveEventSlotKind.group,
    this.groupId,
    this.liveStartMin,
    this.liveEndMin,
    this.meetStartMin,
    this.meetEndMin,
    this.starred = false,
  });

  final String? id;
  final String rawName;
  final LiveEventSlotKind kind;
  final String? groupId;
  final int? liveStartMin;
  final int? liveEndMin;
  final int? meetStartMin;
  final int? meetEndMin;
  final bool starred;
}

final class LiveEventDraft {
  const LiveEventDraft({
    required this.title,
    this.occurredOn,
    this.venue,
    this.openTime,
    this.startTime,
    this.posterThumbPath,
    this.posterOriginalPath,
    this.posterRemoteRef,
    this.posterArchivedAt,
    this.interested = true,
    this.ticketPurchased = false,
    this.ticketPriceRaw,
    this.attended = false,
    this.parseModelLabel,
    this.note,
    this.slots = const [],
  });

  final String title;
  final String? occurredOn;
  final String? venue;
  final String? openTime;
  final String? startTime;
  final String? posterThumbPath;
  final String? posterOriginalPath;
  final String? posterRemoteRef;
  final String? posterArchivedAt;
  final bool interested;
  final bool ticketPurchased;
  final String? ticketPriceRaw;
  final bool attended;
  final String? parseModelLabel;
  final String? note;
  final List<LiveEventSlotDraft> slots;
}

final class GroupMeta {
  const GroupMeta({
    required this.groupId,
    this.shortName,
    this.origin = 'manual',
    this.sourceEventId,
    required this.updatedAt,
  });

  factory GroupMeta.fromRow(Map<String, Object?> row) => GroupMeta(
    groupId: row['group_id'] as String,
    shortName: row['short_name'] as String?,
    origin: row['origin'] as String? ?? 'manual',
    sourceEventId: row['source_event_id'] as String?,
    updatedAt: row['updated_at'] as String,
  );

  final String groupId;
  final String? shortName;
  final String origin;
  final String? sourceEventId;
  final String updatedAt;

  bool get isEventAutoCreated => origin == 'event_parse';

  Map<String, Object?> toRow() => {
    'group_id': groupId,
    'short_name': shortName,
    'origin': origin,
    'source_event_id': sourceEventId,
    'updated_at': updatedAt,
  };
}

String validateDecimalAmount(String raw) {
  final trimmed = raw.trim();
  if (!RegExp(r'^\d+(\.\d{1,4})?$').hasMatch(trimmed)) {
    throw const FormatException('门票金额须为非负数字');
  }
  return trimmed;
}

/// Recognizes non-group timetable interludes (e.g. 入场+换气, 跨年SP环节).
bool isLikelyInterlude(String rawName) {
  final t = rawName.trim().toLowerCase();
  if (t.isEmpty) return false;
  const keywords = [
    '入场',
    '换气',
    '换场',
    '中场',
    '休息',
    'sp环节',
    '跨年sp',
    '开场',
    '谢幕',
    '特典会',
    '终演特典',
    '抽选',
    '合影环节',
    'mc环节',
    'break',
    'intermission',
    'open',
  ];
  return keywords.any((k) => t.contains(k));
}

String _normalizeGroupKey(String text) => text
    .toLowerCase()
    .replaceAll(RegExp(r'[\s\-_·•./+()（）\[\]【】!！?？&]+'), '');

int _levenshtein(String a, String b) {
  if (a == b) return 0;
  if (a.isEmpty) return b.length;
  if (b.isEmpty) return a.length;
  var prev = List<int>.generate(b.length + 1, (i) => i);
  var curr = List<int>.filled(b.length + 1, 0);
  for (var i = 1; i <= a.length; i++) {
    curr[0] = i;
    for (var j = 1; j <= b.length; j++) {
      final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
      curr[j] = math.min(
        math.min(curr[j - 1] + 1, prev[j] + 1),
        prev[j - 1] + cost,
      );
    }
    final tmp = prev;
    prev = curr;
    curr = tmp;
  }
  return prev[b.length];
}

/// Fuzzy-matches a recognized group name against existing catalog groups.
///
/// Supports case/punctuation normalization, CJK/Latin substring overlap
/// (e.g. `碎夜瑠璃LapisLazuli` <-> `碎夜瑠璃`), manual short-name match, and
/// small Latin typo tolerance (e.g. `YUMEUTSUTSU` <-> `yemeutsutsu`).
CatalogEntity? matchExistingGroup(
  String rawName,
  List<CatalogEntity> existing, {
  Map<String, GroupMeta> metaByGroupId = const {},
}) {
  final normRaw = _normalizeGroupKey(rawName);
  if (normRaw.isEmpty) return null;

  // Prefer active groups first.
  final ordered = [
    ...existing.where((g) => g.active),
    ...existing.where((g) => !g.active),
  ];

  // 1. Exact normalized name or manual short_name match.
  for (final g in ordered) {
    final normG = _normalizeGroupKey(g.knownName ?? g.name);
    if (normG == normRaw) return g;
    final shortName = metaByGroupId[g.id]?.shortName;
    if (shortName != null && _normalizeGroupKey(shortName) == normRaw) return g;
  }

  // 2. Bilingual / substring match (e.g. 碎夜瑠璃LapisLazuli <-> 碎夜瑠璃).
  for (final g in ordered) {
    final normG = _normalizeGroupKey(g.knownName ?? g.name);
    if (normG.length >= 2 &&
        normRaw.length >= 2 &&
        (normRaw.contains(normG) || normG.contains(normRaw))) {
      return g;
    }
  }

  // 3. Edit distance <= 2 for Latin names length >= 6 (YUMEUTSUTSU <-> yemeutsutsu).
  final isAsciiRaw = RegExp(r'^[a-z0-9]+$').hasMatch(normRaw);
  if (isAsciiRaw && normRaw.length >= 6) {
    CatalogEntity? best;
    var bestDist = 3;
    for (final g in ordered) {
      final normG = _normalizeGroupKey(g.knownName ?? g.name);
      if (normG.length >= 6 && RegExp(r'^[a-z0-9]+$').hasMatch(normG)) {
        final d = _levenshtein(normRaw, normG);
        if (d < bestDist) {
          bestDist = d;
          best = g;
        }
      }
    }
    if (best != null) return best;
  }

  return null;
}

/// Splits and sorts live events:
/// - `upcoming` (not yet past next-day 04:00 after last slot): chronological ASC
/// - `finished` (past next-day 04:00 after last slot): reverse chronological DESC
({List<LiveEvent> upcoming, List<LiveEvent> finished}) sortLiveEventsForDisplay(
  List<LiveEvent> events,
  DateTime now,
) {
  final upcoming = <LiveEvent>[];
  final finished = <LiveEvent>[];
  for (final ev in events) {
    if (ev.isFinishedAt(now)) {
      finished.add(ev);
    } else {
      upcoming.add(ev);
    }
  }
  upcoming.sort((a, b) {
    final c = a.sortStartKey.compareTo(b.sortStartKey);
    if (c != 0) return c;
    return a.id.compareTo(b.id);
  });
  finished.sort((a, b) {
    final c = b.sortStartKey.compareTo(a.sortStartKey);
    if (c != 0) return c;
    return b.id.compareTo(a.id);
  });
  return (upcoming: upcoming, finished: finished);
}

final class TtShiftOutcome {
  const TtShiftOutcome({
    required this.slots,
    required this.ongoingAdjusted,
    required this.shiftedGroupCount,
    this.absorbedByInterludeName,
  });

  final List<LiveEventSlotDraft> slots;
  final bool ongoingAdjusted;
  final int shiftedGroupCount;
  final String? absorbedByInterludeName;
}

/// Applies a real-time TT shift (`deltaMin`, e.g. +5 or -3) at `nowMin`:
/// - Already finished slots (`liveEndMin <= nowMin`): untouched.
/// - Ongoing slot (`liveStartMin <= nowMin < liveEndMin`): ONLY `liveEndMin` shifts.
/// - Subsequent normal group slots: both `liveStartMin` & `liveEndMin` shift by remaining delta.
/// - Subsequent interlude/换气 slots (`isInterlude`):
///   * If `remaining > 0` (TT+): absorbs delay into the interlude's duration buffer
///     (`liveStartMin += remaining`, `liveEndMin` stays anchored if `remaining <= buffer`,
///     otherwise shifts by excess `remaining - buffer`).
///   * If `remaining < 0` (TT-): `liveStartMin += remaining`, `liveEndMin` stays anchored
///     at the interlude's original end time and `remaining` resets to `0`.
TtShiftOutcome applyLiveTtShift(
  List<LiveEventSlot> slots, {
  required int nowMin,
  required int deltaMin,
}) {
  final out = <LiveEventSlotDraft>[];
  var remaining = deltaMin;
  var ongoingAdjusted = false;
  var shiftedGroups = 0;
  String? absorbedBy;

  for (final s in slots) {
    final ls = s.liveStartMin;
    final le = s.liveEndMin;

    // 1. No live times or already finished -> keep untouched.
    if (remaining == 0 ||
        (ls == null && le == null) ||
        (le != null && le <= nowMin) ||
        (le == null && ls != null && ls < nowMin)) {
      out.add(_slotToDraft(s));
      continue;
    }

    // 2. Currently ongoing slot (started <= now < end): ONLY change liveEndMin.
    if (ls != null && le != null && ls <= nowMin && nowMin < le) {
      ongoingAdjusted = true;
      var newEnd = le + remaining;
      if (newEnd < ls + 1) newEnd = ls + 1;
      if (s.isInterlude) {
        if (remaining > 0) {
          // Ongoing interlude absorbs TT+ up to its remaining buffer? No, if user records TT+5
          // during an interlude, shift end by +5 and carry forward unless capped.
          out.add(_slotToDraft(s, liveEndMin: newEnd));
        } else {
          // Ongoing interlude with TT-: keep interlude end time unchanged & reset shift.
          out.add(_slotToDraft(s));
          absorbedBy ??= s.rawName;
          remaining = 0;
        }
      } else {
        out.add(_slotToDraft(s, liveEndMin: newEnd));
      }
      continue;
    }

    // 3. Future / upcoming slot (starts >= nowMin).
    if (s.isInterlude && ls != null && le != null) {
      final buffer = math.max(0, le - ls);
      if (remaining > 0) {
        final newStart = ls + remaining;
        if (remaining <= buffer) {
          // Fully absorbed by the interlude buffer!
          out.add(_slotToDraft(s, liveStartMin: newStart, liveEndMin: le));
          absorbedBy ??= s.rawName;
          remaining = 0;
        } else {
          // Partially absorbed: consume entire buffer, carry excess forward.
          final excess = remaining - buffer;
          out.add(
            _slotToDraft(s, liveStartMin: newStart, liveEndMin: le + excess),
          );
          absorbedBy ??= s.rawName;
          remaining = excess;
        }
      } else {
        // TT- hits interlude: start shifts earlier, end stays anchored at scheduled end!
        final newStart = math.max(0, ls + remaining);
        out.add(_slotToDraft(s, liveStartMin: newStart, liveEndMin: le));
        absorbedBy ??= s.rawName;
        remaining = 0;
      }
      continue;
    }

    // Normal performing group slot: shift both start and end by remaining delta.
    final newLs = ls == null ? null : math.max(0, ls + remaining);
    final newLe = le == null ? null : math.max(newLs ?? 0, le + remaining);
    shiftedGroups++;
    out.add(_slotToDraft(s, liveStartMin: newLs, liveEndMin: newLe));
  }

  return TtShiftOutcome(
    slots: out,
    ongoingAdjusted: ongoingAdjusted,
    shiftedGroupCount: shiftedGroups,
    absorbedByInterludeName: absorbedBy,
  );
}

LiveEventSlotDraft _slotToDraft(
  LiveEventSlot s, {
  int? liveStartMin,
  int? liveEndMin,
}) => LiveEventSlotDraft(
  id: s.id,
  rawName: s.rawName,
  kind: s.kind,
  groupId: s.groupId,
  liveStartMin: liveStartMin ?? s.liveStartMin,
  liveEndMin: liveEndMin ?? s.liveEndMin,
  meetStartMin: s.meetStartMin,
  meetEndMin: s.meetEndMin,
  starred: s.starred,
);
