import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../data/event_store.dart';
import '../data/nas_archive_store.dart';
import '../data/poster_store.dart';
import '../data/vision_llm_client.dart';
import '../data/vision_llm_settings.dart';
import '../domain/live_event_contract.dart';
import '../domain/record_contract.dart';
import '../domain/tt_parse_contract.dart';
import '../domain/venue_lookup.dart';
import 'components.dart';
import 'event_settings_cards.dart';
import 'theme.dart';

enum _EventFilter { all, attended, bought }

class LiveEventListPage extends StatefulWidget {
  const LiveEventListPage({
    required this.store,
    this.posterStoreLoader,
    this.mediaPicker,
    this.llmClient,
    this.llmSettingsStore,
    this.nasStore,
    super.key,
  });

  final LiveEventStore store;
  final Future<PosterStore> Function()? posterStoreLoader;
  final PosterMediaPicker? mediaPicker;
  final VisionLlmClient? llmClient;
  final VisionLlmSettingsStore? llmSettingsStore;
  final NasArchiveStore? nasStore;

  @override
  State<LiveEventListPage> createState() => _LiveEventListPageState();
}

class _LiveEventListPageState extends State<LiveEventListPage> {
  late Future<List<LiveEvent>> _events;
  PosterStore? _posters;
  StreamSubscription<void>? _sub;
  _EventFilter _filter = _EventFilter.all;
  final _search = TextEditingController();
  bool _parsing = false;

  @override
  void initState() {
    super.initState();
    _events = widget.store.listEvents();
    _sub = LiveEventStore.changes.listen((_) {
      if (mounted) _reload();
    });
    _initPosters();
  }

  Future<void> _initPosters() async {
    try {
      final loader = widget.posterStoreLoader ?? PosterStore.app;
      final ps = await loader();
      if (!mounted) return;
      setState(() => _posters = ps);
      // Silent foreground catch-up if a weekly Tuesday LAN window was missed.
      unawaited(
        (widget.nasStore ?? NasArchiveStore())
            .catchUpIfMissedTuesday(eventStore: widget.store, posterStore: ps)
            .catchError((_) => null),
      );
    } catch (_) {
      // Ignore in isolated widget tests without platform path_provider.
    }
  }

  void _reload() => setState(() {
    _events = widget.store.listEvents();
  });

