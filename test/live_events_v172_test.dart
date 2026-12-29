import 'dart:io';
import 'package:count_tools/cheki/data/bi_query.dart';
import 'package:count_tools/cheki/data/event_bi_query.dart';
import 'package:count_tools/cheki/data/event_store.dart';
import 'package:count_tools/cheki/data/record_store.dart';
import 'package:count_tools/cheki/domain/live_event_contract.dart';
import 'package:count_tools/cheki/domain/tt_parse_contract.dart';
import 'package:count_tools/cheki/domain/venue_lookup.dart';
import 'package:count_tools/cheki/ui/bi_page.dart';
import 'package:count_tools/cheki/ui/record_pages.dart';
import 'package:count_tools/cheki/ui/theme.dart';
import 'package:count_tools/data/database/data_base.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'bi_fixture.dart';
import 'storage_migration_test.dart' show legacyFixture;
import 'support/settle_io.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  group('v1.7.2 City-aware VenueLookup', () {
    test('merges same-city New World Tree variants without swallowing other 12F halls', () {
      const variants = [
        '新世界树剧场',
        '上海·新世界树剧场',
        'Neo YGG 新世界树剧场',
        '黄浦区南京西路2-68号新世界城12楼6号馆新世界树剧场',
        '黄浦区南京西路2-68号新世界城12F6号馆',
      ];
      for (final v in variants) {
        expect(VenueLookup.resolve(v), '上海·新世界树剧场', reason: 'variant=$v');
      }
      // Shared 12F floor address alone or other halls on 12F MUST NOT merge into 新世界树剧场!
      expect(
        VenueLookup.resolve('黄浦区南京西路2-68号新世界城12F'),
        isNot('上海·新世界树剧场'),
      );
      expect(
        VenueLookup.resolve('黄浦区南京西路2-68号新世界城12F 2号馆'),
        isNot('上海·新世界树剧场'),
      );
      // Distinct halls at Bandai Namco & Yuyintang stay separate!
      expect(VenueLookup.resolve('万代南梦宫 梦想剧场'), '上海·万代南梦宫 梦想剧场');
      expect(VenueLookup.resolve('万代南梦宫 未来剧场'), '上海·万代南梦宫 未来剧场');
      expect(VenueLookup.resolve('育音堂音乐公园'), '上海·育音堂音乐公园');
      expect(VenueLookup.resolve('育音堂'), '上海·育音堂');
      // 南京西路 must NOT trigger 南京!
      expect(
        VenueLookup.extractCity('黄浦区南京西路2-68号新世界城12楼'),
        isNull,
      );
      // 重庆南路 must NOT trigger 重庆!
      expect(
        VenueLookup.extractCity('上海市黄浦区重庆南路308号3层 MAO'),
        '上海',
      );
      expect(
        VenueLookup.extractCity('重庆南路308号'),
        isNull,
      );
    });

    test('never merges multi-city chains across different cities (上海猫 vs 广州猫)', () {
      const shanghaiVariants = [
        'MAO LIVEHOUSE SHANGHAI',
        '上海MAO',
        '上海猫',
        '上海市黄浦区重庆南路308号3层 MAO Livehouse',
      ];
      const guangzhouVariants = [
        'MAO LIVEHOUSE GUANGZHOU',
        '广州MAO',
        '广州猫',
        '永庆坊MAO',
      ];

      for (final v in shanghaiVariants) {
        expect(VenueLookup.resolve(v), '上海·MAO Livehouse', reason: 'sh=$v');
      }
      for (final v in guangzhouVariants) {
        expect(VenueLookup.resolve(v), '广州·MAO Livehouse', reason: 'gz=$v');
      }
      expect(
        VenueLookup.resolve('上海猫'),
        isNot(VenueLookup.resolve('广州猫')),
      );
      // Unspecified city multi-city chain leaves city blank (no parentheses) and stays separate.
      expect(VenueLookup.resolve('MAO Livehouse'), 'MAO Livehouse');
      expect(VenueLookup.resolve('北京猫'), '北京·MAO Livehouse');
      expect(VenueLookup.resolve('杭州猫'), '杭州·MAO Livehouse');
    });

    test('buildCanonicalMap clusters same-city unlisted venues without cross-city or multi-hall leaks', () {
      final map = VenueLookup.buildCanonicalMap([
        '星梦剧院',
        '上海星梦剧院',
        '上海某某空间',
        '广州某某空间',
        '黄浦区南京西路2-68号新世界城12F',
        '黄浦区南京西路2-68号新世界城12F 2号馆',
        '黄浦区南京西路2-68号新世界城12F 3号馆',
        '上海猫',
        'MAO LIVEHOUSE SHANGHAI',
        '广州猫',
      ]);

      expect(map['星梦剧院'], map['上海星梦剧院']);
      expect(map['上海星梦剧院'], contains('上海'));
      expect(map['上海某某空间'], isNot(map['广州某某空间']));
      expect(
        map['黄浦区南京西路2-68号新世界城12F 2号馆'],
        isNot(map['黄浦区南京西路2-68号新世界城12F 3号馆']),
      );
      expect(
        map['黄浦区南京西路2-68号新世界城12F'],
        isNot(map['黄浦区南京西路2-68号新世界城12F 2号馆']),
      );
      expect(map['上海猫'], '上海·MAO Livehouse');
      expect(map['MAO LIVEHOUSE SHANGHAI'], '上海·MAO Livehouse');
      expect(map['广州猫'], '广州·MAO Livehouse');
    });

    test('custom VenueRule persists in SharedPreferences and enforces city guard', () async {
      SharedPreferences.setMockInitialValues({});
      const rules = [
        VenueRule(
          canonicalName: '上海·自定义剧场',
          city: '上海',
          aliases: ['自定剧场', 'customhall'],
        ),
      ];
      await VenueLookup.saveCustomRules(rules);
      final loaded = await VenueLookup.loadCustomRules();
      expect(loaded, hasLength(1));
      expect(loaded.first.canonicalName, '上海·自定义剧场');

      expect(
        VenueLookup.resolve('自定剧场', customRules: loaded),
        '上海·自定义剧场',
      );
      // Different city must not match the Shanghai custom rule.
      expect(
        VenueLookup.resolve('广州自定剧场', customRules: loaded),
        '广州自定剧场',
      );
    });
  });

  group('v1.7.2 Irregular grid TT ordering', () {
    test('sorts out-of-order afternoon slots without falsely adding +24h', () {
      const slots = [
        LiveEventSlotDraft(
          rawName: '心动AfterSchool',
          liveStartMin: 16 * 60 + 25,
          liveEndMin: 16 * 60 + 50,
        ),
        LiveEventSlotDraft(
          rawName: 'ANNYX & AKANE SP',
          liveStartMin: 15 * 60,
          liveEndMin: 16 * 60,
        ),
        LiveEventSlotDraft(
          rawName: 'ReRa',
          liveStartMin: 12 * 60,
          liveEndMin: 12 * 60 + 25,
        ),
      ];
      final normalized = normalizeOvernightSlots(slots, eventStartTime: '12:00');
      expect(normalized.map((s) => s.rawName).toList(), [
        'ReRa',
        'ANNYX & AKANE SP',
        '心动AfterSchool',
      ]);
      expect(normalized[1].liveStartMin, 15 * 60);
      expect(normalized[1].liveEndMin, 16 * 60);
    });

    test('still rolls genuine overnight midnight crossings to 24h+', () {
      const slots = [
        LiveEventSlotDraft(
          rawName: 'GroupA',
          liveStartMin: 23 * 60 + 20,
          liveEndMin: 23 * 60 + 50,
        ),
        LiveEventSlotDraft(
          rawName: 'GroupB',
          liveStartMin: 23 * 60 + 50,
          liveEndMin: 20,
        ),
        LiveEventSlotDraft(
          rawName: 'GroupC',
          liveStartMin: 20,
          liveEndMin: 60,
        ),
      ];
      final normalized = normalizeOvernightSlots(slots, eventStartTime: '23:20');
      expect(normalized[1].liveStartMin, 23 * 60 + 50);
      expect(normalized[1].liveEndMin, 24 * 60 + 20);
      expect(normalized[2].liveStartMin, 24 * 60 + 20);
      expect(normalized[2].liveEndMin, 25 * 60);
    });
  });

  group('v1.7.2 Event BI computation & DEC-103 total spend', () {
    const ts = '2026-10-14T12:00:00Z';

    test('aggregates ticket spend, merges same-city venues, separates multi-city chains', () {
      final events = [
        LiveEvent(
          id: 'e1',
          title: 'YGG FES 1',
          occurredOn: '2026-10-10',
          venue: '新世界树剧场',
          ticketPurchased: true,
          ticketPriceRaw: '78',
          attended: true,
          createdAt: ts,
          updatedAt: ts,
          revision: 1,
          slots: [
            LiveEventSlot(
              id: 's1',
              eventId: 'e1',
              sortOrder: 0,
              kind: LiveEventSlotKind.group,
              rawName: 'Sparkle',
              starred: true,
            ),
            LiveEventSlot(
              id: 's2',
              eventId: 'e1',
              sortOrder: 1,
              kind: LiveEventSlotKind.interlude,
              rawName: '换气',
            ),
          ],
        ),
        LiveEvent(
          id: 'e2',
          title: 'YGG FES 2',
          occurredOn: '2026-10-12',
          venue: '黄浦区南京西路2-68号新世界城12F新世界树剧场',
          ticketPurchased: true,
          ticketPriceRaw: '98',
          attended: true,
          createdAt: ts,
          updatedAt: ts,
          revision: 1,
          slots: [
            LiveEventSlot(
              id: 's3',
              eventId: 'e2',
              sortOrder: 0,
              kind: LiveEventSlotKind.group,
              rawName: 'Sparkle',
              starred: true,
            ),
            LiveEventSlot(
              id: 's4',
              eventId: 'e2',
              sortOrder: 1,
              kind: LiveEventSlotKind.group,
              rawName: 'Astoria',
            ),
          ],
        ),
        LiveEvent(
          id: 'e3',
          title: '上海 MAO Live',
          occurredOn: '2026-10-15',
          venue: 'MAO LIVEHOUSE SHANGHAI',
          ticketPurchased: true,
          ticketPriceRaw: '128',
          attended: true,
          createdAt: ts,
          updatedAt: ts,
          revision: 1,
          slots: [
            LiveEventSlot(
              id: 's5',
              eventId: 'e3',
              sortOrder: 0,
              kind: LiveEventSlotKind.group,
              rawName: 'Astoria',
            ),
          ],
        ),
        LiveEvent(
          id: 'e4',
          title: '广州 MAO Live',
          occurredOn: '2026-10-20',
          venue: '广州猫',
          ticketPurchased: true,
          ticketPriceRaw: '100',
          attended: false,
          createdAt: ts,
          updatedAt: ts,
          revision: 1,
          slots: [
            LiveEventSlot(
              id: 's6',
              eventId: 'e4',
              sortOrder: 0,
              kind: LiveEventSlotKind.group,
              rawName: 'NeverAttendedGroup',
            ),
          ],
        ),
        // Outside October period
        LiveEvent(
          id: 'e5',
          title: 'November Show',
          occurredOn: '2026-11-05',
          venue: '上海猫',
          ticketPurchased: true,
          ticketPriceRaw: '200',
          attended: true,
          createdAt: ts,
          updatedAt: ts,
          revision: 1,
        ),
      ];

      final report = computeEventBi(
        events: events,
        period: BiPeriod(BiScope.month, '2026-10-14'),
        chekiSpend: 500,
      );

      expect(report.interestedCount, 4);
      expect(report.boughtCount, 4);
      expect(report.attendedCount, 3);
      expect(report.totalTicketSpend, 404);
      expect(report.chekiSpend, 500);
      expect(report.totalOshiSpend, 904);
      expect(report.avgTicketSpend, closeTo(101.0, 0.01));

      // Venues: New World Tree merged (2), Shanghai MAO (1), Guangzhou MAO (1)
      expect(report.topVenues.map((v) => v.canonicalVenue).toList(), [
        '上海·新世界树剧场',
        '上海·MAO Livehouse',
        '广州·MAO Livehouse',
      ]);
      expect(report.topVenues.first.totalCount, 2);
      expect(report.topVenues.first.attendedCount, 2);
      expect(report.topVenues.first.ticketSpend, 176);

      // Groups: only from attended events, excluding interlude!
      expect(report.topGroups.map((g) => g.name).toList(), ['Sparkle', 'Astoria']);
      expect(report.topGroups.any((g) => g.name == '换气'), isFalse);
      expect(report.topGroups.any((g) => g.name == 'NeverAttendedGroup'), isFalse);
    });
  });

  group('v1.7.2 UI integration tests', () {
    late Directory scratch;
    late String dbPath;

    setUp(() async {
      scratch = await Directory.systemTemp.createTemp('cheki-v172-');
      dbPath = '${scratch.path}/user_database.db';
      await legacyFixture(dbPath);
      DatabaseHelper.pathResolver = () async => dbPath;
      SharedPreferences.setMockInitialValues({});
      await DatabaseHelper().database;
    });

    tearDown(() async {
      await DatabaseHelper().close();
      DatabaseHelper.pathResolver = null;
      if (await scratch.exists()) {
        try {
          await scratch.delete(recursive: true);
        } catch (_) {}
      }
    });

    testWidgets('RecordListPage renders all 4 filter chips on ONE single horizontal row', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final store = RecordStore(() => DatabaseHelper().database);
      await tester.pumpWidget(
        MaterialApp(
          theme: chekiTheme(),
          home: RecordListPage(store: store),
        ),
      );
      await settleIo(tester);

      final rowFinder = find.byKey(const ValueKey('record-filter-row'));
      expect(rowFinder, findsOneWidget);

      final allPos = tester.getCenter(find.descendant(of: rowFinder, matching: find.text('全部')));
      final unreceivedPos = tester.getCenter(find.descendant(of: rowFinder, matching: find.text('未领取')));
      final filterPos = tester.getCenter(find.descendant(of: rowFinder, matching: find.text('筛选')));
      final clearPos = tester.getCenter(find.descendant(of: rowFinder, matching: find.text('清除筛选')));

      expect((allPos.dy - unreceivedPos.dy).abs(), lessThan(2.0));
      expect((allPos.dy - filterPos.dy).abs(), lessThan(2.0));
      expect((allPos.dy - clearPos.dy).abs(), lessThan(2.0));
      expect(allPos.dx, lessThan(unreceivedPos.dx));
      expect(unreceivedPos.dx, lessThan(filterPos.dx));
      expect(filterPos.dx, lessThan(clearPos.dx));
    });

    testWidgets('RecordEditPage shows today & yesterday live events for quick date linking', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fixedNow = DateTime.utc(2026, 12, 28, 12, 0); // 20:00 Shanghai
      final eventStore = LiveEventStore(
        () => DatabaseHelper().database,
        clock: () => fixedNow,
      );
      await eventStore.saveEvent(
        const LiveEventDraft(
          title: '今日新世界树',
          occurredOn: '2026-12-28',
          venue: '上海·新世界树剧场',
        ),
      );
      await eventStore.saveEvent(
        const LiveEventDraft(
          title: '昨日上海猫',
          occurredOn: '2026-12-27',
          venue: '上海·MAO Livehouse',
        ),
      );
      // 3 days ago should NOT show in nearby links
      await eventStore.saveEvent(
        const LiveEventDraft(
          title: '旧场次',
          occurredOn: '2026-12-25',
        ),
      );

      final recordStore = RecordStore(
        () => DatabaseHelper().database,
        clock: () => fixedNow,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: chekiTheme(),
          home: RecordEditPage(store: recordStore),
        ),
      );
      await settleIo(tester);

      expect(find.byKey(const ValueKey('record-event-links')), findsOneWidget);
      expect(find.textContaining('今日新世界树'), findsOneWidget);
      expect(find.textContaining('昨日上海猫'), findsOneWidget);
      expect(find.textContaining('旧场次'), findsNothing);

      // Tap yesterday's event -> updates occurrence date field to 2026-12-27
      await tester.tap(find.textContaining('昨日上海猫'));
      await settleIo(tester);
      final dayField = tester.widget<TextField>(find.byKey(const ValueKey('record-day')));
      expect(dayField.controller?.text, '2026-12-27');

      // Manual date entry still works
      await tester.enterText(find.byKey(const ValueKey('record-day')), '2026-12-20');
      await settleIo(tester);
      expect(dayField.controller?.text, '2026-12-20');
    });
  });

  group('v1.7.2 BiPage Live Events tab', () {
    late BiFixture f;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      f = BiFixture();
      await f.open();
      await f.quantities();
    });
    tearDown(() async => f.close());

    testWidgets('BiPage switches to 偶活 BI with total spend, venues, and keeps period controls', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 900);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final eventStore = LiveEventStore(f.records.database);
      await eventStore.saveEvent(
        const LiveEventDraft(
          title: 'YGG IDOL FES',
          occurredOn: '2026-10-12',
          venue: '新世界树剧场',
          ticketPurchased: true,
          ticketPriceRaw: '78',
          attended: true,
          slots: [
            LiveEventSlotDraft(
              rawName: 'Sparkle',
              starred: true,
            ),
          ],
        ),
      );
      await eventStore.saveEvent(
        const LiveEventDraft(
          title: '广州猫夜场',
          occurredOn: '2026-10-14',
          venue: '广州猫',
          ticketPurchased: true,
          ticketPriceRaw: '120',
          attended: true,
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: chekiTheme(),
          home: Scaffold(
            body: BiPage(
              store: f.bi,
              records: f.records,
              initialPeriod: BiPeriod(BiScope.month, '2026-10-14'),
            ),
          ),
        ),
      );
      await settleIo(tester);

      // Existing period buttons stay intact
      expect(find.text('今日'), findsOneWidget);
      expect(find.text('周'), findsOneWidget);
      expect(find.text('月'), findsOneWidget);
      expect(find.text('年'), findsOneWidget);
      expect(find.text('所有'), findsOneWidget);

      // Switch to 偶活 BI tab
      final liveEventsTab = find.byKey(const ValueKey('live-events-bi'));
      expect(liveEventsTab, findsOneWidget);
      await tester.tap(liveEventsTab);
      await settleIo(tester);

      expect(find.byKey(const ValueKey('bi-view-liveEvents')), findsOneWidget);
      expect(find.byKey(const ValueKey('bi-total-oshi-spend')), findsOneWidget);
      expect(find.textContaining('总追星花费'), findsOneWidget);
      expect(find.textContaining('上海·新世界树剧场'), findsOneWidget);
      expect(find.textContaining('广州·MAO Livehouse'), findsOneWidget);
      expect(find.textContaining('Sparkle'), findsOneWidget);
    });
  });
}
