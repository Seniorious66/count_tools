import 'package:flutter/material.dart';
import '../data/event_store.dart';
import '../data/nas_archive_store.dart';
import '../data/poster_store.dart';
import '../data/vision_llm_settings.dart';
import 'components.dart';
import 'theme.dart';

/// Settings card summarizing Vision LLM & Crosscheck setup with entry to full editor.
class VisionLlmSettingsCard extends StatefulWidget {
  const VisionLlmSettingsCard({this.settingsStore, super.key});

  final VisionLlmSettingsStore? settingsStore;

  @override
  State<VisionLlmSettingsCard> createState() => _VisionLlmSettingsCardState();
}

class _VisionLlmSettingsCardState extends State<VisionLlmSettingsCard> {
  late final _store = widget.settingsStore ?? VisionLlmSettingsStore();
  VisionLlmConfig? _config;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final cfg = await _store.load();
    if (mounted) setState(() => _config = cfg);
  }

  Future<void> _openEditor() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => VisionLlmSettingsPage(settingsStore: _store),
      ),
    );
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final cfg = _config;
    final primary = cfg?.primaryProfile;
    final check = cfg?.crosscheckProfile;
    final subtitle = cfg == null
        ? '读取配置中…'
        : primary == null || !primary.isConfigured
        ? '尚未填入 API Key · 点击配置（推荐 Qwen qwen4-max + Alaya 复核）'
        : '主力：${primary.model}${primary.enableThinking ? '（思考）' : ''}'
              '${check != null && check.isConfigured ? ' · 复核：${check.model}' : ''}';

    return ChekiCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      child: ListTile(
        key: const ValueKey('settings-open-llm'),
        dense: true,
        visualDensity: VisualDensity.compact,
        contentPadding: EdgeInsets.zero,
        title: const Text(
          'AI 识图模型设置',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: ChekiColors.ink,
          ),
        ),
        subtitle: Text(
          subtitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12, color: ChekiColors.muted),
        ),
        trailing: const Icon(Icons.chevron_right, size: 20),
        onTap: _openEditor,
      ),
    );
  }
}

/// Full configuration page for multi-model Vision LLM + optional parallel no-think crosscheck.
class VisionLlmSettingsPage extends StatefulWidget {
  const VisionLlmSettingsPage({this.settingsStore, super.key});

  final VisionLlmSettingsStore? settingsStore;

  @override
  State<VisionLlmSettingsPage> createState() => _VisionLlmSettingsPageState();
}

