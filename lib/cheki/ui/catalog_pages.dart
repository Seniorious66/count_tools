import 'package:flutter/material.dart';
import '../../data/database/data_base.dart';
import '../../page/home_page/home_page.dart';
import '../data/catalog_contract.dart';
import '../data/catalog_store.dart';
import '../data/identity_contract.dart';
import '../data/identity_store.dart';
import '../data/record_store.dart';
import '../data/ticket_store.dart';
import '../data/bi_query.dart';
import '../data/event_store.dart';
import '../domain/group_abbreviation.dart';
import 'bi_page.dart';
import 'ticket_pages.dart';
import 'backup_page.dart';
import 'transport_page.dart';
import 'legacy_mapping_page.dart';
import 'record_pages.dart';
import 'identity_pages.dart';
import 'components.dart';
import 'theme.dart';
import 'entity_grid.dart';

class CatalogManagementPage extends StatelessWidget {
  CatalogManagementPage({
    CatalogStore? store,
    this.showLegacy = false,
    this.reportAccess,
    super.key,
  }) : store = store ?? CatalogStore(() => DatabaseHelper().database);
  final CatalogStore store;
  // Internal navigation boundary; legacy data and recovery are unaffected.
  final bool showLegacy;
  final BiFileAccess? reportAccess;
  Widget _compactCard({
    required String title,
    String? subtitle,
    required VoidCallback onTap,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: ChekiCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      child: ListTile(
        dense: true,
        visualDensity: const VisualDensity(horizontal: 0, vertical: -3),
        minVerticalPadding: 2,
        contentPadding: EdgeInsets.zero,
        title: Text(
          title,
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: ChekiColors.ink,
          ),
        ),
        subtitle: subtitle == null
            ? null
            : Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: ChekiColors.muted),
              ),
        trailing: const Icon(
          Icons.chevron_right,
          size: 20,
          color: ChekiColors.muted,
        ),
        onTap: onTap,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => Theme(
    data: chekiTheme(),
    child: Scaffold(
      appBar: AppBar(title: const Text('管理')),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          children: [
            if (showLegacy)
              _compactCard(
                title: '旧版项目',
                onTap: () => Navigator.push<void>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const HomePage(title: '旧版项目'),
                  ),
                ),
              ),
            _compactCard(
              title: 'Cheki记录',
              subtitle: '查看和修改记录',
              onTap: () => Navigator.push<void>(
                context,
                MaterialPageRoute(
                  builder: (_) => RecordListPage(
                    store: RecordStore(store.database, clock: store.clock),
                  ),
                ),
              ),
            ),
            _compactCard(
              title: '券种管理',
              subtitle: '个人券、团体券与默认属性',
              onTap: () => Navigator.push<void>(
                context,
                MaterialPageRoute(
                  builder: (_) => TicketLibraryPage(
                    store: TicketStore(store.database, clock: store.clock),
                    definitionsOnly: true,
                  ),
                ),
              ),
            ),
            for (final kind in IdentityKind.values.reversed)
              _compactCard(
                title: kind == IdentityKind.member ? '成员' : '同人关联',
                subtitle: kind == IdentityKind.member
                    ? '团体、名称、颜色与转团历史'
                    : '手动关联同一人的不同成员身份',
                onTap: () => Navigator.push<void>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => IdentityListPage(
                      kind: kind,
                      store: IdentityStore(
                        store.database,
                        clock: store.clock,
                      ),
                    ),
                  ),
                ),
              ),
            for (final kind in CatalogKind.values)
              _compactCard(
                title: kind.label,
                subtitle:
                    kind == CatalogKind.group ? '新增、修改和停用' : '三寸、五寸及自定义尺寸',
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => Theme(
                      data: chekiTheme(),
                      child: CatalogListPage(kind: kind, store: store),
                    ),
                  ),
                ),
              ),
            if (showLegacy)
              _compactCard(
                title: '旧档案映射',
                subtitle: '只读原文、明确映射和迁移预览',
                onTap: () => Navigator.push<void>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const LegacyMappingPage(),
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: ChekiCard(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                child: ExpansionTile(
                  key: const ValueKey('management-reports'),
                  visualDensity: const VisualDensity(horizontal: 0, vertical: -3),
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: EdgeInsets.zero,
                  shape: const Border(),
                  collapsedShape: const Border(),
                  title: const Text(
                    '报表与导出',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: ChekiColors.ink,
                    ),
                  ),
                  children: [
                    ListTile(
                      dense: true,
                      visualDensity: const VisualDensity(
                        horizontal: 0,
                        vertical: -3,
                      ),
                      contentPadding: EdgeInsets.zero,
                      title: const Text('购券、库存与CSV'),
                      subtitle: const Text('期间流水、统计及花费导出'),
                      trailing: const Icon(Icons.chevron_right, size: 20),
                      onTap: () => Navigator.push<void>(
                        context,
                        MaterialPageRoute(
                          builder: (_) => BiPage(
                            store: BiStore(store.database, clock: store.clock),
                            records: RecordStore(
                              store.database,
                              clock: store.clock,
                            ),
                            access: reportAccess,
                            reportsOnly: true,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            _compactCard(
              title: '备份与恢复',
              subtitle: '完整账本、设置和附件',
              onTap: () => Navigator.push<void>(
                context,
                MaterialPageRoute(builder: (_) => const BackupPage()),
              ),
            ),
            _compactCard(
              title: '数据导入与导出',
              subtitle: 'CSV 多表、交易追加与完整快照',
              onTap: () => Navigator.push<void>(
                context,
                MaterialPageRoute(builder: (_) => const TransportPage()),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class CatalogListPage extends StatefulWidget {
  const CatalogListPage({required this.kind, required this.store, super.key});
  final CatalogKind kind;
  final CatalogStore store;
  @override
  State<CatalogListPage> createState() => _CatalogListPageState();
}

class _CatalogListPageState extends State<CatalogListPage> {
  late Future<List<CatalogEntity>> _items;
  @override
  void initState() {
    super.initState();
    _items = widget.store.list(widget.kind);
  }

  void _reload() => setState(() {
    _items = widget.store.list(widget.kind);
  });
  Future<void> _edit([CatalogEntity? item]) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => Theme(
          data: chekiTheme(),
          child: CatalogEditPage(
            kind: widget.kind,
            store: widget.store,
            original: item,
          ),
        ),
      ),
    );
    if (mounted && saved == true) _reload();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.kind.label),
      actions: [
        IconButton(
          onPressed: () => _edit(),
          tooltip: '新增${widget.kind.label}',
          icon: const Icon(Icons.add),
        ),
      ],
    ),
    body: SafeArea(
      top: false,
      child: FutureBuilder<List<CatalogEntity>>(
        future: _items,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('读取失败，请重试'),
                  TextButton(onPressed: _reload, child: const Text('重试')),
                ],
              ),
            );
          }
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final items = snapshot.data!;
          if (items.isEmpty) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('还没有${widget.kind.label}'),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: () => _edit(),
                    child: Text('新增${widget.kind.label}'),
                  ),
                ],
              ),
            );
          }
          return RefreshIndicator(
            onRefresh: () async {
              _reload();
              await _items;
            },
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(16),
              children: [
                if (widget.kind == CatalogKind.group)
                  CompactEntityGrid(
                    items: [
                      for (final item in items)
                        EntityGridItem(
                          id: 'group-${item.id}',
                          name: item.name,
                          inactiveLabel: item.active ? null : '团体已停用',
                          onTap: () => _edit(item),
                        ),
                    ],
                  )
                else
                  for (final item in items)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: ChekiCard(
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(item.name),
                          subtitle: Text(item.active ? '使用中' : '已停用'),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _edit(item),
                        ),
                      ),
                    ),
              ],
            ),
          );
        },
      ),
    ),
  );
}

