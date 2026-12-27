import 'package:count_tools/cheki/data/bi_query.dart';
import 'package:count_tools/cheki/domain/record_information.dart';
import 'package:count_tools/cheki/domain/ticket_information.dart';
import 'package:count_tools/cheki/ui/bi_page.dart';
import 'package:count_tools/cheki/ui/catalog_pages.dart';
import 'package:count_tools/cheki/ui/compact_record.dart';
import 'package:count_tools/cheki/ui/components.dart';
import 'package:count_tools/cheki/ui/record_pages.dart';
import 'package:count_tools/cheki/ui/theme.dart';
import 'package:count_tools/cheki/ui/ticket_pages.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'bi_fixture.dart';
import 'support/settle_io.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late BiFixture f;
  setUp(() async {
    f = BiFixture();
    await f.open();
  });
  tearDown(() => f.close());

  Future<void> mount(
    WidgetTester t,
    Widget child, {
    double width = 390,
    double height = 844,
    double scale = 1,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(width, height);
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: chekiTheme(),
        builder: (context, page) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: page!,
        ),
        home: child,
      ),
    );
    await settleIo(t);
  }

  testWidgets(
    'theme unifies ChoiceChip selection to Cheki blue and preserves font inheritance',
    (t) async {
      final theme = chekiTheme();
      expect(theme.chipTheme.selectedColor, ChekiColors.blue);
      expect(theme.chipTheme.checkmarkColor, ChekiColors.blueInk);
      await mount(
        t,
        Scaffold(
          body: ChoiceChip(
            label: const Text('全部'),
            selected: true,
            onSelected: (_) {},
          ),
        ),
      );
      expect(find.text('全部'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'home actions have icons and border separation; dated list omits duplicate card date while keeping semantics',
    (t) async {
      final semantics = t.ensureSemantics();
      await t.runAsync(() async {
        await f.record(2, [f.a, f.b]);
        await f.records.save(
          RecordInformation.fromMap({
            'member_ids': [f.a],
            'quantity': 1,
          }),
          operationId: 'undated-r10',
        );
      });
      await mount(
        t,
        Scaffold(
          body: RecordHomePage(store: f.records, ticketStore: f.tickets),
        ),
      );
      final leftBtn = t.getRect(find.byKey(const ValueKey('home-action-切')));
      final rightBtn = t.getRect(find.byKey(const ValueKey('home-action-券')));
      expect(leftBtn.width, rightBtn.width);
      expect(find.byIcon(Icons.add_a_photo_outlined), findsOneWidget);
      expect(find.byIcon(Icons.confirmation_number_outlined), findsOneWidget);
      final homeCard = t.widget<CompactRecordContent>(
        find.byType(CompactRecordContent).first,
      );
      expect(homeCard.showDate, isTrue);

      await mount(t, RecordListPage(store: f.records));
      final cards = t
          .widgetList<CompactRecordContent>(find.byType(CompactRecordContent))
          .toList();
      final datedCard = cards.firstWhere((c) => c.date == '2026-10-11');
      final undatedCard = cards.firstWhere((c) => c.date == '发生日期未填写');
      expect(datedCard.showDate, isFalse);
      expect(undatedCard.showDate, isTrue);
      // Group header still displays 2026-10-11 once, and semantics retains the date.
      expect(find.text('2026-10-11'), findsOneWidget);
      expect(
        find.semantics.byLabel(RegExp('2026-10-11.*晨星-A.*夜航-B')),
        findsOneWidget,
      );
      semantics.dispose();
    },
  );

  testWidgets(
    'statistics all-period hides disabled arrows, embeds period records link in card, and compacts single-day trend',
    (t) async {
      await t.runAsync(() => f.record(3, [f.a]));
      await mount(
        t,
        Scaffold(
          body: BiPage(
            store: f.bi,
            records: f.records,
            initialPeriod: BiPeriod(BiScope.all, '2026-10-14'),
          ),
        ),
      );
      expect(find.text('所有时间'), findsOneWidget);
      expect(find.byTooltip('上一期间'), findsNothing);
      expect(find.byTooltip('下一期间'), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('bi-statistics-body')),
          matching: find.text('查看所选期间记录'),
        ),
        findsOneWidget,
      );
      final singleDayPaint = t.getSize(
        find.byKey(const ValueKey('bi-daily-paint')),
      );
      expect(singleDayPaint.height, 28);

      await t.runAsync(
        () => f.records.save(
          RecordInformation.fromMap({
            'occurred_on': '2026-10-12',
            'quantity': 2,
            'member_ids': [f.b],
          }),
          operationId: 'second-day-r10',
        ),
      );
      await settleIo(t);
      final multiDayPaint = t.getSize(
        find.byKey(const ValueKey('bi-daily-paint')),
      );
      expect(multiDayPaint.height, 96);
    },
  );

  testWidgets(
    'ticket library places summary card on top and visually mutes zero or inactive definitions',
    (t) async {
      final activeDef = await t.runAsync(
        () => f.tickets.save(
          kind: 'definition',
          information: TicketInformation({
            'scope': 'personal',
            'group_id': f.groupA,
            'member_id': f.a,
            'size_id': f.three,
            'signature': 'signed',
            'active': true,
          }),
          operationId: 'r10-def-active',
        ),
      );
      final inactiveDef = await t.runAsync(
        () => f.tickets.save(
          kind: 'definition',
          information: TicketInformation({
            'scope': 'personal',
            'group_id': f.groupA,
            'member_id': f.a,
            'size_id': f.five,
            'signature': 'unsigned',
            'active': false,
          }),
          operationId: 'r10-def-inactive',
        ),
      );
      await t.runAsync(() => f.buy(activeDef!.id, 4, total: '200'));
      await mount(t, TicketLibraryPage(store: f.tickets));
      final buyBottom = t.getBottomLeft(find.text('购券')).dy;
      final summaryTop = t.getTopLeft(find.text('可用券')).dy;
      expect(summaryTop - buyBottom, greaterThanOrEqualTo(24));

      final activeCard = t.widget<ChekiCard>(
        find.byKey(ValueKey('ticket-stock-${activeDef!.id}')),
      );
      final inactiveCard = t.widget<ChekiCard>(
        find.byKey(ValueKey('ticket-stock-${inactiveDef!.id}')),
      );
      expect(activeCard.color, ChekiColors.surface);
      expect(inactiveCard.color, ChekiColors.background);
      expect(find.text('已停用'), findsOneWidget);
    },
  );

  testWidgets(
    'record edit left-aligns member field and review page aligns key-value columns',
    (t) async {
      await mount(t, RecordEditPage(store: f.records));
      final memberLabel = t.getTopLeft(find.text('参与成员'));
      final chooseLabel = t.getTopLeft(find.text('选择成员'));
      expect((chooseLabel.dx - memberLabel.dx).abs(), lessThanOrEqualTo(16));
      expect(find.text('初始已领取，不设实际领取时间'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('use-record-only')));
      await settleIo(t);
      await t.tap(find.text('核对'));
      await settleIo(t);
      expect(find.byType(RecordReviewPage), findsOneWidget);
      final keyRect = t.getRect(find.text('发生日期'));
      final valRect = t.getRect(find.text('2026-10-14'));
      expect(keyRect.right, lessThanOrEqualTo(valRect.left));
      expect((keyRect.top - valRect.top).abs(), lessThan(4));
    },
  );

  testWidgets(
    'management page keeps flat single-level cards and fits all entries on one screen without scrolling',
    (t) async {
      await mount(
        t,
        CatalogManagementPage(store: f.catalog),
        width: 390,
        height: 800,
      );
      for (final title in [
        'Cheki记录',
        '券种管理',
        '成员',
        '同人关联',
        '团体',
        '尺寸',
        '报表与导出',
        '备份与恢复',
        '数据导入与导出',
      ]) {
        final rect = t.getRect(find.text(title));
        expect(rect.top, greaterThanOrEqualTo(56), reason: title);
        expect(rect.bottom, lessThanOrEqualTo(800), reason: title);
      }
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'record card allocates adaptive full-row width and formats multi-member by group and color dots without 等N人',
    (t) async {
      final semantics = t.ensureSemantics();
      await mount(
        t,
        Scaffold(
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              ChekiCard(
                key: const ValueKey('card-single-long'),
                padding: const EdgeInsets.all(12),
                child: CompactRecordContent(
                  date: '2026-12-06',
                  members: const [
                    (name: 'yemeutsutsu-小梦', color: Color(0xFFE57399)),
                  ],
                  memberGroups: const ['yemeutsutsu'],
                  quantitySize: '1 张 · 三寸',
                  attributesReceipt: '带签 · 已领取',
                  cost: '花费：¥80',
                  onTap: () {},
                ),
              ),
              ChekiCard(
                key: const ValueKey('card-same-group'),
                padding: const EdgeInsets.all(12),
                child: CompactRecordContent(
                  date: '2026-12-05',
                  members: const [
                    (name: 'yemeutsutsu-小梦', color: Color(0xFFE57399)),
                    (name: 'yemeutsutsu-七海', color: Color(0xFF81C784)),
                  ],
                  memberGroups: const ['yemeutsutsu', 'yemeutsutsu'],
                  quantitySize: '2 张 · 三寸',
                  attributesReceipt: '带签 · 背签 · 已领取',
                  cost: '花费：¥160',
                  onTap: () {},
                ),
              ),
              ChekiCard(
                key: const ValueKey('card-cross-group'),
                padding: const EdgeInsets.all(12),
                child: CompactRecordContent(
                  date: '2026-12-04',
                  members: const [
                    (name: 'yemeutsutsu-Aoi', color: Color(0xFF5C9CE6)),
                    (name: '晨星-A', color: Color(0xFF123456)),
                    (name: 'Astoria-小夏', color: Color(0xFFFFB74D)),
                    (name: 'Astoria-小冬', color: Color(0xFF9575CD)),
                  ],
                  memberGroups: const [
                    'yemeutsutsu',
                    '晨星',
                    'Astoria',
                    'Astoria',
                  ],
                  quantitySize: '1 张 · 五寸',
                  attributesReceipt: '无签 · 未领取',
                  cost: '',
                  onTap: () {},
                ),
              ),
              ChekiCard(
                key: const ValueKey('card-extreme-right'),
                padding: const EdgeInsets.all(12),
                child: CompactRecordContent(
                  date: '发生日期未填写',
                  members: const [
                    (name: 'yemeutsutsu-小梦', color: Color(0xFFE57399)),
                  ],
                  memberGroups: const ['yemeutsutsu'],
                  quantitySize: '张数未填写 · 尺寸未填写',
                  attributesReceipt: '带签 · 背签 · 部分领取',
                  cost: '花费：¥123456',
                  onTap: () {},
                ),
              ),
            ],
          ),
        ),
        width: 390,
        height: 844,
      );

      // 1. Single long group gets significantly >50% width and fills row with right + 8dp gap.
      final singleCard = find.byKey(const ValueKey('card-single-long'));
      final left1 = t.getRect(
        find.descendant(
          of: singleCard,
          matching: find.byKey(const ValueKey('record-identity')),
        ),
      );
      final right1 = t.getRect(
        find.descendant(
          of: singleCard,
          matching: find.byKey(const ValueKey('record-facts')),
        ),
      );
      expect(left1.width, greaterThan(right1.width * 1.5));
      expect((right1.left - left1.right).round(), 8);
      expect((left1.width + 8 + right1.width).round(), 334);

      // 2. Same-group multi-member shows full group name + 2 dots, no 等2人.
      final sameCard = find.byKey(const ValueKey('card-same-group'));
      expect(
        find.descendant(of: sameCard, matching: find.text('yemeutsutsu')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: sameCard, matching: find.text('等2人')),
        findsNothing,
      );
      expect(
        find.descendant(
          of: sameCard,
          matching: find.byKey(const ValueKey('record-color-dot-0')),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: sameCard,
          matching: find.byKey(const ValueKey('record-color-dot-1')),
        ),
        findsOneWidget,
      );

      // 3. Cross-group multi-member formats each distinct group with 3-letter auto abbreviation, keeps all 4 color dots & full Semantics.
      final crossCard = find.byKey(const ValueKey('card-cross-group'));
      expect(
        find.descendant(
          of: crossCard,
          matching: find.text('YMT · 晨星 · AST'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: crossCard, matching: find.text('等4人')),
        findsNothing,
      );
      for (var i = 0; i < 4; i++) {
        expect(
          find.descendant(
            of: crossCard,
            matching: find.byKey(ValueKey('record-color-dot-$i')),
          ),
          findsOneWidget,
        );
      }
      expect(
        find.semantics.byLabel(
          RegExp('yemeutsutsu-Aoi.*晨星-A.*Astoria-小夏.*Astoria-小冬'),
        ),
        findsOneWidget,
      );

      // 4. Extreme right-side text respects 42% cap without crushing left.
      final extremeCard = find.byKey(const ValueKey('card-extreme-right'));
      final leftE = t.getRect(
        find.descendant(
          of: extremeCard,
          matching: find.byKey(const ValueKey('record-identity')),
        ),
      );
      final rightE = t.getRect(
        find.descendant(
          of: extremeCard,
          matching: find.byKey(const ValueKey('record-facts')),
        ),
      );
      expect(rightE.width, lessThanOrEqualTo((334 - 8) * 0.42 + 0.5));
      expect(leftE.width, greaterThanOrEqualTo((334 - 8) * 0.57));
      expect(t.takeException(), isNull);
      semantics.dispose();
    },
  );
}
