import 'package:flutter/material.dart';
import '../../data/database/data_base.dart';
import '../data/event_store.dart';
import '../data/record_store.dart';
import '../data/ticket_store.dart';
import 'event_pages.dart';
import 'event_settings_cards.dart';
import 'ticket_pages.dart';
import '../../value/info.dart';
import 'catalog_pages.dart';
import 'components.dart';
import 'record_pages.dart';
import '../data/bi_query.dart';
import 'bi_page.dart';

/// Application shell with 5 bottom destinations (首页 / 偶活 / 记录 / 券库 / 统计).
class ChekiAppShell extends StatelessWidget {
  const ChekiAppShell({super.key});
  @override
  Widget build(BuildContext context) {
    final store = RecordStore(() => DatabaseHelper().database);
    final tickets = TicketStore(() => DatabaseHelper().database);
    final events = LiveEventStore(() => DatabaseHelper().database);
    return ChekiShell(
      destinations: [
        ChekiDestination(
          id: 'home',
          label: '首页',
          icon: Icons.home_outlined,
          page: RecordHomePage(store: store, ticketStore: tickets),
        ),
        ChekiDestination(
          id: 'events',
          label: '偶活',
          icon: Icons.event_note_outlined,
          page: LiveEventListPage(store: events),
        ),
        ChekiDestination(
          id: 'records',
          label: '记录',
          icon: Icons.notes,
          page: RecordListPage(store: store, embedded: true),
        ),
        ChekiDestination(
          id: 'tickets',
          label: '券库',
          icon: Icons.confirmation_number_outlined,
          page: TicketLibraryPage(store: tickets, embedded: true),
        ),
        ChekiDestination(
          id: 'statistics',
          label: '统计',
          icon: Icons.bar_chart,
          page: BiPage(store: BiStore(store.database), records: store),
        ),
      ],
      onManage: () async {
        await Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => CatalogManagementPage()),
        );
        RecordStore.invalidateReads();
        TicketStore.invalidateReads();
        LiveEventStore.invalidateReads();
      },
      actions: [
        IconButton(
          tooltip: '打开设置',
          icon: const Icon(Icons.settings),
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => ChekiSettingsPage(eventStore: events),
            ),
          ),
        ),
      ],
    );
  }
}

class ChekiSettingsPage extends StatelessWidget {
  const ChekiSettingsPage({this.eventStore, super.key});
  final LiveEventStore? eventStore;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('设置')),
    body: SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const VisionLlmSettingsCard(),
            const SizedBox(height: 8),
            NasArchiveSettingsCard(
              eventStore:
                  eventStore ?? LiveEventStore(() => DatabaseHelper().database),
            ),
            const SizedBox(height: 8),
            const ChekiCard(
              padding: EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  Text('版本'),
                  Text('${AppInfo.appVersion} (${AppInfo.versionCode})'),
                ],
              ),
            ),
            const SizedBox(height: 8),
            ChekiCard(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              child: ListTile(
                dense: true,
                visualDensity: VisualDensity.compact,
                contentPadding: EdgeInsets.zero,
                title: const Text('关于'),
                trailing: const Icon(Icons.chevron_right, size: 20),
                onTap: () => showAboutDialog(
                  context: context,
                  applicationName: 'Cheki账本',
                  applicationVersion:
                      '${AppInfo.appVersion} (${AppInfo.versionCode})',
                  applicationLegalese:
                      '基于 fmqwd/count_tools 的个人客制化项目。\n沿用 Apache License 2.0。\n原作者 Copyright © 2024 fmqwd。',
                ),
              ),
            ),
            const SizedBox(height: 8),
            PosterStorageCard(
              eventStore:
                  eventStore ?? LiveEventStore(() => DatabaseHelper().database),
            ),
          ],
        ),
      ),
    ),
  );
}