class CatalogEditPage extends StatefulWidget {
  const CatalogEditPage({
    required this.kind,
    required this.store,
    this.original,
    super.key,
  });
  final CatalogKind kind;
  final CatalogStore store;
  final CatalogEntity? original;
  @override
  State<CatalogEditPage> createState() => _CatalogEditPageState();
}

class _CatalogEditPageState extends State<CatalogEditPage> {
  late final _name = TextEditingController(
    text: widget.original?.knownName ?? '',
  );
  final _shortName = TextEditingController();
  String _initialShortName = '';
  late bool _active = widget.original?.active ?? true;
  final _operationId = newOperationId();
  String? _error;
  bool _saving = false, _discarded = false;
  bool get _dirty =>
      _name.text != (widget.original?.knownName ?? '') ||
      (widget.kind == CatalogKind.group &&
          _shortName.text.trim() != _initialShortName) ||
      _active != (widget.original?.active ?? true);
  @override
  void initState() {
    super.initState();
    _name.addListener(_inputChanged);
    _shortName.addListener(_inputChanged);
    if (widget.kind == CatalogKind.group && widget.original != null) {
      _loadGroupShortName();
    }
  }

  Future<void> _loadGroupShortName() async {
    try {
      final meta = await LiveEventStore(
        widget.store.database,
        clock: widget.store.clock,
      ).listGroupMeta();
      final existing = meta[widget.original!.id]?.shortName ?? '';
      if (!mounted) return;
      _initialShortName = existing;
      if (_shortName.text.isEmpty && existing.isNotEmpty) {
        _shortName.text = existing;
      }
      setState(() {});
    } catch (_) {
      // Ignore on pre-schema-10 isolated test databases.
    }
  }