  @override
  void dispose() {
    _sub?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _createEvent() async {
    final created = await Navigator.of(context).push<LiveEvent>(
      MaterialPageRoute(
        builder: (_) => LiveEventEditPage(store: widget.store),
      ),
    );
    if (mounted && created != null) {
      await _openDetail(created.id);
    }
  }

  Future<void> _uploadAndParsePoster() async {
    if (_parsing) return;
    final settingsStore = widget.llmSettingsStore ?? VisionLlmSettingsStore();
    final cfg = await settingsStore.load();
    final primary = cfg.primaryProfile;
    if (primary == null || !primary.isConfigured) {
      if (!mounted) return;
      final goSettings = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('尚未配置 AI 识图模型'),
          content: const Text(
            '请先在「AI 识图模型设置」中填入 API Key（推荐主力 Qwen qwen4-max + 并行无思考复核 Alaya deepseek-v4.1-flash）。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('稍后'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('去配置'),
            ),
          ],
        ),
      );
      if (goSettings == true && mounted) {
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) =>
                VisionLlmSettingsPage(settingsStore: settingsStore),
          ),
        );
      }
      return;
    }

    final picker = widget.mediaPicker ?? PosterMediaPicker();
    PickedPosterImage? picked;
    try {
      picked = await picker.pickPoster();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('选图失败：$e')));
      }
      return;
    }
    if (picked == null || !mounted) return;

    final crosscheck = cfg.crosscheckProfile;

    setState(() => _parsing = true);
    await picker.beginParseKeepAlive();
    if (!mounted) {
      await picker.endParseKeepAlive();
      return;
    }
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              SizedBox(width: 14),
              Expanded(child: Text('正在识图…')),
            ],
          ),
        ),
      ),
    );

    try {
      final knownGroups = cfg.injectLocalCatalog
          ? await widget.store.listActiveGroupNames()
          : const <String>[];
      final client = widget.llmClient ?? VisionLlmClient();
      final parsed = await client.parseWithOptionalCrosscheck(
        primary: primary,
        crosscheck: crosscheck,
        imageBytes: picked.llmBytes,
        knownGroupNames: knownGroups,
      );

      final ps = _posters ?? await (widget.posterStoreLoader ?? PosterStore.app)();
      final customVenueRules = await VenueLookup.loadCustomRules();
      final canonicalVenue = parsed.venue == null
          ? null
          : VenueLookup.resolve(parsed.venue, customRules: customVenueRules);
      final saved = await widget.store.saveEvent(
        LiveEventDraft(
          title: parsed.title,
          occurredOn: parsed.occurredOn,
          venue: canonicalVenue,
          openTime: parsed.openTime,
          startTime: parsed.startTime,
          parseModelLabel: parsed.primaryModelLabel,
          slots: parsed.slots,
        ),
        eventId: null,
        autoCreateGroups: true,
        action: 'create',
      );
      final savedPaths = await ps.savePosterBytes(
        eventId: saved.id,
        originalBytes: picked.originalBytes,
        thumbBytes: picked.thumbBytes,
      );
      await widget.store.saveEvent(
        LiveEventDraft(
          title: saved.title,
          occurredOn: saved.occurredOn,
          venue: saved.venue,
          openTime: saved.openTime,
          startTime: saved.startTime,
          posterThumbPath: savedPaths.thumbRel,
          posterOriginalPath: savedPaths.originalRel,
          parseModelLabel: saved.parseModelLabel,
          slots: parsed.slots,
        ),
        eventId: saved.id,
        autoCreateGroups: false,
        action: 'update',
      );

      if (parsed.crosscheckDiffs.isNotEmpty) {
        await CrosscheckCacheStore(ps).saveDiffs(
          saved.id,
          diffs: parsed.crosscheckDiffs,
          crosscheckModelLabel: parsed.crosscheckModelLabel,
        );
      }

      if (mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        setState(() {
          _posters = ps;
          _parsing = false;
        });
        if (parsed.crosscheckDiffs.isNotEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                '已自动保存（${parsed.slots.length} 个时段，复核发现 ${parsed.crosscheckDiffs.length} 处差异已标出）',
              ),
            ),
          );
        }
        await _openDetail(saved.id);
      }
    } catch (e) {
      if (mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        setState(() => _parsing = false);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('识图失败：$e')));
      }
    } finally {
      await picker.endParseKeepAlive();
    }
  }

  Future<void> _openDetail(String eventId) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => LiveEventDetailPage(
          store: widget.store,
          eventId: eventId,
          posterStore: _posters,
          llmClient: widget.llmClient,
          llmSettingsStore: widget.llmSettingsStore,
          nasStore: widget.nasStore,
        ),
      ),
    );
  }

  List<LiveEvent> _applyFilter(List<LiveEvent> all) {
    final q = _search.text.trim().toLowerCase();
    return all.where((ev) {
      switch (_filter) {
        case _EventFilter.all:
          break;
        case _EventFilter.attended:
          if (!ev.attended) return false;
          break;
        case _EventFilter.bought:
          if (!ev.ticketPurchased) return false;
          break;
      }
      if (q.isEmpty) return true;
      if (ev.title.toLowerCase().contains(q)) return true;
      if ((ev.venue ?? '').toLowerCase().contains(q)) return true;
      return ev.slots.any((s) => s.rawName.toLowerCase().contains(q));
    }).toList();
  }

  String _formatMoney(double amount) =>
      amount == amount.truncateToDouble()
      ? amount.toInt().toString()
      : amount.toStringAsFixed(2);

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<LiveEvent>>(
      future: _events,
      builder: (context, snap) {
        if (snap.hasError) {
          return Center(
            child: TextButton(
              onPressed: _reload,
              child: const Text('偶活读取失败，点击重试'),
            ),
          );
        }
        if (!snap.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final all = snap.data!;
        final attendedCount = all.where((e) => e.attended).length;
        final boughtCount = all.where((e) => e.ticketPurchased).length;
        final totalTicket = all
            .where((e) => e.ticketPurchased)
            .fold<double>(0, (sum, e) => sum + (e.ticketPriceNumber ?? 0));
        final visible = _applyFilter(all);
        final now = widget.store.clock();
        final sorted = sortLiveEventsForDisplay(visible, now);

        return RefreshIndicator(
          onRefresh: () async {
            _reload();
            await _events;
          },
          child: ListView(
            padding: const EdgeInsets.all(16),
            physics: const AlwaysScrollableScrollPhysics(),
            children: [
              // Split blue/pink overview matching home aesthetics
              ClipRRect(
                borderRadius: BorderRadius.circular(18),
                child: IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: ColoredBox(
                          color: ChekiColors.blue,
                          child: Padding(
                            padding: const EdgeInsets.all(14),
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
                                  '${all.length} / $attendedCount 场',
                                  style: const TextStyle(
                                    fontSize: 22,
                                    fontWeight: FontWeight.w600,
                                    color: ChekiColors.blueInk,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      Expanded(
                        child: ColoredBox(
                          color: ChekiColors.pink,
                          child: Padding(
                            padding: const EdgeInsets.all(14),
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
                                  '¥${_formatMoney(totalTicket)}',
                                  style: const TextStyle(
                                    fontSize: 22,
                                    fontWeight: FontWeight.w600,
                                    color: ChekiColors.pinkInk,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: FilledButton.icon(
                      key: const ValueKey('event-upload-tt-button'),
                      onPressed: _parsing ? null : _uploadAndParsePoster,
                      icon: const Icon(Icons.auto_awesome, size: 18),
                      label: const Text('上传 TT 图识图'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 2,
                    child: OutlinedButton.icon(
                      key: const ValueKey('event-create-button'),
                      onPressed: _createEvent,
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('手动新建'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                key: const ValueKey('event-filter-row'),
                children: [
                  Expanded(
                    child: _EventFilterPill(
                      key: const ValueKey('event-filter-all'),
                      label: '全部 (${all.length})',
                      selected: _filter == _EventFilter.all,
                      onTap: () => setState(() => _filter = _EventFilter.all),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _EventFilterPill(
                      key: const ValueKey('event-filter-attended'),
                      label: '已入场 ($attendedCount)',
                      selected: _filter == _EventFilter.attended,
                      onTap: () =>
                          setState(() => _filter = _EventFilter.attended),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _EventFilterPill(
                      key: const ValueKey('event-filter-bought'),
                      label: '已买票 ($boughtCount)',
                      selected: _filter == _EventFilter.bought,
                      onTap: () =>
                          setState(() => _filter = _EventFilter.bought),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('event-search'),
                controller: _search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  hintText: '搜活动、场地或演出团…',
                  prefixIcon: const Icon(Icons.search, size: 20),
                  isDense: true,
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : IconButton(
                          onPressed: () {
                            _search.clear();
                            setState(() {});
                          },
                          icon: const Icon(Icons.clear, size: 18),
                        ),
                ),
              ),
              const SizedBox(height: 12),
              if (visible.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 32),
                  child: Center(
                    child: Text(
                      all.isEmpty ? '还没有偶活记录，点击上方新建' : '没有匹配的偶活场次',
                      style: const TextStyle(color: ChekiColors.muted),
                    ),
                  ),
                )
              else ...[
                for (final ev in sorted.upcoming)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _EventListCard(
                      event: ev,
                      isLiveNow: ev.isLiveActiveAt(now),
                      posterFile: _posters?.resolveRelative(
                        ev.posterThumbPath ?? ev.posterOriginalPath,
                      ),
                      onTap: () => _openDetail(ev.id),
                    ),
                  ),
                if (sorted.upcoming.isNotEmpty && sorted.finished.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4, bottom: 10),
                    child: Row(
                      children: [
                        const Expanded(child: Divider(color: ChekiColors.line)),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          child: Text(
                            '已结束 (${sorted.finished.length})',
                            style: const TextStyle(
                              fontSize: 12,
                              color: ChekiColors.muted,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        const Expanded(child: Divider(color: ChekiColors.line)),
                      ],
                    ),
                  ),
                for (final ev in sorted.finished)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _EventListCard(
                      event: ev,
                      isLiveNow: false,
                      posterFile: _posters?.resolveRelative(
                        ev.posterThumbPath ?? ev.posterOriginalPath,
                      ),
                      onTap: () => _openDetail(ev.id),
                    ),
                  ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _EventListCard extends StatelessWidget {
  const _EventListCard({
    required this.event,
    required this.onTap,
    this.isLiveNow = false,
    this.posterFile,
  });

  final LiveEvent event;
  final bool isLiveNow;
  final File? posterFile;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final hasFile = posterFile != null && posterFile!.existsSync();
    return ChekiCard(
      padding: const EdgeInsets.all(12),
      child: InkWell(
        key: ValueKey('event-card-${event.id}'),
        onTap: onTap,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: hasFile
                  ? Image.file(
                      posterFile!,
                      width: 56,
                      height: 76,
                      fit: BoxFit.cover,
                    )
                  : Container(
                      width: 56,
                      height: 76,
                      color: ChekiColors.blue,
                      alignment: Alignment.center,
                      child: const Icon(
                        Icons.event_note_outlined,
                        color: ChekiColors.blueInk,
                      ),
                    ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          event.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: ChekiColors.ink,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        event.ticketPurchased
                            ? (event.ticketPriceRaw != null
                                  ? '¥${event.ticketPriceRaw}'
                                  : '已买票')
                            : '未购票',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: event.ticketPurchased
                              ? ChekiColors.pinkInk
                              : ChekiColors.muted,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    [
                      if (event.occurredOn != null) event.occurredOn!,
                      if (event.venue != null && event.venue!.isNotEmpty)
                        event.venue!,
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      color: ChekiColors.muted,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      if (isLiveNow)
                        _tag('进行中', const Color(0xFFFDE8E8), const Color(0xFFD93025)),
                      if (event.attended)
                        _tag('已入场', ChekiColors.successSurface, ChekiColors.success),
                      if (event.ticketPurchased)
                        _tag('已买票', ChekiColors.pink, ChekiColors.pinkInk)
                      else
                        _tag('感兴趣', ChekiColors.warningSurface, ChekiColors.warning),
                      if (event.groupCount > 0)
                        _tag('${event.groupCount} 团', ChekiColors.background, ChekiColors.muted),
                      if (event.isOvernight)
                        _tag('彻夜', ChekiColors.pink, ChekiColors.pinkInk),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tag(String label, Color bg, Color fg) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
    decoration: BoxDecoration(
      color: bg,
      borderRadius: BorderRadius.circular(6),
    ),
    child: Text(
      label,
      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: fg),
    ),
  );
}

class _EventFilterPill extends StatelessWidget {
  const _EventFilterPill({
    required this.label,
    required this.selected,
    required this.onTap,
    super.key,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? ChekiColors.blue : ChekiColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(
          color: selected ? ChekiColors.blueInk.withValues(alpha: 0.35) : ChekiColors.line,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          child: Center(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected ? ChekiColors.blueInk : ChekiColors.ink,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class LiveEventDetailPage extends StatefulWidget {
  const LiveEventDetailPage({
    required this.store,
    required this.eventId,
    this.posterStore,
    this.llmClient,
    this.llmSettingsStore,
    this.nasStore,
    super.key,
  });

  final LiveEventStore store;
  final String eventId;
  final PosterStore? posterStore;
  final VisionLlmClient? llmClient;
  final VisionLlmSettingsStore? llmSettingsStore;
  final NasArchiveStore? nasStore;

  @override
  State<LiveEventDetailPage> createState() => _LiveEventDetailPageState();
}

class _LiveEventDetailPageState extends State<LiveEventDetailPage> {
  late Future<LiveEvent?> _future;
  StreamSubscription<void>? _sub;
  Timer? _clockTimer;
  bool _starredOnly = false;
  bool _reparsing = false;
  Map<int, CrosscheckSlotDiff> _diffs = const {};
  String? _crosscheckModelLabel;

  @override
  void initState() {
    super.initState();
    _future = widget.store.getEvent(widget.eventId);
    _loadDiffs();
    _sub = LiveEventStore.changes.listen((_) {
      if (mounted) _reload();
    });
  }

  void _syncClockTimer(bool active) {
    if (active) {
      _clockTimer ??= Timer.periodic(const Duration(seconds: 30), (_) {
        if (mounted) setState(() {});
      });
    } else {
      _clockTimer?.cancel();
      _clockTimer = null;
    }
  }

  Future<void> _loadDiffs() async {
    final ps = widget.posterStore;
    if (ps == null) return;
    final loaded = await CrosscheckCacheStore(ps).loadDiffs(widget.eventId);
    if (!mounted) return;
    setState(() {
      _diffs = loaded.diffs;
      _crosscheckModelLabel = loaded.modelLabel;
    });
  }

  void _reload() {
    setState(() {
      _future = widget.store.getEvent(widget.eventId);
    });
    _loadDiffs();
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _reparseWithModel(LiveEvent ev) async {
    if (_reparsing) return;
    final settingsStore = widget.llmSettingsStore ?? VisionLlmSettingsStore();
    final cfg = await settingsStore.load();
    final configured = cfg.configuredProfiles;
    if (configured.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先在设置中配置至少一个 AI 识图模型')),
      );
      return;
    }

    if (!mounted) return;
    final chosen = await showModalBottomSheet<LlmModelProfile>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text(
                '选择模型重新识别',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
              ),
            ),
            for (final p in configured)
              ListTile(
                title: Text(p.name),
                subtitle: Text(
                  '${p.model}${p.enableThinking ? '（思考）' : ''}',
                ),
                trailing: p.model == ev.parseModelLabel
                    ? const Icon(Icons.check, color: ChekiColors.blueInk)
                    : null,
                onTap: () => Navigator.pop(ctx, p),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (chosen == null || !mounted) return;

    final picker = PosterMediaPicker();
    setState(() => _reparsing = true);
    await picker.beginParseKeepAlive();
    if (!mounted) {
      await picker.endParseKeepAlive();
      return;
    }
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              const SizedBox(width: 14),
              const Expanded(child: Text('正在重新识别…')),
            ],
          ),
        ),
      ),
    );

    try {
      Uint8List? bytes;
      final origFile = widget.posterStore?.resolveRelative(
        ev.posterOriginalPath,
      );
      if (origFile != null && await origFile.exists()) {
        bytes = await origFile.readAsBytes();
      } else if (ev.posterRemoteRef != null) {
        bytes = await (widget.nasStore ?? NasArchiveStore())
            .fetchOriginalFromNas(ev);
      } else {
        final thumbFile = widget.posterStore?.resolveRelative(
          ev.posterThumbPath,
        );
        if (thumbFile != null && await thumbFile.exists()) {
          bytes = await thumbFile.readAsBytes();
        }
      }
      if (bytes == null) {
        throw StateError('未找到可用于重识的海报图片');
      }

      final knownGroups = cfg.injectLocalCatalog
          ? await widget.store.listActiveGroupNames()
          : const <String>[];
      final crosscheck = cfg.crosscheckEnabled &&
              cfg.crosscheckProfile != null &&
              cfg.crosscheckProfile!.id != chosen.id
          ? cfg.crosscheckProfile
          : null;
      final parsed = await (widget.llmClient ?? VisionLlmClient())
          .parseWithOptionalCrosscheck(
            primary: chosen,
            crosscheck: crosscheck,
            imageBytes: bytes,
            knownGroupNames: knownGroups,
          );

      final customVenueRules = await VenueLookup.loadCustomRules();
      final canonicalVenue = parsed.venue == null
          ? ev.venue
          : VenueLookup.resolve(parsed.venue, customRules: customVenueRules);
      // Preserve user's ticket / attendance / note while updating parsed timetable.
      await widget.store.saveEvent(
        LiveEventDraft(
          title: parsed.title,
          occurredOn: parsed.occurredOn ?? ev.occurredOn,
          venue: canonicalVenue,
          openTime: parsed.openTime ?? ev.openTime,
          startTime: parsed.startTime ?? ev.startTime,
          posterThumbPath: ev.posterThumbPath,
          posterOriginalPath: ev.posterOriginalPath,
          posterRemoteRef: ev.posterRemoteRef,
          posterArchivedAt: ev.posterArchivedAt,
          interested: ev.interested,
          ticketPurchased: ev.ticketPurchased,
          ticketPriceRaw: ev.ticketPriceRaw,
          attended: ev.attended,
          parseModelLabel: parsed.primaryModelLabel,
          note: ev.note,
          slots: parsed.slots,
        ),
        eventId: ev.id,
        autoCreateGroups: true,
        action: 'reparse',
      );
      if (widget.posterStore != null) {
        await CrosscheckCacheStore(widget.posterStore!).saveDiffs(
          ev.id,
          diffs: parsed.crosscheckDiffs,
          crosscheckModelLabel: parsed.crosscheckModelLabel,
        );
      }
      if (mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        setState(() => _reparsing = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '已用 ${chosen.model} 重新识别并保存（${parsed.slots.length} 个时段）',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        setState(() => _reparsing = false);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('重识失败：$e')));
      }
    } finally {
      await picker.endParseKeepAlive();
    }
  }

  Future<void> _recordTtShift(LiveEvent ev, int nowMin) async {
    final ctrl = TextEditingController(text: '+5');
    String? errorText;

    int? parseDelta(String raw) {
      final t = raw.trim().replaceAll('＋', '+').replaceAll('－', '-');
      if (t.isEmpty) return null;
      final v = int.tryParse(t);
      if (v == null || v == 0 || v.abs() > 360) return null;
      return v;
    }

    String buildPreview(int? delta) {
      if (delta == null) return '请输入非零分钟数（如 +5 或 -3）';
      final outcome = applyLiveTtShift(
        ev.slots,
        nowMin: nowMin,
        deltaMin: delta,
      );
      final sign = delta > 0 ? '+$delta' : '$delta';
      final parts = <String>[];
      if (outcome.ongoingAdjusted) {
        parts.add(delta > 0 ? '进行中团仅延后结束' : '进行中团仅提前结束');
      }
      if (outcome.shiftedGroupCount > 0) {
        parts.add('后续 ${outcome.shiftedGroupCount} 团 $sign 分钟');
      }
      if (outcome.absorbedByInterludeName != null) {
        parts.add(
          delta > 0
              ? '于「${outcome.absorbedByInterludeName}」冲抵缓冲'
              : '至「${outcome.absorbedByInterludeName}」结束时间不变',
        );
      }
      if (parts.isEmpty) return '当前时间之后无需要调整的演出时段';
      return parts.join(' · ');
    }

    final delta = await showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final currentDelta = parseDelta(ctrl.text);
          return AlertDialog(
            title: Text('记录 TT 变化（${formatExtendedMinutes(nowMin)}）'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final preset in const [-10, -5, -3, 3, 5, 10, 15])
                        ActionChip(
                          visualDensity: VisualDensity.compact,
                          label: Text(preset > 0 ? '+$preset' : '$preset'),
                          onPressed: () {
                            setLocal(() {
                              ctrl.text = preset > 0 ? '+$preset' : '$preset';
                              errorText = null;
                            });
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    key: const ValueKey('tt-shift-input'),
                    controller: ctrl,
                    keyboardType: const TextInputType.numberWithOptions(
                      signed: true,
                    ),
                    onChanged: (_) => setLocal(() => errorText = null),
                    decoration: InputDecoration(
                      labelText: 'TT 偏移（分钟）',
                      hintText: '+5 延后 / -3 提前',
                      errorText: errorText,
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: ChekiColors.background,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      buildPreview(currentDelta),
                      style: const TextStyle(
                        fontSize: 12,
                        color: ChekiColors.muted,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              FilledButton(
                key: const ValueKey('tt-shift-apply'),
                onPressed: () {
                  final parsed = parseDelta(ctrl.text);
                  if (parsed == null) {
                    setLocal(() => errorText = '请输入非零整数分钟（如 +5 或 -3）');
                    return;
                  }
                  Navigator.pop(ctx, parsed);
                },
                child: const Text('应用'),
              ),
            ],
          );
        },
      ),
    );

    WidgetsBinding.instance.addPostFrameCallback((_) => ctrl.dispose());
    if (delta == null || !mounted) return;

    final outcome = applyLiveTtShift(
      ev.slots,
      nowMin: nowMin,
      deltaMin: delta,
    );
    await widget.store.saveEvent(
      LiveEventDraft(
        title: ev.title,
        occurredOn: ev.occurredOn,
        venue: ev.venue,
        openTime: ev.openTime,
        startTime: ev.startTime,
        posterThumbPath: ev.posterThumbPath,
        posterOriginalPath: ev.posterOriginalPath,
        posterRemoteRef: ev.posterRemoteRef,
        posterArchivedAt: ev.posterArchivedAt,
        interested: ev.interested,
        ticketPurchased: ev.ticketPurchased,
        ticketPriceRaw: ev.ticketPriceRaw,
        attended: ev.attended,
        parseModelLabel: ev.parseModelLabel,
        note: ev.note,
        slots: outcome.slots,
      ),
      eventId: ev.id,
      autoCreateGroups: false,
      action: 'update',
    );
    if (mounted) {
      final sign = delta > 0 ? '+$delta' : '$delta';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已应用 TT $sign 分钟调整')),
      );
    }
  }

  Future<void> _editMeta(LiveEvent ev) async {
    await Navigator.of(context).push<LiveEvent>(
      MaterialPageRoute(
        builder: (_) => LiveEventEditPage(store: widget.store, original: ev),
      ),
    );
  }

  Future<void> _editTicketPrice(LiveEvent ev) async {
    final ctrl = TextEditingController(text: ev.ticketPriceRaw ?? '');
    final result = await showDialog<String?>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('票价'),
        content: TextField(
          key: const ValueKey('event-price-input'),
          controller: ctrl,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(prefixText: '¥ ', hintText: '留空清空'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (result == null || !mounted) return;
    try {
      if (result.isEmpty) {
        await widget.store.updateEventStatus(ev.id, clearTicketPrice: true);
      } else {
        await widget.store.updateEventStatus(
          ev.id,
          ticketPurchased: true,
          ticketPriceRaw: validateDecimalAmount(result),
        );
      }
    } on FormatException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.message)),
        );
      }
    }
  }

  Future<void> _editSlot(LiveEvent ev, {int? index}) async {
    final existing = index == null ? null : ev.slots[index];
    final diff = index == null ? null : _diffs[index];
    final nameCtrl = TextEditingController(text: existing?.rawName ?? '');
    final liveStartCtrl = TextEditingController(
      text: existing?.liveStartMin == null
          ? ''
          : formatExtendedMinutes(existing!.liveStartMin!),
    );
    final liveEndCtrl = TextEditingController(
      text: existing?.liveEndMin == null
          ? ''
          : formatExtendedMinutes(existing!.liveEndMin!),
    );
    final meetStartCtrl = TextEditingController(
      text: existing?.meetStartMin == null
          ? ''
          : formatExtendedMinutes(existing!.meetStartMin!),
    );
    final meetEndCtrl = TextEditingController(
      text: existing?.meetEndMin == null
          ? ''
          : formatExtendedMinutes(existing!.meetEndMin!),
    );
    var starred = existing?.starred ?? false;
    var isInterlude = existing?.isInterlude ?? false;
    String? errorText;

    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(existing == null ? '新增时段' : '编辑时段'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (diff != null) ...[
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: ChekiColors.warningSurface,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '复核候选${_crosscheckModelLabel != null ? '（$_crosscheckModelLabel）' : ''}：${diff.reason}',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: ChekiColors.warning,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          diff.summaryLabel,
                          style: const TextStyle(
                            fontSize: 13,
                            color: ChekiColors.ink,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            key: const ValueKey('slot-adopt-crosscheck'),
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                            onPressed: () {
                              setLocal(() {
                                nameCtrl.text = diff.crosscheckName;
                                if (diff.crosscheckLiveStartMin != null) {
                                  liveStartCtrl.text = formatExtendedMinutes(
                                    diff.crosscheckLiveStartMin!,
                                  );
                                }
                                if (diff.crosscheckLiveEndMin != null) {
                                  liveEndCtrl.text = formatExtendedMinutes(
                                    diff.crosscheckLiveEndMin!,
                                  );
                                }
                                if (diff.crosscheckMeetStartMin != null) {
                                  meetStartCtrl.text = formatExtendedMinutes(
                                    diff.crosscheckMeetStartMin!,
                                  );
                                }
                                if (diff.crosscheckMeetEndMin != null) {
                                  meetEndCtrl.text = formatExtendedMinutes(
                                    diff.crosscheckMeetEndMin!,
                                  );
                                }
                              });
                            },
                            child: const Text('一键采纳复核结果'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                TextField(
                  key: const ValueKey('slot-name-input'),
                  controller: nameCtrl,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: '团体 / 环节名称',
                    errorText: errorText,
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('slot-live-start'),
                        controller: liveStartCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Live 开始',
                          hintText: '12:00 / 25:30',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        key: const ValueKey('slot-live-end'),
                        controller: liveEndCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Live 结束',
                          hintText: '12:25 / 26:00',
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: meetStartCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Meet 开始（可选）',
                          hintText: '12:40',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: meetEndCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Meet 结束（可选）',
                          hintText: '14:10',
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        value: starred,
                        title: const Text('关注团', style: TextStyle(fontSize: 13)),
                        onChanged: (v) => setLocal(() => starred = v ?? false),
                      ),
                    ),
                    Expanded(
                      child: CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        value: isInterlude,
                        title: const Text('过场环节', style: TextStyle(fontSize: 13)),
                        onChanged: (v) =>
                            setLocal(() => isInterlude = v ?? false),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            if (existing != null)
              TextButton(
                onPressed: () => Navigator.pop(ctx, 'delete'),
                style: TextButton.styleFrom(
                  foregroundColor: ChekiColors.danger,
                ),
                child: const Text('删除'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                if (nameCtrl.text.trim().isEmpty) {
                  setLocal(() => errorText = '请输入名称');
                  return;
                }
                for (final pair in [
                  (liveStartCtrl.text, 'Live 开始'),
                  (liveEndCtrl.text, 'Live 结束'),
                  (meetStartCtrl.text, 'Meet 开始'),
                  (meetEndCtrl.text, 'Meet 结束'),
                ]) {
                  if (pair.$1.trim().isNotEmpty &&
                      parseExtendedMinutes(pair.$1) == null) {
                    setLocal(
                      () => errorText = '${pair.$2}格式须为 HH:MM（如 25:30）',
                    );
                    return;
                  }
                }
                Navigator.pop(ctx, 'save');
              },
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );

    void disposeControllers() {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        nameCtrl.dispose();
        liveStartCtrl.dispose();
        liveEndCtrl.dispose();
        meetStartCtrl.dispose();
        meetEndCtrl.dispose();
      });
    }

    if (action == null || !mounted) {
      disposeControllers();
      return;
    }

    final drafts = [
      for (final s in ev.slots)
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
    ];

    if (action == 'delete' && index != null) {
      drafts.removeAt(index);
    } else if (action == 'save') {
      final updated = LiveEventSlotDraft(
        id: existing?.id,
        rawName: nameCtrl.text.trim(),
        kind: isInterlude
            ? LiveEventSlotKind.interlude
            : LiveEventSlotKind.group,
        groupId: isInterlude ? null : existing?.groupId,
        liveStartMin: parseExtendedMinutes(liveStartCtrl.text),
        liveEndMin: parseExtendedMinutes(liveEndCtrl.text),
        meetStartMin: parseExtendedMinutes(meetStartCtrl.text),
        meetEndMin: parseExtendedMinutes(meetEndCtrl.text),
        starred: starred,
      );
      if (index == null) {
        drafts.add(updated);
      } else {
        drafts[index] = updated;
      }
    }

    if (index != null && widget.posterStore != null && _diffs.containsKey(index)) {
      await CrosscheckCacheStore(widget.posterStore!).clearDiff(ev.id, index);
    }

    await widget.store.saveEvent(
      LiveEventDraft(
        title: ev.title,
        occurredOn: ev.occurredOn,
        venue: ev.venue,
        openTime: ev.openTime,
        startTime: ev.startTime,
        posterThumbPath: ev.posterThumbPath,
        posterOriginalPath: ev.posterOriginalPath,
        posterRemoteRef: ev.posterRemoteRef,
        posterArchivedAt: ev.posterArchivedAt,
        interested: ev.interested,
        ticketPurchased: ev.ticketPurchased,
        ticketPriceRaw: ev.ticketPriceRaw,
        attended: ev.attended,
        parseModelLabel: ev.parseModelLabel,
        note: ev.note,
        slots: drafts,
      ),
      eventId: ev.id,
      autoCreateGroups: true,
      action: 'update',
    );
    disposeControllers();
  }

  Future<void> _deleteEvent(LiveEvent ev) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除这场偶活？'),
        content: Text('将删除「${ev.title}」及其时段，未被引用的自动建团会一并停用清理。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('保留'),
          ),
          TextButton(
            key: const ValueKey('confirm-delete-event'),
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: ChekiColors.danger),
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await widget.posterStore?.deleteEventPosters(
      ev.posterThumbPath,
      ev.posterOriginalPath,
    );
    if (widget.posterStore != null) {
      await CrosscheckCacheStore(widget.posterStore!).deleteForEvent(ev.id);
    }
    await widget.store.deleteEvent(ev.id);
    if (mounted) Navigator.pop(context);
  }

  void _openPosterViewer(LiveEvent ev) {
    final orig = widget.posterStore?.resolveRelative(ev.posterOriginalPath);
    final thumb = widget.posterStore?.resolveRelative(ev.posterThumbPath);
    if ((orig == null || !orig.existsSync()) &&
        (thumb == null || !thumb.existsSync()) &&
        ev.posterRemoteRef == null) {
      return;
    }
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => _PosterViewerPage(
          event: ev,
          localOriginal: orig != null && orig.existsSync() ? orig : null,
          localThumb: thumb != null && thumb.existsSync() ? thumb : null,
          nasStore: widget.nasStore ?? NasArchiveStore(),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<LiveEvent?>(
      future: _future,
      builder: (context, snap) {
        if (!snap.hasData) {
          return Scaffold(
            appBar: AppBar(title: const Text('偶活详情')),
            body: snap.hasError
                ? Center(
                    child: TextButton(
                      onPressed: _reload,
                      child: const Text('读取失败，重试'),
                    ),
                  )
                : const Center(child: CircularProgressIndicator()),
          );
        }
        final ev = snap.data;
        if (ev == null) {
          return Scaffold(
            appBar: AppBar(title: const Text('偶活详情')),
            body: const Center(child: Text('偶活不存在或已删除')),
          );
        }

        final visibleSlots = [
          for (var i = 0; i < ev.slots.length; i++)
            if (!_starredOnly || ev.slots[i].starred) (i, ev.slots[i]),
        ];
        final thumbFile = widget.posterStore?.resolveRelative(
          ev.posterThumbPath ?? ev.posterOriginalPath,
        );
        final hasPoster = thumbFile != null && thumbFile.existsSync();

        final hasAnyPoster =
            hasPoster || (ev.posterRemoteRef != null && ev.posterRemoteRef!.isNotEmpty);

        final now = widget.store.clock();
        final isLiveActive = ev.isLiveActiveAt(now);
        final nowMin = isLiveActive ? ev.elapsedMinutesAt(now) : null;
        _syncClockTimer(isLiveActive);

        // Compute Google Calendar-style horizontal time pointer placement.
        int? activeSlotVisibleIdx;
        double activeSlotFraction = 0.5;
        int? betweenVisibleIdx;
        String? pointerNote;
        if (nowMin != null && visibleSlots.isNotEmpty) {
          for (var k = 0; k < visibleSlots.length; k++) {
            final s = visibleSlots[k].$2;
            final ls = s.liveStartMin;
            final le = s.liveEndMin;
            if (ls != null && le != null && le > ls && nowMin >= ls && nowMin < le) {
              activeSlotVisibleIdx = k;
              activeSlotFraction = ((nowMin - ls) / (le - ls)).clamp(0.12, 0.88);
              break;
            }
          }
          if (activeSlotVisibleIdx == null) {
            var insertAt = visibleSlots.length;
            for (var k = 0; k < visibleSlots.length; k++) {
              final s = visibleSlots[k].$2;
              final refMin = s.liveStartMin ?? s.liveEndMin;
              if (refMin != null && nowMin < refMin) {
                insertAt = k;
                break;
              }
            }
            betweenVisibleIdx = insertAt;
            final latestLive = ev.latestLiveMinute;
            if (latestLive != null && nowMin >= latestLive) {
              pointerNote = '特典会进行中';
            }
          }
        }

        return Scaffold(
          appBar: AppBar(
            title: Text(ev.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            actions: [
              if (hasAnyPoster)
                IconButton(
                  key: const ValueKey('event-reparse-button'),
                  tooltip: '换模型重识',
                  onPressed: _reparsing ? null : () => _reparseWithModel(ev),
                  icon: const Icon(Icons.auto_awesome_outlined),
                ),
              IconButton(
                tooltip: '编辑偶活',
                onPressed: () => _editMeta(ev),
                icon: const Icon(Icons.edit_outlined),
              ),
              IconButton(
                tooltip: '删除偶活',
                onPressed: () => _deleteEvent(ev),
                icon: const Icon(Icons.delete_outline),
              ),
            ],
          ),
          body: SafeArea(
            top: false,
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                ChekiCard(
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (hasPoster) ...[
                        GestureDetector(
                          onTap: () => _openPosterViewer(ev),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: Image.file(
                              thumbFile,
                              width: 70,
                              height: 96,
                              fit: BoxFit.cover,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                      ],
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              ev.title,
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                                color: ChekiColors.ink,
                              ),
                            ),
                            if (ev.occurredOn != null) ...[
                              const SizedBox(height: 4),
                              Text(
                                ev.occurredOn!,
                                style: const TextStyle(
                                  fontSize: 13,
                                  color: ChekiColors.muted,
                                ),
                              ),
                            ],
                            if (ev.openTime != null || ev.startTime != null) ...[
                              const SizedBox(height: 2),
                              Text(
                                [
                                  if (ev.openTime != null)
                                    'OPEN ${ev.openTime}',
                                  if (ev.startTime != null)
                                    'START ${ev.startTime}',
                                ].join(' · '),
                                style: const TextStyle(
                                  fontSize: 13,
                                  color: ChekiColors.muted,
                                ),
                              ),
                            ],
                            if (ev.venue != null && ev.venue!.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                ev.venue!,
                                style: const TextStyle(
                                  fontSize: 13,
                                  color: ChekiColors.muted,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                ChekiCard(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '参活与购票状态',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: ChekiColors.ink,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilterChip(
                            key: const ValueKey('event-toggle-bought'),
                            label: const Text('已买票'),
                            selected: ev.ticketPurchased,
                            onSelected: (v) => widget.store.updateEventStatus(
                              ev.id,
                              ticketPurchased: v,
                            ),
                          ),
                          FilterChip(
                            key: const ValueKey('event-toggle-attended'),
                            label: const Text('已入场'),
                            selected: ev.attended,
                            onSelected: (v) => widget.store.updateEventStatus(
                              ev.id,
                              attended: v,
                              ticketPurchased: v ? true : ev.ticketPurchased,
                            ),
                          ),
                          ActionChip(
                            key: const ValueKey('event-ticket-price'),
                            backgroundColor: ChekiColors.pink,
                            label: Text(
                              ev.ticketPriceRaw != null
                                  ? '票价 ¥${ev.ticketPriceRaw}'
                                  : '票价',
                              style: const TextStyle(
                                color: ChekiColors.pinkInk,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            onPressed: () => _editTicketPrice(ev),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    ChoiceChip(
                      label: Text('全部 (${ev.slots.length})'),
                      selected: !_starredOnly,
                      onSelected: (_) => setState(() => _starredOnly = false),
                    ),
                    const SizedBox(width: 8),
                    ChoiceChip(
                      key: const ValueKey('event-starred-filter'),
                      label: Text('关注团 (${ev.starredCount})'),
                      selected: _starredOnly,
                      onSelected: (_) => setState(() => _starredOnly = true),
                    ),
                    const Spacer(),
                    TextButton.icon(
                      key: const ValueKey('event-add-slot'),
                      onPressed: () => _editSlot(ev),
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('时段'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                ChekiCard(
                  padding: EdgeInsets.zero,
                  child: visibleSlots.isEmpty
                      ? const Padding(
                          padding: EdgeInsets.all(20),
                          child: Center(
                            child: Text(
                              '暂无时段',
                              style: TextStyle(color: ChekiColors.muted),
                            ),
                          ),
                        )
                      : Column(
                          children: [
                            for (var k = 0; k < visibleSlots.length; k++) ...[
                              if (betweenVisibleIdx == k && nowMin != null)
                                _LiveTimePointerLine(
                                  key: const ValueKey('event-live-time-pointer'),
                                  timeLabel: formatExtendedMinutes(nowMin),
                                  note: pointerNote,
                                  onTapAdjust: () => _recordTtShift(ev, nowMin),
                                )
                              else if (k > 0)
                                const Divider(
                                  height: 1,
                                  color: ChekiColors.line,
                                ),
                              if (activeSlotVisibleIdx == k && nowMin != null)
                                Stack(
                                  clipBehavior: Clip.none,
                                  children: [
                                    _SlotRow(
                                      slot: visibleSlots[k].$2,
                                      showMeetLayout: ev.hasMeetSlots,
                                      isLiveNow: true,
                                      hasCrosscheckDiff: _diffs.containsKey(
                                        visibleSlots[k].$1,
                                      ),
                                      onTap: () => _editSlot(
                                        ev,
                                        index: visibleSlots[k].$1,
                                      ),
                                      onToggleStar: visibleSlots[k].$2.isInterlude
                                          ? null
                                          : () => widget.store.toggleSlotStar(
                                              ev.id,
                                              visibleSlots[k].$2.id,
                                              !visibleSlots[k].$2.starred,
                                            ),
                                    ),
                                    Positioned.fill(
                                      child: Align(
                                        alignment: Alignment(
                                          0,
                                          -1.0 + 2.0 * activeSlotFraction,
                                        ),
                                        child: _LiveTimePointerLine(
                                          key: const ValueKey(
                                            'event-live-time-pointer',
                                          ),
                                          timeLabel: formatExtendedMinutes(
                                            nowMin,
                                          ),
                                          onTapAdjust: () =>
                                              _recordTtShift(ev, nowMin),
                                        ),
                                      ),
                                    ),
                                  ],
                                )
                              else
                                _SlotRow(
                                  slot: visibleSlots[k].$2,
                                  showMeetLayout: ev.hasMeetSlots,
                                  hasCrosscheckDiff: _diffs.containsKey(
                                    visibleSlots[k].$1,
                                  ),
                                  onTap: () => _editSlot(
                                    ev,
                                    index: visibleSlots[k].$1,
                                  ),
                                  onToggleStar: visibleSlots[k].$2.isInterlude
                                      ? null
                                      : () => widget.store.toggleSlotStar(
                                          ev.id,
                                          visibleSlots[k].$2.id,
                                          !visibleSlots[k].$2.starred,
                                        ),
                                ),
                            ],
                            if (betweenVisibleIdx == visibleSlots.length &&
                                nowMin != null)
                              _LiveTimePointerLine(
                                key: const ValueKey('event-live-time-pointer'),
                                timeLabel: formatExtendedMinutes(nowMin),
                                note: pointerNote,
                                onTapAdjust: () => _recordTtShift(ev, nowMin),
                              ),
                          ],
                        ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _PosterViewerPage extends StatefulWidget {
  const _PosterViewerPage({
    required this.event,
    required this.nasStore,
    this.localOriginal,
    this.localThumb,
  });

  final LiveEvent event;
  final File? localOriginal;
  final File? localThumb;
  final NasArchiveStore nasStore;

  @override
  State<_PosterViewerPage> createState() => _PosterViewerPageState();
}

class _PosterViewerPageState extends State<_PosterViewerPage> {
  Uint8List? _nasBytes;
  bool _loadingNas = false;
  String? _nasHint;

  @override
  void initState() {
    super.initState();
    if (widget.localOriginal == null && widget.event.posterRemoteRef != null) {
      _loadFromNas();
    }
  }

  Future<void> _loadFromNas() async {
    setState(() {
      _loadingNas = true;
      _nasHint = null;
    });
    try {
      final bytes = await widget.nasStore.fetchOriginalFromNas(widget.event);
      if (mounted) {
        setState(() {
          _nasBytes = bytes;
          _loadingNas = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _loadingNas = false;
          _nasHint = e is NasNotOnLanException
              ? e.message
              : '原图已归档至家庭局域网 NAS，回家连 Wi-Fi 可看高清原图';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget content;
    if (widget.localOriginal != null) {
      content = Image.file(widget.localOriginal!);
    } else if (_nasBytes != null) {
      content = Image.memory(_nasBytes!);
    } else if (widget.localThumb != null) {
      content = Image.file(widget.localThumb!);
    } else {
      content = const Text(
        '暂无可预览的图片',
        style: TextStyle(color: Colors.white70),
      );
    }

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(
          widget.event.title,
          style: const TextStyle(color: Colors.white),
        ),
        actions: [
          if (_loadingNas)
            const Padding(
              padding: EdgeInsets.all(16),
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              ),
            )
          else if (widget.localOriginal == null &&
              _nasBytes == null &&
              widget.event.posterRemoteRef != null)
            IconButton(
              tooltip: '重新从局域网 NAS 拉取原图',
              onPressed: _loadFromNas,
              icon: const Icon(Icons.refresh, color: Colors.white),
            ),
        ],
      ),
      body: Column(
        children: [
          if (_nasHint != null)
            Container(
              width: double.infinity,
              color: Colors.white12,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Text(
                _nasHint!,
                style: const TextStyle(color: Colors.white70, fontSize: 12),
                textAlign: TextAlign.center,
              ),
            ),
          Expanded(
            child: Center(
              child: InteractiveViewer(
                minScale: 0.5,
                maxScale: 5,
                child: content,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LiveTimePointerLine extends StatelessWidget {
  const _LiveTimePointerLine({
    required this.timeLabel,
    required this.onTapAdjust,
    this.note,
    super.key,
  });

  final String timeLabel;
  final VoidCallback onTapAdjust;
  final String? note;

  static const _red = Color(0xFFD93025);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: Row(
        children: [
          IgnorePointer(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: _red,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                timeLabel,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  height: 1.2,
                ),
              ),
            ),
          ),
          IgnorePointer(
            child: Container(
              width: 6,
              height: 6,
              margin: const EdgeInsets.only(left: 2),
              decoration: const BoxDecoration(
                color: _red,
                shape: BoxShape.circle,
              ),
            ),
          ),
          const Expanded(
            child: IgnorePointer(
              child: SizedBox(
                height: 1.8,
                child: ColoredBox(color: _red),
              ),
            ),
          ),
          if (note != null)
            IgnorePointer(
              child: Container(
                margin: const EdgeInsets.only(left: 4),
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: const Color(0xFFFDE8E8),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  note!,
                  style: const TextStyle(
                    color: _red,
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          GestureDetector(
            key: const ValueKey('event-tt-adjust-trigger'),
            behavior: HitTestBehavior.opaque,
            onTap: onTapAdjust,
            child: Tooltip(
              message: '记录 TT 变化',
              child: SizedBox(
                width: 30,
                height: 24,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: CustomPaint(
                    size: const Size(12, 14),
                    painter: _LeftTrianglePainter(_red),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LeftTrianglePainter extends CustomPainter {
  const _LeftTrianglePainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    final path = Path()
      ..moveTo(0, size.height / 2)
      ..lineTo(size.width, 0)
      ..lineTo(size.width, size.height)
      ..close();
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_LeftTrianglePainter oldDelegate) =>
      oldDelegate.color != color;
}

class _SlotRow extends StatelessWidget {
  const _SlotRow({
    required this.slot,
    required this.showMeetLayout,
    required this.onTap,
    this.isLiveNow = false,
    this.hasCrosscheckDiff = false,
    this.onToggleStar,
  });

  final LiveEventSlot slot;
  final bool showMeetLayout;
  final VoidCallback onTap;
  final bool isLiveNow;
  final bool hasCrosscheckDiff;
  final VoidCallback? onToggleStar;

  @override
  Widget build(BuildContext context) {
    final liveRange = formatExtendedRange(slot.liveStartMin, slot.liveEndMin);
    final meetRange = formatExtendedRange(slot.meetStartMin, slot.meetEndMin);
    final liveColor = slot.isOver24h
        ? ChekiColors.pinkInk
        : ChekiColors.blueInk;
    final hasMeet = meetRange.isNotEmpty;

    return InkWell(
      onTap: onTap,
      child: Container(
        color: isLiveNow
            ? const Color(0x0DD93025)
            : (slot.isInterlude ? ChekiColors.background : Colors.transparent),
        padding: EdgeInsets.symmetric(
          horizontal: 12,
          vertical: hasMeet ? 7 : 10,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            SizedBox(
              width: 96,
              child: hasMeet
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (liveRange.isNotEmpty)
                          _compactTimePill(
                            liveRange,
                            ChekiColors.blue,
                            liveColor,
                          ),
                        if (liveRange.isNotEmpty) const SizedBox(height: 3),
                        _compactTimePill(
                          meetRange,
                          ChekiColors.pink,
                          ChekiColors.pinkInk,
                        ),
                      ],
                    )
                  : Text(
                      liveRange,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: liveColor,
                      ),
                    ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      slot.rawName,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: slot.isInterlude
                            ? FontWeight.w400
                            : FontWeight.w600,
                        color: slot.isInterlude
                            ? ChekiColors.muted
                            : ChekiColors.ink,
                      ),
                    ),
                  ),
                  if (hasCrosscheckDiff) ...[
                    const SizedBox(width: 6),
                    _slotChip(
                      '复核有异',
                      ChekiColors.warningSurface,
                      ChekiColors.warning,
                    ),
                  ],
                ],
              ),
            ),
            if (onToggleStar != null)
              IconButton(
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(
                  minWidth: 32,
                  minHeight: 32,
                ),
                onPressed: onToggleStar,
                icon: Icon(
                  slot.starred ? Icons.star : Icons.star_border,
                  size: 20,
                  color: slot.starred
                      ? Colors.amber.shade600
                      : ChekiColors.inputBorder,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _compactTimePill(String text, Color bg, Color fg) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
    decoration: BoxDecoration(
      color: bg,
      borderRadius: BorderRadius.circular(5),
    ),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 11.5,
        height: 1.2,
        fontWeight: FontWeight.w500,
        color: fg,
      ),
    ),
  );

  Widget _slotChip(String text, Color bg, Color fg) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
    decoration: BoxDecoration(
      color: bg,
      borderRadius: BorderRadius.circular(6),
    ),
    child: Text(
      text,
      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: fg),
    ),
  );
}

class LiveEventEditPage extends StatefulWidget {
  const LiveEventEditPage({required this.store, this.original, super.key});

  final LiveEventStore store;
  final LiveEvent? original;

  @override
  State<LiveEventEditPage> createState() => _LiveEventEditPageState();
}

class _LiveEventEditPageState extends State<LiveEventEditPage> {
  late final _title = TextEditingController(text: widget.original?.title ?? '');
  late final _date = TextEditingController(
    text:
        widget.original?.occurredOn ??
        OccurredOn.shanghaiDay(widget.store.clock()).value,
  );
  late final _venue = TextEditingController(text: widget.original?.venue ?? '');
  late final _open = TextEditingController(
    text: widget.original?.openTime ?? '',
  );
  late final _start = TextEditingController(
    text: widget.original?.startTime ?? '',
  );
  late final _price = TextEditingController(
    text: widget.original?.ticketPriceRaw ?? '',
  );
  late final _note = TextEditingController(text: widget.original?.note ?? '');
  late bool _bought = widget.original?.ticketPurchased ?? false;
  late bool _attended = widget.original?.attended ?? false;
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    for (final c in [_title, _date, _venue, _open, _start, _price, _note]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final title = _title.text.trim();
    if (title.isEmpty) {
      setState(() => _error = '请输入活动名称');
      return;
    }
    final date = _date.text.trim();
    if (date.isNotEmpty) {
      try {
        OccurredOn.parse(date);
      } catch (_) {
        setState(() => _error = '日期格式须为 YYYY-MM-DD');
        return;
      }
    }
    final price = _price.text.trim();
    if (price.isNotEmpty) {
      try {
        validateDecimalAmount(price);
      } on FormatException catch (e) {
        setState(() => _error = e.message);
        return;
      }
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final ev = widget.original;
      final saved = await widget.store.saveEvent(
        LiveEventDraft(
          title: title,
          occurredOn: date.isEmpty ? null : date,
          venue: _venue.text,
          openTime: _open.text,
          startTime: _start.text,
          ticketPurchased: _bought || price.isNotEmpty,
          ticketPriceRaw: price.isEmpty ? null : price,
          attended: _attended,
          note: _note.text,
          slots: [
            for (final s in ev?.slots ?? const <LiveEventSlot>[])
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
        eventId: ev?.id,
        autoCreateGroups: false,
        action: ev == null ? 'create' : 'update',
      );
      if (mounted) Navigator.pop(context, saved);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '保存失败，请重试';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.original == null ? '新建偶活' : '编辑偶活')),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextField(
              key: const ValueKey('event-title-input'),
              controller: _title,
              decoration: InputDecoration(
                labelText: '活动名称',
                errorText: _error,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('event-date-input'),
              controller: _date,
              decoration: const InputDecoration(
                labelText: '起始日期',
                hintText: 'YYYY-MM-DD',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('event-venue-input'),
              controller: _venue,
              decoration: const InputDecoration(labelText: '场地'),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _open,
                    decoration: const InputDecoration(
                      labelText: 'OPEN',
                      hintText: '11:45',
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _start,
                    decoration: const InputDecoration(
                      labelText: 'START',
                      hintText: '12:00',
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('event-edit-price'),
              controller: _price,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(
                labelText: '票价（元）',
                prefixText: '¥ ',
              ),
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _bought,
              title: const Text('已买票'),
              onChanged: (v) => setState(() => _bought = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _attended,
              title: const Text('已入场'),
              onChanged: (v) => setState(() {
                _attended = v;
                if (v) _bought = true;
              }),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _note,
              minLines: 1,
              maxLines: 3,
              decoration: const InputDecoration(labelText: '备注'),
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                key: const ValueKey('event-save-button'),
                onPressed: _saving ? null : _save,
                child: Text(_saving ? '正在保存…' : '保存'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Settings card for local poster retention & manual original-image cleanup.
class PosterStorageCard extends StatefulWidget {
  const PosterStorageCard({
    required this.eventStore,
    this.posterStoreLoader,
    super.key,
  });

  final LiveEventStore eventStore;
  final Future<PosterStore> Function()? posterStoreLoader;

  @override
  State<PosterStorageCard> createState() => _PosterStorageCardState();
}

class _PosterStorageCardState extends State<PosterStorageCard> {
  PosterRetentionPolicy _policy = PosterRetentionPolicy.days90;
  PosterStorageSummary? _summary;
  PosterStore? _posters;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final ps = await (widget.posterStoreLoader ?? PosterStore.app)();
      final policy = await ps.readRetentionPolicy();
      final sum = await ps.summary();
      if (!mounted) return;
      setState(() {
        _posters = ps;
        _policy = policy;
        _summary = sum;
      });
    } catch (_) {
      // Graceful fallback when path_provider is unavailable in unit tests.
    }
  }

  Future<void> _setPolicy(PosterRetentionPolicy next) async {
    final ps = _posters;
    if (ps == null) return;
    await ps.writeRetentionPolicy(next);
    if (!mounted) return;
    setState(() => _policy = next);
  }

  Future<void> _purgeNow() async {
    final ps = _posters;
    if (ps == null || _busy) return;
    setState(() => _busy = true);
    try {
      final removed = await ps.purgeAllOriginals(widget.eventStore);
      final sum = await ps.summary();
      if (!mounted) return;
      setState(() {
        _summary = sum;
        _busy = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            removed == 0 ? '当前没有可清理的本地原图' : '已清理 $removed 张本地原图（缩略图与时间表已保留）',
          ),
        ),
      );
    } catch (_) {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _summary;
    return ChekiCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '偶活海报存储与清理',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: ChekiColors.ink,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            s == null
                ? '读取存储占用中…'
                : '缩略图 ${s.thumbCount} 张 (${s.thumbSizeLabel}) · 原图 ${s.originalCount} 张 (${s.originalSizeLabel})',
            style: const TextStyle(fontSize: 13, color: ChekiColors.muted),
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<PosterRetentionPolicy>(
            key: const ValueKey('poster-retention-dropdown'),
            initialValue: _policy,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: '自动清理原图周期',
              isDense: true,
            ),
            items: [
              for (final p in PosterRetentionPolicy.values)
                DropdownMenuItem(value: p, child: Text(p.label)),
            ],
            onChanged: (v) {
              if (v != null) _setPolicy(v);
            },
          ),
          const SizedBox(height: 10),
          OutlinedButton(
            key: const ValueKey('poster-purge-now'),
            onPressed: _busy ? null : _purgeNow,
            child: Text(_busy ? '正在清理…' : '立即清理本地原图缓存'),
          ),
        ],
      ),
    );
  }
}
