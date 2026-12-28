import 'package:flutter/material.dart';
import '../data/bi_query.dart';
import '../data/event_bi_query.dart';
import '../data/event_store.dart';
import '../domain/live_event_contract.dart';
import '../domain/venue_lookup.dart';
import 'theme.dart';

/// Live Events BI & Total Oshi Spending (Cheki + Tickets, excluding gifts) panel
/// rendered inside the existing Statistics (`统计`) page under the `偶活` view.
class EventBiPanel extends StatefulWidget {
  const EventBiPanel({
    required this.source,
    required this.period,
    required this.eventStore,
    this.groupId,
    super.key,
  });

  final BiSnapshot source;
  final BiPeriod period;
  final LiveEventStore eventStore;
  final String? groupId;

  @override
  State<EventBiPanel> createState() => _EventBiPanelState();
}

class _EventBiPanelState extends State<EventBiPanel> {
  late Future<(List<LiveEvent>, List<VenueRule>)> _data;

  @override
  void initState() {
    super.initState();
    _data = _load();
  }

  @override
  void didUpdateWidget(covariant EventBiPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source ||
        oldWidget.period.anchor != widget.period.anchor ||
        oldWidget.period.scope != widget.period.scope ||
        oldWidget.groupId != widget.groupId) {
      _data = _load();
    }
  }

  Future<(List<LiveEvent>, List<VenueRule>)> _load() async {
    final events = await widget.eventStore.listEvents();
    final rules = await VenueLookup.loadCustomRules();
    return (events, rules);
  }

  String _fmtYuan(double v) =>
      v == v.truncateToDouble() ? v.toInt().toString() : v.toStringAsFixed(2);

  Future<void> _manageVenueAliases(List<VenueRule> currentRules) async {
    final rules = List<VenueRule>.from(currentRules);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              16,
              16,
              16,
              MediaQuery.of(ctx).viewInsets.bottom + 16,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Text(
                      '场馆别名映射（城市隔离）',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                    ),
                    const Spacer(),
                    TextButton.icon(
                      onPressed: () async {
                        final added = await _showAddRuleDialog(ctx);
                        if (added != null) {
                          rules.add(added);
                          await VenueLookup.saveCustomRules(rules);
                          setLocal(() {});
                        }
                      },
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('新增'),
                    ),
                  ],
                ),
                const Text(
                  '已内置常见 Livehouse（上海新世界树、各地 MAO/VAS/育音堂等）并自动按城市隔离，可在此补充个人别名。',
                  style: TextStyle(fontSize: 12, color: ChekiColors.muted),
                ),
                const SizedBox(height: 10),
                if (rules.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 16),
                    child: Center(
                      child: Text(
                        '暂无自定义别名（已启用内置场馆词典）',
                        style: TextStyle(color: ChekiColors.muted, fontSize: 13),
                      ),
                    ),
                  )
                else
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 260),
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: rules.length,
                      separatorBuilder: (_, _) =>
                          const Divider(height: 1, color: ChekiColors.line),
                      itemBuilder: (_, i) {
                        final r = rules[i];
                        return ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            r.canonicalName,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: Text(
                            '${r.city != null ? '[${r.city}] ' : ''}${r.aliases.join('、')}',
                            style: const TextStyle(fontSize: 12),
                          ),
                          trailing: IconButton(
                            icon: const Icon(Icons.delete_outline, size: 18),
                            onPressed: () async {
                              rules.removeAt(i);
                              await VenueLookup.saveCustomRules(rules);
                              setLocal(() {});
                            },
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    if (mounted) setState(() => _data = _load());
  }

  Future<VenueRule?> _showAddRuleDialog(BuildContext ctx) async {
    final canonCtrl = TextEditingController();
    final cityCtrl = TextEditingController();
    final aliasCtrl = TextEditingController();
    final saved = await showDialog<VenueRule>(
      context: ctx,
      builder: (dctx) => AlertDialog(
        title: const Text('新增场馆别名'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: canonCtrl,
                decoration: const InputDecoration(
                  labelText: '标准场馆名',
                  hintText: '如 上海·星梦剧院',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: cityCtrl,
                decoration: const InputDecoration(
                  labelText: '所属城市（可选，防跨城误并）',
                  hintText: '如 上海 / 广州',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: aliasCtrl,
                decoration: const InputDecoration(
                  labelText: '别名关键词（逗号分隔）',
                  hintText: '星梦, 星梦剧场, 嘉兴路267',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              final canon = canonCtrl.text.trim();
              if (canon.isEmpty) return;
              final aliases = aliasCtrl.text
                  .split(RegExp(r'[,，、\n]+'))
                  .map((s) => s.trim())
                  .where((s) => s.isNotEmpty)
                  .toList();
              final city = cityCtrl.text.trim();
              Navigator.pop(
                dctx,
                VenueRule(
                  canonicalName: canon,
                  city: city.isEmpty ? null : city,
                  aliases: aliases,
                ),
              );
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      canonCtrl.dispose();
      cityCtrl.dispose();
      aliasCtrl.dispose();
    });
    return saved;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<(List<LiveEvent>, List<VenueRule>)>(
      future: _data,
      builder: (context, snap) {
        if (snap.hasError) {
          return TextButton(
            onPressed: () => setState(() => _data = _load()),
            child: const Text('偶活统计读取失败，点击重试'),
          );
        }
        if (!snap.hasData) {
          return const Padding(
            padding: EdgeInsets.all(20),
            child: Center(child: CircularProgressIndicator()),
          );
        }

        final (events, customRules) = snap.data!;
        final chekiSpend = computeChekiCashSpend(
          widget.source,
          widget.period,
          groupId: widget.groupId,
        );
        final groupNames = {
          for (final g in widget.source.records.groups.values) g.id: g.name,
        };
        final report = computeEventBi(
          events: events,
          period: widget.period,
          chekiSpend: chekiSpend,
          groupId: widget.groupId,
          groupNamesById: groupNames,
          customVenueRules: customRules,
        );

        final totalSpend = report.totalOshiSpend;
        final chekiRatio = totalSpend > 0 ? report.chekiSpend / totalSpend : 0.0;
        final ticketRatio =
            totalSpend > 0 ? report.totalTicketSpend / totalSpend : 0.0;

        return Column(
          key: const ValueKey('bi-view-liveEvents'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 1. Total Oshi Spending (Cheki + Tickets, excluding gifts)
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: ChekiColors.background,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '总追星花费（Cheki + 偶活门票，不含赠券）',
                    style: TextStyle(fontSize: 12, color: ChekiColors.muted),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '¥${_fmtYuan(totalSpend)}',
                    key: const ValueKey('bi-total-oshi-spend'),
                    style: const TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w700,
                      color: ChekiColors.ink,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: SizedBox(
                      height: 8,
                      child: totalSpend <= 0
                          ? const ColoredBox(color: ChekiColors.line)
                          : Row(
                              children: [
                                if (chekiRatio > 0)
                                  Expanded(
                                    flex: (chekiRatio * 1000).round().clamp(1, 1000),
                                    child: const ColoredBox(
                                      color: ChekiColors.blueInk,
                                    ),
                                  ),
                                if (ticketRatio > 0)
                                  Expanded(
                                    flex: (ticketRatio * 1000).round().clamp(1, 1000),
                                    child: const ColoredBox(
                                      color: ChekiColors.pinkInk,
                                    ),
                                  ),
                              ],
                            ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 14,
                    runSpacing: 4,
                    children: [
                      _legendDot(
                        ChekiColors.blueInk,
                        'Cheki ¥${_fmtYuan(report.chekiSpend)}',
                      ),
                      _legendDot(
                        ChekiColors.pinkInk,
                        '偶活门票 ¥${_fmtYuan(report.totalTicketSpend)}',
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // 2. Live Events Overview (split blue/pink card)
            ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: ColoredBox(
                        color: ChekiColors.blue,
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                '感兴趣 / 已入场',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: ChekiColors.blueInk,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '${report.interestedCount} / ${report.attendedCount} 场',
                                key: const ValueKey('bi-event-counts'),
                                style: const TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w600,
                                  color: ChekiColors.blueInk,
                                ),
                              ),
                              if (report.interestedCount > 0) ...[
                                const SizedBox(height: 2),
                                Text(
                                  '购票 ${report.boughtCount} 场 (${((report.buyRate ?? 0) * 100).round()}%)',
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    color: ChekiColors.blueInk,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: ColoredBox(
                        color: ChekiColors.pink,
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                '门票总计',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: ChekiColors.pinkInk,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '¥${_fmtYuan(report.totalTicketSpend)}',
                                key: const ValueKey('bi-event-ticket-total'),
                                style: const TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w600,
                                  color: ChekiColors.pinkInk,
                                ),
                              ),
                              if (report.avgTicketSpend != null) ...[
                                const SizedBox(height: 2),
                                Text(
                                  '场均 ¥${_fmtYuan(report.avgTicketSpend!)}',
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    color: ChekiColors.pinkInk,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),

            // 3. Top Venues (city-aware fuzzy lookup!)
            Row(
              children: [
                const Text(
                  '常去场馆',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: ChekiColors.ink,
                  ),
                ),
                const Spacer(),
                TextButton.icon(
                  key: const ValueKey('bi-venue-alias-button'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () => _manageVenueAliases(customRules),
                  icon: const Icon(Icons.tune, size: 16),
                  label: const Text('场馆别名', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
            if (report.topVenues.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 10),
                child: Text(
                  '当前时间范围暂无场馆记录',
                  style: TextStyle(fontSize: 13, color: ChekiColors.muted),
                ),
              )
            else ...[
              for (final v in report.topVenues.take(8))
                _barRow(
                  label: v.canonicalVenue,
                  valueText:
                      '${v.attendedCount > 0 ? '入场 ${v.attendedCount} / ' : ''}共 ${v.totalCount} 场'
                      '${v.ticketSpend > 0 ? ' · ¥${_fmtYuan(v.ticketSpend)}' : ''}',
                  ratio: report.topVenues.first.totalCount == 0
                      ? 0
                      : v.totalCount / report.topVenues.first.totalCount,
                  barColor: ChekiColors.blueInk,
                  bgColor: ChekiColors.blue,
                ),
            ],
            const SizedBox(height: 16),

            // 4. Top Performing Groups Seen (at attended events)
            const Text(
              '最常看团（已入场）',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: ChekiColors.ink,
              ),
            ),
            const SizedBox(height: 8),
            if (report.topGroups.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 10),
                child: Text(
                  '当前时间范围暂无已入场演出团记录',
                  style: TextStyle(fontSize: 13, color: ChekiColors.muted),
                ),
              )
            else ...[
              for (final g in report.topGroups.take(10))
                _barRow(
                  label: g.name,
                  valueText:
                      '${g.seenCount} 场${g.starredCount > 0 ? ' · ★${g.starredCount}' : ''}',
                  ratio: report.topGroups.first.seenCount == 0
                      ? 0
                      : g.seenCount / report.topGroups.first.seenCount,
                  barColor: ChekiColors.pinkInk,
                  bgColor: ChekiColors.pink,
                ),
            ],
          ],
        );
      },
    );
  }

  Widget _legendDot(Color color, String label) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
      const SizedBox(width: 5),
      Text(label, style: const TextStyle(fontSize: 12, color: ChekiColors.ink)),
    ],
  );

  Widget _barRow({
    required String label,
    required String valueText,
    required double ratio,
    required Color barColor,
    required Color bgColor,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: ChekiColors.ink,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                valueText,
                style: const TextStyle(fontSize: 12, color: ChekiColors.muted),
              ),
            ],
          ),
          const SizedBox(height: 4),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: SizedBox(
              height: 6,
              width: double.infinity,
              child: ColoredBox(
                color: bgColor,
                child: FractionallySizedBox(
                  alignment: Alignment.centerLeft,
                  widthFactor: ratio.clamp(0.0, 1.0),
                  child: ColoredBox(color: barColor),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