  void _inputChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _name.removeListener(_inputChanged);
    _shortName.removeListener(_inputChanged);
    _name.dispose();
    _shortName.dispose();
    super.dispose();
  }

  Future<void> _discard() async {
    if (_saving) return;
    if (!_dirty) {
      _leaveWithoutSaving();
      return;
    }
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('放弃修改？'),
        content: const Text('未保存的内容将丢弃。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('继续编辑'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('放弃'),
          ),
        ],
      ),
    );
    if (mounted && accepted == true) {
      _leaveWithoutSaving();
    }
  }

  void _leaveWithoutSaving() {
    setState(() => _discarded = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.pop(context);
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final original = widget.original;
      final CatalogEntity savedEntity;
      if (original == null) {
        savedEntity = await widget.store.create(
          widget.kind,
          name: _name.text,
          operationId: _operationId,
        );
      } else {
        savedEntity = await widget.store.edit(
          widget.kind,
          original: original,
          name: _name.text,
          active: _active,
          operationId: _operationId,
        );
      }
      if (widget.kind == CatalogKind.group &&
          _shortName.text.trim() != _initialShortName) {
        try {
          await LiveEventStore(
            widget.store.database,
            clock: widget.store.clock,
          ).setGroupShortName(savedEntity.id, _shortName.text);
        } catch (_) {
          // Ignore on pre-schema-10 isolated test databases.
        }
      }
      RecordStore.invalidateReads();
      TicketStore.invalidateReads();
      if (mounted) {
        setState(() {
          _saving = false;
          _discarded = true;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) Navigator.pop(context, true);
        });
      }
    } on CatalogException catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = error.message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '保存失败，输入已保留，请重试';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<bool>(
    // Always inspect live input on a back request, including before the next
    // frame has rebuilt after typing. Successful saves explicitly allow pop.
    canPop: !_saving && _discarded,
    onPopInvokedWithResult: (popped, result) {
      if (!popped && !_saving) _discard();
    },
    child: Scaffold(
      appBar: AppBar(
        title: Text(
          '${widget.original == null ? '新增' : '修改'}${widget.kind.label}',
        ),
        actions: [
          if (widget.original != null)
            IconButton(
              tooltip: '修改历史',
              onPressed: _saving
                  ? null
                  : () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => Theme(
                          data: chekiTheme(),
                          child: CatalogHistoryPage(
                            kind: widget.kind,
                            store: widget.store,
                            original: widget.original!,
                          ),
                        ),
                      ),
                    ),
              icon: const Icon(Icons.history),
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  TextField(
                    controller: _name,
                    enabled: !_saving,
                    textInputAction: TextInputAction.done,
                    decoration: InputDecoration(
                      labelText: '${widget.kind.label}名称',
                      errorText: _error,
                    ),
                  ),
                  if (widget.kind == CatalogKind.group)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: TextField(
                        key: const ValueKey('group-short-name'),
                        controller: _shortName,
                        enabled: !_saving,
                        maxLength: 8,
                        decoration: InputDecoration(
                          labelText: '简称（跨团显示）',
                          hintText: _name.text.trim().isEmpty
                              ? '留空自动生成 3 字母缩写'
                              : '留空自动：${autoGroupAbbreviation(_name.text)}',
                          counterText: '',
                        ),
                      ),
                    ),
                  if (widget.original != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: ChekiCard(
                        child: SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          value: _active,
                          title: const Text('使用中'),
                          subtitle: Text(
                            widget.kind == CatalogKind.group
                                ? '停用后不能在新记录中选择该团体，也不能为它新增成员。历史、颜色和库存保留，不会自动停用旗下券种。'
                                : '停用后保留历史记录',
                          ),
                          onChanged: _saving
                              ? null
                              : (value) => setState(() => _active = value),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: _saving ? null : _save,
                  child: Text(_saving ? '正在保存…' : '保存'),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class CatalogHistoryPage extends StatefulWidget {
  const CatalogHistoryPage({
    required this.kind,
    required this.store,
    required this.original,
    super.key,
  });
  final CatalogKind kind;
  final CatalogStore store;
  final CatalogEntity original;
  @override
  State<CatalogHistoryPage> createState() => _CatalogHistoryPageState();
}

class _CatalogHistoryPageState extends State<CatalogHistoryPage> {
  late Future<List<Map<String, Object?>>> _history;
  @override
  void initState() {
    super.initState();
    _reload();
  }

  void _reload() {
    _history = widget.store.history(widget.kind, widget.original.id);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('修改历史')),
    body: SafeArea(
      top: false,
      child: FutureBuilder<List<Map<String, Object?>>>(
        future: _history,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(
              child: TextButton(
                onPressed: () => setState(_reload),
                child: const Text('读取失败，点击重试'),
              ),
            );
          }
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.data!.isEmpty) return const Center(child: Text('尚无修改'));
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              for (final row in snapshot.data!.reversed)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: ChekiCard(
                    child: Builder(
                      builder: (context) {
                        final after = CatalogEntity.fromRow(
                          decodeSqlRow(row['after_json'] as String),
                        );
                        final before = row['before_json'] == null
                            ? null
                            : CatalogEntity.fromRow(
                                decodeSqlRow(row['before_json'] as String),
                              );
                        final stamp = DateTime.parse(
                          row['created_at'] as String,
                        ).toUtc().add(const Duration(hours: 8));
                        final shown = stamp
                            .toIso8601String()
                            .substring(0, 19)
                            .replaceFirst('T', ' ');
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              before == null
                                  ? '新增 ${after.name}'
                                  : '${before.name} → ${after.name}',
                            ),
                            Text(
                              after.active ? '使用中' : '${widget.kind.label}已停用',
                            ),
                            const SizedBox(height: 8),
                            Text(
                              shown,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    ),
  );
}
