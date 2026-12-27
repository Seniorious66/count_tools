import 'dart:io';
import 'dart:typed_data';
import 'package:count_tools/cheki/data/catalog_contract.dart';
import 'package:count_tools/cheki/data/catalog_store.dart';
import 'package:count_tools/cheki/data/event_store.dart';
import 'package:count_tools/cheki/data/identity_store.dart';
import 'package:count_tools/cheki/data/poster_store.dart';
import 'package:count_tools/cheki/domain/group_abbreviation.dart';
import 'package:count_tools/cheki/domain/live_event_contract.dart';
import 'package:count_tools/cheki/ui/app_shell.dart';
import 'package:count_tools/cheki/ui/compact_record.dart';
import 'package:count_tools/cheki/ui/theme.dart';
import 'package:count_tools/data/database/data_base.dart';
import 'package:count_tools/data/database/schema.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'storage_migration_test.dart' show legacyFixture;
import 'support/settle_io.dart';

void main() {
  late Directory scratch;
  late String dbPath;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    scratch = await Directory.systemTemp.createTemp('cheki-v170-');
    dbPath = '${scratch.path}/user_database.db';
    await legacyFixture(dbPath);
    DatabaseHelper.pathResolver = () async => dbPath;
    SharedPreferences.setMockInitialValues({});
    await DatabaseHelper().database;
  });

  tearDown(() async {
    await DatabaseHelper().close();
    DatabaseHelper.pathResolver = null;
    await scratch.delete(recursive: true);
  });

  group('3-letter group abbreviation & extended 24h+ clock', () {
    test('autoGroupAbbreviation generates intuitive 3-letter codes and respects manual override', () {
      expect(autoGroupAbbreviation('Sparkle'), 'SPK');
      expect(autoGroupAbbreviation('Astoria'), 'AST');
      expect(autoGroupAbbreviation('YUMEUTSUTSU'), 'YMT');
      expect(autoGroupAbbreviation('yemeutsutsu'), 'YMT');
      expect(autoGroupAbbreviation('SORAYUME'), 'SRY');
      expect(autoGroupAbbreviation('YUMEDOLL'), 'YMD');
      expect(autoGroupAbbreviation('晨星'), '晨星');
      expect(autoGroupAbbreviation('花与心事Affloret'), '花与心');
      expect(
        resolveGroupAbbreviation('Sparkle', override: 'SKL'),
        'SKL',
      );
      expect(
        resolveGroupAbbreviation('Sparkle', override: '   '),
        'SPK',
      );
    });

    test('extended 24h+ minutes parse and format beyond 24:00 and 48:00', () {
      expect(parseExtendedMinutes('12:00'), 720);
      expect(parseExtendedMinutes('24:15'), 1455);
      expect(parseExtendedMinutes('25:30'), 1530);
      expect(parseExtendedMinutes('28:00'), 1680);
      expect(parseExtendedMinutes('49:30'), 2970);
      expect(parseExtendedMinutes('25:60'), isNull);
      expect(formatExtendedMinutes(1530), '25:30');
      expect(formatExtendedMinutes(2970), '49:30');
      expect(formatExtendedRange(1420, 1455), '23:40–24:15');
    });
  });

  group('LiveEventStore schema 10, fuzzy matching & orphan cleanup', () {
    test('migrates to schema 10, fuzzy-matches groups, skips interludes, and cleans up orphan auto-groups on delete', () async {
      final db = await DatabaseHelper().database;
      expect(await db.getVersion(), 10);
      await StorageSchema.validate(db, 10);

      final catalog = CatalogStore(() => DatabaseHelper().database);
      final identity = IdentityStore(() => DatabaseHelper().database);
      final events = LiveEventStore(() => DatabaseHelper().database);

      // Existing manual group with typo vs poster spelling
      final existing = await catalog.create(
        CatalogKind.group,
        name: 'yemeutsutsu',
        operationId: 'op-manual-yeme',
      );

      final saved = await events.saveEvent(
        const LiveEventDraft(
          title: '2026 偶像之夜',
          occurredOn: '2026-12-31',
          venue: 'Neo YGG 新世界树剧场',
          openTime: '13:30',
          startTime: '14:00',
          ticketPurchased: true,
          ticketPriceRaw: '128',
          attended: true,
          slots: [
            LiveEventSlotDraft(
              rawName: 'SOLAMENTE',
              liveStartMin: 1655, // 27:35
              liveEndMin: 1680, // 28:00
            ),
            LiveEventSlotDraft(
              rawName: '入场+换气',
              kind: LiveEventSlotKind.interlude,
              liveStartMin: 1020,
              liveEndMin: 1040,
            ),
            LiveEventSlotDraft(
              rawName: 'YUMEUTSUTSU',
              liveStartMin: 1120,
              liveEndMin: 1140,
              starred: true,
            ),
            LiveEventSlotDraft(
              rawName: 'KeepMeGroup',
              liveStartMin: 1530, // 25:30
              liveEndMin: 1555,
            ),
          ],
        ),
      );

      // Sorted chronologically by extended minutes
      expect(saved.slots.map((s) => s.rawName).toList(), [
        '入场+换气',
        'YUMEUTSUTSU',
        'KeepMeGroup',
        'SOLAMENTE',
      ]);
      expect(saved.isOvernight, isTrue);
      expect(saved.groupCount, 3);
      // Interlude did not create a group
      expect(saved.slots[0].groupId, isNull);
      // YUMEUTSUTSU fuzzy-matched existing yemeutsutsu
      expect(saved.slots[1].groupId, existing.id);
      expect(saved.slots[1].matchKind, LiveEventMatchKind.matched);
      // KeepMeGroup & SOLAMENTE auto-created with audit trail
      final keepGroupId = saved.slots[2].groupId!;
      final orphanGroupId = saved.slots[3].groupId!;
      expect(saved.slots[2].matchKind, LiveEventMatchKind.autoCreated);
      expect(saved.slots[3].matchKind, LiveEventMatchKind.autoCreated);

      // Attach a member to KeepMeGroup so it is NOT an orphan
      await identity.createMember(
        groupId: keepGroupId,
        name: '小光',
        colorRgb: 0xFF66AA,
        operationId: 'op-member-keep',
      );

      // Custom manual short name on yemeutsutsu
      await events.setGroupShortName(existing.id, 'YME');
      final meta = await events.listGroupMeta();
      expect(meta[existing.id]?.shortName, 'YME');

      // Validate full schema + audit chain
      await StorageSchema.validate(db, 10);

      // Delete event -> orphanGroupId deactivated, keepGroupId & manual existing stay active
      final deactivated = await events.deleteEvent(saved.id);
      expect(deactivated, 1);

      final allGroups = {
        for (final g in await catalog.list(CatalogKind.group)) g.id: g,
      };
      expect(allGroups[existing.id]!.active, isTrue);
      expect(allGroups[keepGroupId]!.active, isTrue);
      expect(allGroups[orphanGroupId]!.active, isFalse);

      // Audit chain remains 100% valid after orphan cleanup
      await StorageSchema.validate(db, 10);
    });

    test('PosterStore saves two-tier files and purges expired local originals while keeping thumbs', () async {
      final now = DateTime(2026, 12, 31, 12);
      final events = LiveEventStore(
        () => DatabaseHelper().database,
        clock: () => now.subtract(const Duration(days: 120)),
      );
      final posters = PosterStore(rootDir: scratch, clock: () => now);

      final saved = await events.saveEvent(
        const LiveEventDraft(title: '老场次偶活', occurredOn: '2026-08-01'),
      );
      final paths = await posters.savePosterBytes(
        eventId: saved.id,
        originalBytes: Uint8List.fromList(List.filled(4096, 1)),
        thumbBytes: Uint8List.fromList(List.filled(512, 2)),
      );
      await events.saveEvent(
        LiveEventDraft(
          title: saved.title,
          occurredOn: saved.occurredOn,
          posterThumbPath: paths.thumbRel,
          posterOriginalPath: paths.originalRel,
        ),
        eventId: saved.id,
        autoCreateGroups: false,
      );

      final before = await posters.summary();
      expect(before.thumbCount, 1);
      expect(before.originalCount, 1);
      expect(before.originalBytes, 4096);

      // Default 90-day policy purges the 120-day-old original without touching SharedPreferences
      final purged = await posters.purgeExpiredOriginals(events);
      expect(purged, 1);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getKeys(), isEmpty);

      final after = await posters.summary();
      expect(after.thumbCount, 1);
      expect(after.originalCount, 0);
      final reloaded = await events.getEvent(saved.id);
      expect(reloaded!.posterThumbPath, paths.thumbRel);
      expect(reloaded.posterOriginalPath, isNull);
    });

    test('schema 10 Dart database passes independent Python verify-database and recovery roundtrip', () async {
      final events = LiveEventStore(() => DatabaseHelper().database);
      await events.saveEvent(
        const LiveEventDraft(
          title: 'Python 审计偶活',
          occurredOn: '2026-12-31',
          ticketPurchased: true,
          ticketPriceRaw: '98.5',
          slots: [
            LiveEventSlotDraft(
              rawName: 'Sparkle',
              liveStartMin: 1530,
              liveEndMin: 1555,
            ),
          ],
        ),
      );
      await DatabaseHelper().close();
      final marker = File('${Directory.current.path}/.count-tools-workspace');
      final repo = await marker.exists()
          ? (await marker.readAsString()).trim()
          : Directory.current.path;
      final res = await Process.run(
        Platform.environment['CHEKI_PYTHON'] ?? 'python',
        [
          '-c',
          '''import sys, tempfile
from pathlib import Path
sys.path.insert(0, sys.argv[1])
import recovery
source = Path(sys.argv[2]).resolve(strict=True)
before = recovery.database_audit(source)
assert before["version"] == 10, before["version"]
with tempfile.TemporaryDirectory(prefix="cheki-v170-py-") as work:
    p = Path(work); inputs = p / "inputs"; inputs.mkdir()
    prefs = inputs / "preferences.json"; prefs.write_text('{"raw":"1"}', encoding="utf-8")
    recovery.snapshot(source, prefs, p / "bundle", [])
    recovery.init_root(p / "restored"); recovery.restore(p / "bundle", p / "restored")
    assert recovery.database_audit(p / "restored/current/database.sqlite") == before
print("schema10 python audit ok")
''',
          '$repo/scripts',
          dbPath,
        ],
      );
      expect(res.exitCode, 0, reason: '${res.stdout}\n${res.stderr}');
    });
  });

  group('v1.7.0 UI widgets', () {
    testWidgets('ChekiAppShell exposes 5 tabs including 偶活 and clean detail with 彻夜 badge & 25:30/49:30', (t) async {
      final events = LiveEventStore(() => DatabaseHelper().database);
      await events.saveEvent(
        const LiveEventDraft(
          title: '2026 偶像之夜',
          occurredOn: '2026-12-31',
          venue: '新世界树剧场',
          ticketPurchased: true,
          ticketPriceRaw: '128',
          attended: true,
          slots: [
            LiveEventSlotDraft(
              rawName: 'Sparkle',
              liveStartMin: 1530, // 25:30
              liveEndMin: 1555, // 25:55
              starred: true,
            ),
            LiveEventSlotDraft(
              rawName: '跨三天加演',
              liveStartMin: 2970, // 49:30
              liveEndMin: 2990, // 49:50
            ),
          ],
        ),
      );

      await t.pumpWidget(
        MaterialApp(theme: chekiTheme(), home: const ChekiAppShell()),
      );
      await settleIo(t);

      // 5 bottom tabs visible
      expect(find.text('首页'), findsWidgets);
      expect(find.text('偶活'), findsOneWidget);
      expect(find.text('记录'), findsOneWidget);
      expect(find.text('券库'), findsOneWidget);
      expect(find.text('统计'), findsOneWidget);

      await t.tap(find.text('偶活'));
      await settleIo(t);

      // List shows 彻夜 badge (not "至 28:00")
      expect(find.text('2026 偶像之夜'), findsOneWidget);
      expect(find.text('彻夜'), findsOneWidget);

      // Open detail page
      await t.tap(find.text('2026 偶像之夜'));
      await settleIo(t);

      // Extended 24h+ times visible, clean UI without deleted red-box clutter
      expect(find.text('25:30–25:55'), findsOneWidget);
      expect(find.text('49:30–49:50'), findsOneWidget);
      expect(find.text('关注团 (1)'), findsOneWidget);
      expect(find.textContaining('点此改'), findsNothing);
      expect(find.textContaining('已有团'), findsNothing);
      expect(find.textContaining('自动入库'), findsNothing);
      expect(find.textContaining('去记一张'), findsNothing);
      expect(t.takeException(), isNull);
    });

    testWidgets('CompactRecordContent renders 3-letter auto abbreviations and manual overrides', (t) async {
      await t.pumpWidget(
        MaterialApp(
          theme: chekiTheme(),
          home: Scaffold(
            body: Column(
              children: [
                CompactRecordContent(
                  date: '2026-12-06',
                  members: const [
                    (name: 'Sparkle-A', color: Color(0xFFE57399)),
                    (name: 'Astoria-B', color: Color(0xFF9575CD)),
                  ],
                  memberGroups: const ['Sparkle', 'Astoria'],
                  quantitySize: '2 张 · 三寸',
                  attributesReceipt: '带签 · 已领取',
                  cost: '花费：¥160',
                  onTap: () {},
                ),
                CompactRecordContent(
                  date: '2026-12-07',
                  members: const [
                    (name: 'Sparkle-A', color: Color(0xFFE57399)),
                    (name: 'Astoria-B', color: Color(0xFF9575CD)),
                  ],
                  memberGroups: const ['Sparkle', 'Astoria'],
                  memberGroupShortNames: const ['SKL', null],
                  quantitySize: '1 张 · 三寸',
                  attributesReceipt: '带签 · 已领取',
                  cost: '花费：¥80',
                  onTap: () {},
                ),
              ],
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('SPK · AST'), findsOneWidget);
      expect(find.text('SKL · AST'), findsOneWidget);
    });
  });
}
