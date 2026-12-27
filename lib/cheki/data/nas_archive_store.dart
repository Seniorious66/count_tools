import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../domain/live_event_contract.dart';
import 'event_store.dart';
import 'poster_store.dart';

enum NasRetentionPolicy {
  immediate('immediate', '归档后立即清理本地原图', 0),
  days14('days_14', '归档且满 14 天后清理（推荐）', 14),
  days30('days_30', '归档且满 30 天后清理', 30),
  keepForever('keep_forever', '仅归档，永久保留本地原图', null);

  const NasRetentionPolicy(this.key, this.label, this.days);
  final String key;
  final String label;
  final int? days;

  static NasRetentionPolicy fromKey(String? raw) => values.firstWhere(
    (p) => p.key == raw,
    orElse: () => NasRetentionPolicy.days14,
  );
}

final class NasArchiveConfig {
  const NasArchiveConfig({
    this.enabled = false,
    this.baseUrl = 'http://192.168.31.101:18090',
    this.username = 'cheki-posters',
    this.password = '',
    this.retentionPolicy = NasRetentionPolicy.days14,
    this.weeklyTuesdayEnabled = true,
    this.nextScheduledAt,
  });

  final bool enabled;
  final String baseUrl;
  final String username;
  final String password;
  final NasRetentionPolicy retentionPolicy;
  final bool weeklyTuesdayEnabled;
  final String? nextScheduledAt;

  bool get isReady =>
      enabled &&
      baseUrl.trim().isNotEmpty &&
      username.trim().isNotEmpty &&
      password.isNotEmpty;

  NasArchiveConfig copyWith({
    bool? enabled,
    String? baseUrl,
    String? username,
    String? password,
    NasRetentionPolicy? retentionPolicy,
    bool? weeklyTuesdayEnabled,
    Object? nextScheduledAt = _unset,
  }) => NasArchiveConfig(
    enabled: enabled ?? this.enabled,
    baseUrl: baseUrl ?? this.baseUrl,
    username: username ?? this.username,
    password: password ?? this.password,
    retentionPolicy: retentionPolicy ?? this.retentionPolicy,
    weeklyTuesdayEnabled: weeklyTuesdayEnabled ?? this.weeklyTuesdayEnabled,
    nextScheduledAt: identical(nextScheduledAt, _unset)
        ? this.nextScheduledAt
        : nextScheduledAt as String?,
  );

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'baseUrl': baseUrl.trim(),
    'username': username.trim(),
    'password': password,
    'retentionPolicy': retentionPolicy.key,
    'weeklyTuesdayEnabled': weeklyTuesdayEnabled,
    'nextScheduledAt': nextScheduledAt,
  };

  factory NasArchiveConfig.fromJson(Map<String, Object?> json) =>
      NasArchiveConfig(
        enabled: json['enabled'] == true,
        baseUrl: (json['baseUrl'] as String? ?? 'http://192.168.31.101:18090')
            .trim(),
        username: (json['username'] as String? ?? 'cheki-posters').trim(),
        password: json['password'] as String? ?? '',
        retentionPolicy: NasRetentionPolicy.fromKey(
          json['retentionPolicy'] as String?,
        ),
        weeklyTuesdayEnabled: json['weeklyTuesdayEnabled'] != false,
        nextScheduledAt: json['nextScheduledAt'] as String?,
      );
}

const Object _unset = Object();

final class NasArchiveStatus {
  const NasArchiveStatus({this.lastRunAt, this.lastMessage});

  final String? lastRunAt;
  final String? lastMessage;

  factory NasArchiveStatus.fromJson(Map<String, Object?> json) =>
      NasArchiveStatus(
        lastRunAt: json['lastRunAt'] as String?,
        lastMessage: json['lastMessage'] as String?,
      );

  Map<String, Object?> toJson() => {
    'lastRunAt': lastRunAt,
    'lastMessage': lastMessage,
  };
}

final class NasArchiveRunResult {
  const NasArchiveRunResult({
    required this.reachable,
    required this.uploaded,
    required this.pruned,
    required this.failed,
    required this.message,
  });