class _VisionLlmSettingsPageState extends State<VisionLlmSettingsPage> {
  late final _store = widget.settingsStore ?? VisionLlmSettingsStore();
  VisionLlmConfig? _config;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final cfg = await _store.load();
    if (mounted) setState(() => _config = cfg);
  }

  Future<void> _update(VisionLlmConfig next) async {
    await _store.save(next);
    if (mounted) setState(() => _config = next);
  }

  Future<void> _editProfile({LlmModelProfile? existing}) async {
    final cfg = _config;
    if (cfg == null) return;
    final isNew = existing == null;
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final urlCtrl = TextEditingController(
      text: existing?.baseUrl ?? 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    );
    final keyCtrl = TextEditingController(text: existing?.apiKey ?? '');
    final modelCtrl = TextEditingController(text: existing?.model ?? 'qwen4-max');
    final tokensCtrl = TextEditingController(
      text: (existing?.maxTokens ?? 16384).toString(),
    );
    var thinking = existing?.enableThinking ?? false;
    var obscureKey = true;

    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(isNew ? '新增模型端点' : '编辑模型端点'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: '显示名称'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: urlCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Base URL (OpenAI 兼容)',
                    hintText: 'https://.../v1',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: keyCtrl,
                  obscureText: obscureKey,
                  decoration: InputDecoration(
                    labelText: 'API Key',
                    suffixIcon: IconButton(
                      onPressed: () =>
                          setLocal(() => obscureKey = !obscureKey),
                      icon: Icon(
                        obscureKey ? Icons.visibility : Icons.visibility_off,
                        size: 18,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: modelCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Model ID',
                    hintText: 'qwen4-max / deepseek-v4.1-flash',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: tokensCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Max Tokens'),
                ),
                const SizedBox(height: 6),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: thinking,
                  title: const Text('开启思考模式（Qwen 生效）'),
                  subtitle: const Text(
                    '主力推荐开启；Crosscheck 副模型会自动无思考执行',
                    style: TextStyle(fontSize: 12),
                  ),
                  onChanged: (v) => setLocal(() => thinking = v),
                ),
              ],
            ),
          ),
          actions: [
            if (!isNew && cfg.profiles.length > 1)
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
              onPressed: () => Navigator.pop(ctx, 'save'),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );

    if (result == 'delete' && existing != null) {
      final remaining = cfg.profiles.where((p) => p.id != existing.id).toList();
      final nextPrimary = cfg.primaryProfileId == existing.id
          ? (remaining.isEmpty ? null : remaining.first.id)
          : cfg.primaryProfileId;
      final nextCheck = cfg.crosscheckProfileId == existing.id
          ? null
          : cfg.crosscheckProfileId;
      await _update(
        cfg.copyWith(
          profiles: remaining,
          primaryProfileId: nextPrimary,
          crosscheckProfileId: nextCheck,
        ),
      );
    } else if (result == 'save') {
      final id =
          existing?.id ?? 'llm_${DateTime.now().millisecondsSinceEpoch}';
      final parsedTokens =
          (int.tryParse(tokensCtrl.text.trim()) ?? 16384).clamp(1024, 65536);
      final updated = LlmModelProfile(
        id: id,
        name: nameCtrl.text.trim().isEmpty
            ? modelCtrl.text.trim()
            : nameCtrl.text.trim(),
        baseUrl: urlCtrl.text.trim(),
        apiKey: keyCtrl.text.trim(),
        model: modelCtrl.text.trim(),
        enableThinking: thinking,
        maxTokens: parsedTokens,
      );
      final list = List<LlmModelProfile>.from(cfg.profiles);
      final idx = list.indexWhere((p) => p.id == id);
      if (idx >= 0) {
        list[idx] = updated;
      } else {
        list.add(updated);
      }
      await _update(cfg.copyWith(profiles: list));
    }

    for (final c in [nameCtrl, urlCtrl, keyCtrl, modelCtrl, tokensCtrl]) {
      c.dispose();
    }
  }

  Future<void> _addPreset(LlmModelProfile preset) async {
    final cfg = _config;
    if (cfg == null) return;
    final exists = cfg.profiles.any((p) => p.id == preset.id);
    final toEdit = exists
        ? preset.copyWith(id: '${preset.id}_${DateTime.now().millisecondsSinceEpoch}')
        : preset;
    final nextList = [...cfg.profiles, toEdit];
    await _update(cfg.copyWith(profiles: nextList));
    await _editProfile(existing: toEdit);
  }

  @override
  Widget build(BuildContext context) {
    final cfg = _config;
    return Scaffold(
      appBar: AppBar(title: const Text('AI 识图模型设置')),
      body: cfg == null
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              top: false,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  ChekiCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '识图策略',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: ChekiColors.ink,
                          ),
                        ),
                        const SizedBox(height: 10),
                        DropdownButtonFormField<String>(
                          key: const ValueKey('llm-primary-dropdown'),
                          initialValue: cfg.primaryProfile?.id,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: '默认主力模型',
                            isDense: true,
                          ),
                          items: [
                            for (final p in cfg.profiles)
                              DropdownMenuItem(
                                value: p.id,
                                child: Text(
                                  '${p.name}${p.isConfigured ? '' : '（待填 Key）'}',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: (v) {
                            if (v != null) {
                              _update(cfg.copyWith(primaryProfileId: v));
                            }
                          },
                        ),
                        const SizedBox(height: 8),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          value: cfg.crosscheckEnabled,
                          title: const Text('启用并行无思考 Crosscheck'),
                          subtitle: const Text(
                            '与主模型并发跑，仅在两模型有分歧的行标轻提示，不增加等待时间',
                            style: TextStyle(fontSize: 12),
                          ),
                          onChanged: (v) =>
                              _update(cfg.copyWith(crosscheckEnabled: v)),
                        ),
                        if (cfg.crosscheckEnabled) ...[
                          const SizedBox(height: 6),
                          DropdownButtonFormField<String>(
                            key: const ValueKey('llm-crosscheck-dropdown'),
                            initialValue: cfg.profiles.any(
                              (p) => p.id == cfg.crosscheckProfileId,
                            )
                                ? cfg.crosscheckProfileId
                                : null,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Crosscheck 复核模型（自动无思考）',
                              isDense: true,
                            ),
                            items: [
                              for (final p in cfg.profiles)
                                if (p.id != cfg.primaryProfile?.id)
                                  DropdownMenuItem(
                                    value: p.id,
                                    child: Text(
                                      '${p.name}${p.isConfigured ? '' : '（待填 Key）'}',
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                            ],
                            onChanged: (v) =>
                                _update(cfg.copyWith(crosscheckProfileId: v)),
                          ),
                        ],
                        const SizedBox(height: 6),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          value: cfg.injectLocalCatalog,
                          title: const Text('注入本地团体库作为参考资料'),
                          subtitle: const Text(
                            '小字/艺术字自动对照账本已有团名校准拼写（强烈推荐开启）',
                            style: TextStyle(fontSize: 12),
                          ),
                          onChanged: (v) =>
                              _update(cfg.copyWith(injectLocalCatalog: v)),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  ChekiCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Text(
                              '已配置的模型端点',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: ChekiColors.ink,
                              ),
                            ),
                            const Spacer(),
                            TextButton.icon(
                              onPressed: () => _editProfile(),
                              icon: const Icon(Icons.add, size: 18),
                              label: const Text('自定义'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        for (var i = 0; i < cfg.profiles.length; i++) ...[
                          if (i > 0)
                            const Divider(height: 1, color: ChekiColors.line),
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              cfg.profiles[i].name,
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              '${cfg.profiles[i].model} · '
                              '${cfg.profiles[i].isConfigured ? '已填 Key' : '未填 Key'}',
                              style: TextStyle(
                                fontSize: 12,
                                color: cfg.profiles[i].isConfigured
                                    ? ChekiColors.blueInk
                                    : ChekiColors.danger,
                              ),
                            ),
                            trailing: const Icon(Icons.edit_outlined, size: 18),
                            onTap: () =>
                                _editProfile(existing: cfg.profiles[i]),
                          ),
                        ],
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            ActionChip(
                              label: const Text('+ Qwen qwen4-max'),
                              onPressed: () =>
                                  _addPreset(LlmModelProfile.qwen4MaxPreset()),
                            ),
                            ActionChip(
                              label: const Text('+ Alaya deepseek-v4.1-flash'),
                              onPressed: () => _addPreset(
                                LlmModelProfile.alayaDeepSeekPreset(),
                              ),
                            ),
                            ActionChip(
                              label: const Text('+ DeepSeek deepseek-flash'),
                              onPressed: () => _addPreset(
                                LlmModelProfile.deepSeekFlashPreset(),
                              ),
                            ),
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
}

