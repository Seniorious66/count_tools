import 'package:sqflite/sqflite.dart';
import '../domain/live_event_contract.dart';
import '../domain/record_contract.dart';
import 'catalog_contract.dart';

/// Additive SQLite schema 10 tables for live events and group metadata.
/// Never alters legacy tables or existing catalog audit chains.
abstract final class LiveEventSchema {
  static const events = 'cheki_events';
  static const slots = 'cheki_event_slots';
  static const revisions = 'cheki_event_revisions';
  static const groupMeta = 'cheki_group_meta';

  static const eventColumns = [
    'id',
    'title',
    'occurred_on',
    'venue',
    'open_time',
    'start_time',
    'poster_thumb_path',
    'poster_original_path',
    'poster_remote_ref',
    'poster_archived_at',
    'interested',
    'ticket_purchased',
    'ticket_price_raw',
    'attended',
    'parse_model_label',
    'note',
    'created_at',
    'updated_at',
    'revision',
    'ext_json',
  ];

  static const slotColumns = [
    'id',
    'event_id',
    'sort_order',
    'kind',
    'raw_name',
    'group_id',
    'match_kind',
    'live_start_min',
    'live_end_min',
    'meet_start_min',
    'meet_end_min',
    'starred',
  ];

  static const revisionColumns = [
    'id',
    'event_id',
    'operation_id',
    'action',
    'before_json',
    'after_json',
    'created_at',
  ];

  static const groupMetaColumns = [
    'group_id',
    'short_name',
    'origin',
    'source_event_id',
    'updated_at',
  ];

  static Future<void> create(DatabaseExecutor db) async {
    await db.execute(
      'CREATE TABLE $events ('
      'id TEXT PRIMARY KEY NOT NULL CHECK(length(trim(id))>0),'
      'title TEXT NOT NULL CHECK(length(trim(title))>0),'
      'occurred_on TEXT,'
      'venue TEXT,'
      'open_time TEXT,'
      'start_time TEXT,'
      'poster_thumb_path TEXT,'
      'poster_original_path TEXT,'
      'poster_remote_ref TEXT,'
      'poster_archived_at TEXT,'
      'interested INTEGER NOT NULL DEFAULT 1 CHECK(interested IN(0,1)),'
      'ticket_purchased INTEGER NOT NULL DEFAULT 0 CHECK(ticket_purchased IN(0,1)),'
      'ticket_price_raw TEXT,'
      'attended INTEGER NOT NULL DEFAULT 0 CHECK(attended IN(0,1)),'
      'parse_model_label TEXT,'
      'note TEXT,'
      'created_at TEXT NOT NULL,'
      'updated_at TEXT NOT NULL,'
      'revision INTEGER NOT NULL CHECK(revision>0),'
      'ext_json TEXT)',
    );
    await db.execute(
      'CREATE TABLE $slots ('
      'id TEXT PRIMARY KEY NOT NULL CHECK(length(trim(id))>0),'
      'event_id TEXT NOT NULL REFERENCES $events(id) ON DELETE CASCADE,'
      'sort_order INTEGER NOT NULL CHECK(sort_order>=0),'
      "kind TEXT NOT NULL CHECK(kind IN('group','interlude')),"
      'raw_name TEXT NOT NULL CHECK(length(trim(raw_name))>0),'
      'group_id TEXT REFERENCES cheki_groups(id) ON DELETE RESTRICT,'
      "match_kind TEXT NOT NULL CHECK(match_kind IN('matched','auto_created','manual','none')),"
      'live_start_min INTEGER CHECK(live_start_min IS NULL OR live_start_min>=0),'
      'live_end_min INTEGER CHECK(live_end_min IS NULL OR live_end_min>=0),'
      'meet_start_min INTEGER CHECK(meet_start_min IS NULL OR meet_start_min>=0),'
      'meet_end_min INTEGER CHECK(meet_end_min IS NULL OR meet_end_min>=0),'
      'starred INTEGER NOT NULL DEFAULT 0 CHECK(starred IN(0,1)))',
    );
    await db.execute(
      'CREATE INDEX cheki_event_slots_by_event ON $slots(event_id,sort_order,id)',
    );
    await db.execute(
      'CREATE INDEX cheki_event_slots_by_group ON $slots(group_id,event_id)',
    );
    await db.execute(
      'CREATE TABLE $revisions ('
      'id INTEGER PRIMARY KEY AUTOINCREMENT,'
      'event_id TEXT NOT NULL,'
      'operation_id TEXT NOT NULL UNIQUE,'
      "action TEXT NOT NULL CHECK(action IN('create','update','reparse','delete')),"
      'before_json TEXT,'
      'after_json TEXT,'
      'created_at TEXT NOT NULL)',
    );
    await db.execute(
      'CREATE INDEX cheki_event_revisions_by_event ON $revisions(event_id,id)',
    );
    await db.execute(
      'CREATE TABLE $groupMeta ('
      'group_id TEXT PRIMARY KEY NOT NULL REFERENCES cheki_groups(id) ON DELETE RESTRICT,'
      'short_name TEXT,'
      "origin TEXT NOT NULL DEFAULT 'manual' CHECK(origin IN('manual','event_parse')),"
      'source_event_id TEXT,'
      'updated_at TEXT NOT NULL)',
    );
  }

  static Future<void> validate(DatabaseExecutor db) async {
    final expected = {
      events: eventColumns,
      slots: slotColumns,
      revisions: revisionColumns,
      groupMeta: groupMetaColumns,
    };
    for (final entry in expected.entries) {
      final cols = (await db.rawQuery(
        'PRAGMA table_info("${entry.key}")',
      )).map((r) => r['name']).toSet();
      if (!cols.containsAll(entry.value)) {
        throw StateError('Live event table columns missing: ${entry.key}');
      }
      if ((await db.rawQuery(
        'PRAGMA foreign_key_check("${entry.key}")',
      )).isNotEmpty) {
        throw StateError('Live event foreign key violation: ${entry.key}');
      }
    }

    for (final row in await db.query(events)) {
      if (row['id'] is! String ||
          (row['id'] as String).trim().isEmpty ||
          row['title'] is! String ||
          (row['title'] as String).trim().isEmpty ||
          !isActionStamp(row['created_at']) ||
          !isActionStamp(row['updated_at']) ||
          row['revision'] is! int ||
          (row['revision'] as int) < 1) {
        throw StateError('Live event row invalid');
      }
      final day = row['occurred_on'];
      if (day != null) {
        if (day is! String) throw StateError('Live event occurred_on invalid');
        OccurredOn.parse(day);
      }
      final price = row['ticket_price_raw'];
      if (price != null) {
        if (price is! String) throw StateError('Live event price invalid');
        validateDecimalAmount(price);
      }
    }

    for (final row in await db.query(slots)) {
      LiveEventSlot.fromRow(row);
    }

    for (final row in await db.query(groupMeta)) {
      if (row['group_id'] is! String ||
          !isActionStamp(row['updated_at']) ||
          !const {'manual', 'event_parse'}.contains(row['origin'])) {
        throw StateError('Group metadata row invalid');
      }
    }
  }
}