  final bool reachable;
  final int uploaded;
  final int pruned;
  final int failed;
  final String message;
}

class NasNotOnLanException implements Exception {
  const NasNotOnLanException([
    this.message = '原图已归档至家庭局域网 NAS，回家连 Wi-Fi 可看高清原图',
  ]);
  final String message;

  @override
  String toString() => message;
}

/// LAN-only WebDAV poster archive manager synchronized with Android's
/// weekly Tuesday early-morning (02:00-05:00) JobScheduler task.
class NasArchiveStore {
  NasArchiveStore({
    HttpClient Function()? httpClientFactory,
    DateTime Function()? clock,
    this.probeTimeout = const Duration(seconds: 3),
    this.transferTimeout = const Duration(seconds: 30),
  }) : _httpClientFactory = httpClientFactory ?? HttpClient.new,
       _clock = clock ?? DateTime.now;

  static const configPrefKey = 'cheki_nas_archive_config';
  static const statusPrefKey = 'cheki_nas_archive_status';
  static const _channel = MethodChannel('com.seniorious66.counttools/nas_archive');

  final HttpClient Function() _httpClientFactory;
  final DateTime Function() _clock;
  final Duration probeTimeout;
  final Duration transferTimeout;

  Future<NasArchiveConfig> loadConfig() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(configPrefKey);
    if (raw == null || raw.trim().isEmpty) return const NasArchiveConfig();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return NasArchiveConfig.fromJson(decoded.cast<String, Object?>());
      }
    } catch (_) {}
    return const NasArchiveConfig();
  }

  Future<NasArchiveConfig> saveConfig(NasArchiveConfig config) async {
    String? nextAt = config.nextScheduledAt;
    if (config.enabled && config.weeklyTuesdayEnabled) {
      nextAt = await _scheduleNativeTuesday() ?? nextAt;
    } else {
      await _cancelNativeTuesday();
      nextAt = null;
    }
    final saved = config.copyWith(nextScheduledAt: nextAt);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(configPrefKey, jsonEncode(saved.toJson()));
    return saved;
  }

  Future<NasArchiveStatus> loadStatus() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(statusPrefKey);
    if (raw == null || raw.trim().isEmpty) return const NasArchiveStatus();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return NasArchiveStatus.fromJson(decoded.cast<String, Object?>());
      }
    } catch (_) {}
    return const NasArchiveStatus();
  }

  Future<void> _saveStatus(String message) async {
    final prefs = await SharedPreferences.getInstance();
    final status = NasArchiveStatus(
      lastRunAt: _clock().toIso8601String(),
      lastMessage: message,
    );
    await prefs.setString(statusPrefKey, jsonEncode(status.toJson()));
  }

  Future<String?> _scheduleNativeTuesday() async {
    try {
      return await _channel.invokeMethod<String>('scheduleTuesdayArchive');
    } catch (_) {
      return null;
    }
  }

  Future<void> _cancelNativeTuesday() async {
    try {
      await _channel.invokeMethod<void>('cancelTuesdayArchive');
    } catch (_) {}
  }

  String _authHeader(NasArchiveConfig cfg) =>
      'Basic ${base64Encode(utf8.encode('${cfg.username.trim()}:${cfg.password}'))}';

  String _cleanBase(NasArchiveConfig cfg) =>
      cfg.baseUrl.trim().replaceAll(RegExp(r'/+$'), '');

  /// Fast 3-second LAN WebDAV probe (`PROPFIND /`).
  Future<({bool ok, String message})> testConnection(
    NasArchiveConfig cfg,
  ) async {
    if (cfg.baseUrl.trim().isEmpty ||
        cfg.username.trim().isEmpty ||
        cfg.password.isEmpty) {
      return (ok: false, message: '请先填写局域网 WebDAV 地址、用户名和密码');
    }
    final client = _httpClientFactory();
    client.connectionTimeout = probeTimeout;
    try {
      final uri = Uri.parse('${_cleanBase(cfg)}/');
      final req = await client.openUrl('PROPFIND', uri).timeout(probeTimeout);
      req.headers.set(HttpHeaders.authorizationHeader, _authHeader(cfg));
      req.headers.set('Depth', '0');
      final resp = await req.close().timeout(probeTimeout);
      await resp.drain<void>();
      if (resp.statusCode == 207 ||
          (resp.statusCode >= 200 && resp.statusCode < 300)) {
        return (ok: true, message: '局域网 NAS 连接成功 (HTTP ${resp.statusCode})');
      }
      if (resp.statusCode == 401 || resp.statusCode == 403) {
        return (ok: false, message: '认证失败 (HTTP ${resp.statusCode})，请核对用户名和密码');
      }
      return (ok: false, message: 'NAS 返回异常状态 HTTP ${resp.statusCode}');
    } catch (_) {
      return (ok: false, message: '未检测到局域网 NAS（请确认手机已连接家里 Wi-Fi）');
    } finally {
      client.close(force: true);
    }
  }

  /// Archives all unarchived local original posters to LAN WebDAV, then
  /// applies the configured local retention policy ONLY on verified archived rows.
  Future<NasArchiveRunResult> archiveNow({
    required LiveEventStore eventStore,
    required PosterStore posterStore,
    NasArchiveConfig? configOverride,
  }) async {
    final cfg = configOverride ?? await loadConfig();
    if (!cfg.isReady) {
      const msg = '未启用或未完整配置局域网 NAS';
      return const NasArchiveRunResult(
        reachable: false,
        uploaded: 0,
        pruned: 0,
        failed: 0,
        message: msg,
      );
    }

    final probe = await testConnection(cfg);
    if (!probe.ok) {
      await _saveStatus(probe.message);
      return NasArchiveRunResult(
        reachable: false,
        uploaded: 0,
        pruned: 0,
        failed: 0,
        message: probe.message,
      );
    }

    final base = _cleanBase(cfg);
    final auth = _authHeader(cfg);
    final events = await eventStore.listEvents();
    final createdYears = <String>{};
    var uploaded = 0;
    var failed = 0;

    for (final ev in events) {
      if (ev.posterOriginalPath == null || ev.posterArchivedAt != null) {
        continue;
      }
      final file = posterStore.resolveRelative(ev.posterOriginalPath);
      if (file == null || !await file.exists()) continue;

      final year = _extractYear(ev.occurredOn);
      final safeId = ev.id.replaceAll(RegExp(r'[^A-Za-z0-9_\-]'), '_');
      final remoteRel = '/$year/$safeId.jpg';

      if (createdYears.add(year)) {
        await _ensureMkcol('$base/$year', auth);
      }
      final bytes = await file.readAsBytes();
      final ok = await _putBytes('$base$remoteRel', auth, bytes);
      if (ok) {
        await eventStore.markPosterArchived(
          ev.id,
          remoteRef: remoteRel,
          archivedAt: _clock().toIso8601String(),
        );
        uploaded++;
      } else {
        failed++;
      }
    }

    // Apply local retention ONLY on verified archived posters.
    var pruned = 0;
    final keepDays = cfg.retentionPolicy.days;
    if (keepDays != null) {
      final refreshed = await eventStore.listEvents();
      final cutoff = _clock().subtract(Duration(days: keepDays));
      for (final ev in refreshed) {
        if (ev.posterOriginalPath == null || ev.posterArchivedAt == null) {
          continue;
        }
        final file = posterStore.resolveRelative(ev.posterOriginalPath);
        final shouldDelete = keepDays == 0 ||
            file == null ||
            !await file.exists() ||
            (DateTime.tryParse(ev.updatedAt) ?? await file.lastModified())
                .isBefore(cutoff);
        if (shouldDelete) {
          if (file != null && await file.exists()) {
            await file.delete();
          }
          await eventStore.clearOriginalPosterPath(ev.id);
          pruned++;
        }
      }
    }

    final msg =
        '归档完成：上传 $uploaded 张，释放本地 $pruned 张${failed > 0 ? '，失败 $failed 张' : ''}';
    await _saveStatus(msg);
    return NasArchiveRunResult(
      reachable: true,
      uploaded: uploaded,
      pruned: pruned,
      failed: failed,
      message: msg,
    );
  }

  /// Foreground catch-up: if weekly Tuesday archive is enabled and the most
  /// recent Tuesday 05:00 window was missed (e.g. phone was away from home),
  /// silently attempts a LAN archive once.
  Future<NasArchiveRunResult?> catchUpIfMissedTuesday({
    required LiveEventStore eventStore,
    required PosterStore posterStore,
  }) async {
    final cfg = await loadConfig();
    if (!cfg.isReady || !cfg.weeklyTuesdayEnabled) return null;
    final status = await loadStatus();
    final now = _clock();
    final lastTuesday5am = _mostRecentTuesdayFiveAm(now);
    final lastRun = status.lastRunAt == null
        ? null
        : DateTime.tryParse(status.lastRunAt!);
    if (lastRun != null && !lastRun.isBefore(lastTuesday5am)) {
      return null;
    }
    return archiveNow(
      eventStore: eventStore,
      posterStore: posterStore,
      configOverride: cfg,
    );
  }

  /// Fetches an archived original poster from LAN NAS WebDAV on demand.
  Future<Uint8List> fetchOriginalFromNas(
    LiveEvent event, {
    NasArchiveConfig? configOverride,
  }) async {
    final cfg = configOverride ?? await loadConfig();
    final ref = event.posterRemoteRef?.trim();
    if (!cfg.isReady || ref == null || ref.isEmpty) {
      throw const NasNotOnLanException();
    }
    final client = _httpClientFactory();
    client.connectionTimeout = probeTimeout;
    try {
      final rel = ref.startsWith('/') ? ref : '/$ref';
      final uri = Uri.parse('${_cleanBase(cfg)}$rel');
      final req = await client.getUrl(uri).timeout(probeTimeout);
      req.headers.set(HttpHeaders.authorizationHeader, _authHeader(cfg));
      final resp = await req.close().timeout(transferTimeout);
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        await resp.drain<void>();
        throw NasNotOnLanException('从 NAS 读取原图失败 (HTTP ${resp.statusCode})');
      }
      final chunks = <int>[];
      await for (final chunk in resp.timeout(transferTimeout)) {
        chunks.addAll(chunk);
      }
      return Uint8List.fromList(chunks);
    } on NasNotOnLanException {
      rethrow;
    } catch (_) {
      throw const NasNotOnLanException();
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _ensureMkcol(String dirUrl, String auth) async {
    final client = _httpClientFactory();
    client.connectionTimeout = probeTimeout;
    try {
      final req = await client
          .openUrl('MKCOL', Uri.parse(dirUrl))
          .timeout(probeTimeout);
      req.headers.set(HttpHeaders.authorizationHeader, auth);
      final resp = await req.close().timeout(probeTimeout);
      await resp.drain<void>();
    } catch (_) {
      // Directory may already exist (405) or be created implicitly.
    } finally {
      client.close(force: true);
    }
  }

  Future<bool> _putBytes(String url, String auth, Uint8List bytes) async {
    final client = _httpClientFactory();
    client.connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client
          .openUrl('PUT', Uri.parse(url))
          .timeout(transferTimeout);
      req.headers.set(HttpHeaders.authorizationHeader, auth);
      req.headers.contentType = ContentType('image', 'jpeg');
      req.contentLength = bytes.length;
      req.add(bytes);
      final resp = await req.close().timeout(transferTimeout);
      await resp.drain<void>();
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  String _extractYear(String? occurredOn) {
    if (occurredOn != null && occurredOn.length >= 4) {
      final y = occurredOn.substring(0, 4);
      if (RegExp(r'^\d{4}$').hasMatch(y)) return y;
    }
    return _clock().year.toString();
  }

  static DateTime _mostRecentTuesdayFiveAm(DateTime now) {
    final today5am = DateTime(now.year, now.month, now.day, 5);
    var daysBack = (now.weekday - DateTime.tuesday + 7) % 7;
    if (daysBack == 0 && now.isBefore(today5am)) {
      daysBack = 7;
    }
    return today5am.subtract(Duration(days: daysBack));
  }
}