/// Compact Settings card summarizing LAN-only Tuesday NAS WebDAV archiving;
/// taps open [NasArchiveSettingsPage] for full configuration and manual runs.
class NasArchiveSettingsCard extends StatefulWidget {
  const NasArchiveSettingsCard({
    required this.eventStore,
    this.nasStore,
    this.posterStoreLoader,
    super.key,
  });

  final LiveEventStore eventStore;
  final NasArchiveStore? nasStore;
  final Future<PosterStore> Function()? posterStoreLoader;

  @override
  State<NasArchiveSettingsCard> createState() => _NasArchiveSettingsCardState();
}

class _NasArchiveSettingsCardState extends State<NasArchiveSettingsCard> {
  late final _nas = widget.nasStore ?? NasArchiveStore();
  NasArchiveConfig? _cfg;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final cfg = await _nas.loadConfig();
    if (mounted) setState(() => _cfg = cfg);
  }

  Future<void> _openEditor() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => NasArchiveSettingsPage(
          eventStore: widget.eventStore,
          nasStore: _nas,
          posterStoreLoader: widget.posterStoreLoader,
        ),
      ),
    );
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final cfg = _cfg;
    final subtitle = cfg == null
        ? '读取配置中…'
        : cfg.isReady
        ? '${cfg.weeklyTuesdayEnabled ? '每周二凌晨自动归档 · ' : ''}${cfg.retentionPolicy.label}'
        : '未启用 · 点击配置家庭局域网 WebDAV（每周二凌晨自动归档）';

    return ChekiCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      child: ListTile(
        key: const ValueKey('settings-open-nas'),
        dense: true,
        visualDensity: VisualDensity.compact,
        contentPadding: EdgeInsets.zero,
        title: const Text(
          '局域网 NAS 原图归档',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: ChekiColors.ink,
          ),
        ),
        subtitle: Text(
          subtitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12, color: ChekiColors.muted),
        ),
        trailing: const Icon(Icons.chevron_right, size: 20),
        onTap: _openEditor,
      ),
    );
  }
}

