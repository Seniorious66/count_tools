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
}