/// Full configuration page for LAN-only Tuesday early-morning NAS WebDAV archiving.
class NasArchiveSettingsPage extends StatefulWidget {
  const NasArchiveSettingsPage({
    required this.eventStore,
    this.nasStore,
    this.posterStoreLoader,
    super.key,
  });

  final LiveEventStore eventStore;
  final NasArchiveStore? nasStore;
  final Future<PosterStore> Function()? posterStoreLoader;

  @override
  State<NasArchiveSettingsPage> createState() => _NasArchiveSettingsPageState();
}

class _NasArchiveSettingsPageState extends State<NasArchiveSettingsPage> {
  late final _nas = widget.nasStore ?? NasArchiveStore();
  NasArchiveConfig _cfg = const NasArchiveConfig();
  NasArchiveStatus _status = const NasArchiveStatus();
  late final _urlCtrl = TextEditingController(text: _cfg.baseUrl);
  late final _userCtrl = TextEditingController(text: _cfg.username);
  late final _passCtrl = TextEditingController(text: _cfg.password);
  bool _obscure = true;
  bool _busy = false;
  String? _feedback;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final cfg = await _nas.loadConfig();
    final st = await _nas.loadStatus();
    if (!mounted) return;
    setState(() {
      _cfg = cfg;
      _status = st;
      _urlCtrl.text = cfg.baseUrl;
      _userCtrl.text = cfg.username;
      _passCtrl.text = cfg.password;
    });
  }

  NasArchiveConfig _currentDraft() => _cfg.copyWith(
    baseUrl: _urlCtrl.text.trim(),
    username: _userCtrl.text.trim(),
    password: _passCtrl.text,
  );

  Future<void> _save({String? message}) async {
    final saved = await _nas.saveConfig(_currentDraft());
    if (!mounted) return;
    setState(() {
      _cfg = saved;
      _feedback = message ?? '局域网 NAS 归档设置已保存';
    });
  }

  Future<void> _testConn() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _feedback = '正在探测局域网 NAS…';
    });
    final res = await _nas.testConnection(_currentDraft());
    if (!mounted) return;
    setState(() {
      _busy = false;
      _feedback = res.message;
    });
  }

  Future<void> _archiveNow() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _feedback = '正在检查局域网并归档原图…';
    });
    try {
      final saved = await _nas.saveConfig(_currentDraft());
      final ps = await (widget.posterStoreLoader ?? PosterStore.app)();
      final res = await _nas.archiveNow(
        eventStore: widget.eventStore,
        posterStore: ps,
        configOverride: saved,
      );
      final st = await _nas.loadStatus();
      if (!mounted) return;
      setState(() {
        _cfg = saved;
        _status = st;
        _busy = false;
        _feedback = res.message;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _feedback = '归档失败：$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('局域网 NAS 原图归档')),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            ChekiCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '仅在家庭局域网 Wi-Fi 下归档原图至 Nota66（不走 Tailscale）；本地始终保留缩略图。',
                    style: TextStyle(fontSize: 12, color: ChekiColors.muted),
                  ),
                  SwitchListTile(
                    key: const ValueKey('nas-enable-switch'),
                    contentPadding: EdgeInsets.zero,
                    value: _cfg.enabled,
                    title: const Text('启用局域网 NAS 归档'),
                    onChanged: (v) async {
                      setState(() => _cfg = _cfg.copyWith(enabled: v));
                      await _save(
                        message: v ? '已启用局域网 NAS 归档' : '已暂停局域网 NAS 归档',
                      );
                    },
                  ),
                  TextField(
                    key: const ValueKey('nas-url-input'),
                    controller: _urlCtrl,
                    decoration: const InputDecoration(
                      labelText: 'WebDAV 局域网地址',
                      hintText: 'http://192.168.31.101:18090',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          key: const ValueKey('nas-user-input'),
                          controller: _userCtrl,
                          decoration: const InputDecoration(
                            labelText: '用户名',
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          key: const ValueKey('nas-pass-input'),
                          controller: _passCtrl,
                          obscureText: _obscure,
                          decoration: InputDecoration(
                            labelText: '密码',
                            isDense: true,
                            suffixIcon: IconButton(
                              onPressed: () =>
                                  setState(() => _obscure = !_obscure),
                              icon: Icon(
                                _obscure
                                    ? Icons.visibility
                                    : Icons.visibility_off,
                                size: 18,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<NasRetentionPolicy>(
                    key: const ValueKey('nas-retention-dropdown'),
                    initialValue: _cfg.retentionPolicy,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: '归档后本地原图释放策略',
                      isDense: true,
                    ),
                    items: [
                      for (final p in NasRetentionPolicy.values)
                        DropdownMenuItem(value: p, child: Text(p.label)),
                    ],
                    onChanged: (v) {
                      if (v != null) {
                        setState(() => _cfg = _cfg.copyWith(retentionPolicy: v));
                      }
                    },
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    value: _cfg.weeklyTuesdayEnabled,
                    title: const Text('每周二凌晨自动归档（02:00–05:00 · 仅 Wi-Fi）'),
                    subtitle: _cfg.nextScheduledAt == null
                        ? null
                        : Text(
                            '下次计划：${_cfg.nextScheduledAt!.replaceFirst('T', ' ')}',
                            style: const TextStyle(fontSize: 12),
                          ),
                    onChanged: (v) => setState(
                      () => _cfg = _cfg.copyWith(weeklyTuesdayEnabled: v),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton(
                        key: const ValueKey('nas-save-button'),
                        onPressed: _busy ? null : () => _save(),
                        child: const Text('保存'),
                      ),
                      OutlinedButton(
                        key: const ValueKey('nas-test-button'),
                        onPressed: _busy ? null : _testConn,
                        child: const Text('测试连接'),
                      ),
                      OutlinedButton(
                        key: const ValueKey('nas-archive-now-button'),
                        onPressed: _busy ? null : _archiveNow,
                        child: Text(_busy ? '处理中…' : '立即归档到 NAS'),
                      ),
                    ],
                  ),
                  if (_feedback != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      _feedback!,
                      style: const TextStyle(
                        fontSize: 12,
                        color: ChekiColors.blueInk,
                      ),
                    ),
                  ],
                  if (_status.lastMessage != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      '上次归档：${_status.lastMessage}',
                      style: const TextStyle(
                        fontSize: 12,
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
    );
  }
}
