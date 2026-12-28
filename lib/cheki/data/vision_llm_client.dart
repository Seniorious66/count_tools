import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import '../domain/tt_parse_contract.dart';
import 'poster_store.dart';
import 'vision_llm_settings.dart';

final class PickedPosterImage {
  const PickedPosterImage({
    required this.originalBytes,
    required this.thumbBytes,
    Uint8List? llmBytes,
    required this.width,
    required this.height,
  }) : llmBytes = llmBytes ?? originalBytes;

  final Uint8List originalBytes;
  final Uint8List llmBytes;
  final Uint8List thumbBytes;
  final int width;
  final int height;
}

/// Native Android photo picker, triple-resolution JPEG encoder (2560px archive +
/// 1600px LLM + 480px thumb), and foreground keep-alive channel for background survival.
class PosterMediaPicker {
  static const _channel = MethodChannel('com.seniorious66.counttools/media');

  Future<PickedPosterImage?> pickPoster() async {
    final res = await _channel.invokeMapMethod<String, dynamic>(
      'pickPosterImage',
    );
    if (res == null) return null;
    final original = res['originalBytes'];
    final thumb = res['thumbBytes'];
    final llm = res['llmBytes'];
    if (original is! Uint8List || thumb is! Uint8List) return null;
    return PickedPosterImage(
      originalBytes: original,
      llmBytes: llm is Uint8List ? llm : original,
      thumbBytes: thumb,
      width: (res['width'] as num?)?.toInt() ?? 0,
      height: (res['height'] as num?)?.toInt() ?? 0,
    );
  }

  Future<void> beginParseKeepAlive() async {
    try {
      await _channel.invokeMethod<void>('beginParseKeepAlive');
    } catch (_) {}
  }

  Future<void> endParseKeepAlive() async {
    try {
      await _channel.invokeMethod<void>('endParseKeepAlive');
    } catch (_) {}
  }
}

/// Stores lightweight per-event crosscheck diffs under
/// `app_flutter/event_posters/crosscheck/<safeEventId>.json` without altering schema 10.
class CrosscheckCacheStore {
  CrosscheckCacheStore(this.posterStore);

  final PosterStore posterStore;

  Directory get _dir =>
      Directory(p.join(posterStore.rootDir.path, 'event_posters/crosscheck'));

  File _fileFor(String eventId) {
    final safeId = eventId.replaceAll(RegExp(r'[^A-Za-z0-9_\-]'), '_');
    return File(p.join(_dir.path, '$safeId.json'));
  }

  Future<void> saveDiffs(
    String eventId, {
    required Map<int, CrosscheckSlotDiff> diffs,
    String? crosscheckModelLabel,
  }) async {
    final file = _fileFor(eventId);
    if (diffs.isEmpty) {
      if (await file.exists()) await file.delete();
      return;
    }
    await _dir.create(recursive: true);
    await file.writeAsString(
      jsonEncode({
        'crosscheckModelLabel': crosscheckModelLabel,
        'diffs': diffs.values.map((d) => d.toJson()).toList(),
      }),
    );
  }

  Future<({String? modelLabel, Map<int, CrosscheckSlotDiff> diffs})> loadDiffs(
    String eventId,
  ) async {
    final file = _fileFor(eventId);
    if (!await file.exists()) {
      return (modelLabel: null, diffs: const <int, CrosscheckSlotDiff>{});
    }
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) {
        return (modelLabel: null, diffs: const <int, CrosscheckSlotDiff>{});
      }
      final map = <int, CrosscheckSlotDiff>{};
      final list = decoded['diffs'];
      if (list is List) {
        for (final item in list) {
          if (item is Map) {
            final diff = CrosscheckSlotDiff.fromJson(
              item.cast<String, Object?>(),
            );
            map[diff.slotIndex] = diff;
          }
        }
      }
      return (
        modelLabel: decoded['crosscheckModelLabel'] as String?,
        diffs: map,
      );
    } catch (_) {
      return (modelLabel: null, diffs: const <int, CrosscheckSlotDiff>{});
    }
  }

  Future<void> clearDiff(String eventId, int slotIndex) async {
    final current = await loadDiffs(eventId);
    if (!current.diffs.containsKey(slotIndex)) return;
    final next = Map<int, CrosscheckSlotDiff>.from(current.diffs)
      ..remove(slotIndex);
    await saveDiffs(
      eventId,
      diffs: next,
      crosscheckModelLabel: current.modelLabel,
    );
  }

  Future<void> deleteForEvent(String eventId) async {
    final file = _fileFor(eventId);
    if (await file.exists()) await file.delete();
  }
}

/// OpenAI-compatible Vision LLM client with benchmark-proven idol TT prompt,
/// local catalog dictionary injection, and optional parallel no-think crosscheck.
class VisionLlmClient {
  VisionLlmClient({
    HttpClient Function()? httpClientFactory,
    this.requestTimeout = const Duration(seconds: 240),
    this.chunkIdleTimeout = const Duration(seconds: 60),
  }) : _httpClientFactory = httpClientFactory ?? HttpClient.new;

  final HttpClient Function() _httpClientFactory;
  final Duration requestTimeout;
  final Duration chunkIdleTimeout;

  static const String basePrompt = '''
你是偶像演出（地下偶像 Live）时间表（TT 图 / 宣发海报）结构化解析助手。
请仔细阅读图片中的所有文字，提取活动元数据与全部演出/环节时间表，并**仅返回一个合法 JSON 对象**（不要输出 Markdown 代码块标记，不要输出额外解释）。

严格字段定义：
{
  "title": "活动主标题",
  "occurred_on": "YYYY-MM-DD（活动起始日期；若海报把年份写在标题如 2026 且日期写 12.31，应合并为 2026-12-31；无法确定时 null）",
  "open_time": "HH:MM（开场/OPEN时间，没有则 null）",
  "start_time": "HH:MM（开演/START时间，没有则 null）",
  "venue": "演出场馆名称（没有则 null）",
  "slots": [
    {
      "raw_name": "团体名或环节名（逐字准确抄录海报印刷文字，切勿臆造或翻译）",
      "live_start": "HH:MM",
      "live_end": "HH:MM",
      "meet_start": "HH:MM 或 null（仅当海报明确列出 Meet/特典会/物贩时间时填写）",
      "meet_end": "HH:MM 或 null",
      "is_intermission": false
    }
  ]
}

关键规则（必须严格遵守）：
1. **超越 24h 制（跨午夜累加）**：一场活动按起始日算一天。如果时间表跨过午夜 00:00（例如前一行 23:20-23:40，下一行 23:40-00:15 或 00:15-00:40），跨天后的小时必须加 24：00:15 写作 "24:15"，01:30 写作 "25:30"，04:00 写作 "28:00"。绝不能回绕成 "00:xx"！
2. **完整性与顺序**：必须按时间顺序完整提取海报上的**每一行/每一格**，不得遗漏、合并或截断。
3. **过场环节识别**：仅当该行明确是过场/非演出团体（如“入场+换气”、“跨年SP环节”、“换场”、“开场”、“MC”）时将 is_intermission 设为 true；注意像“凌晨12点”这类名字是偶像团体，is_intermission 必须为 false。
4. **Live 与 Meet 分离**：若海报中每个团同时标注了 Live 时间和 Meet（特典会）时间，请分别填入 live_start/live_end 与 meet_start/meet_end。
''';

  static String buildPrompt({List<String> knownGroupNames = const []}) {
    final cleaned = knownGroupNames
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();
    if (cleaned.isEmpty) return basePrompt;
    // Cap at 180 group names to keep prompt concise even for huge catalogs.
    final capped = cleaned.take(180).join(', ');
    return '''$basePrompt
【参考资料：用户本地已有团体库】
当海报中某些小字或艺术字模糊难辨时，请将看到的字形、字母长度、Logo 外观与下方参考词表逐一比对校准；
若画面字形与参考库中某团明显不符（是未收录的新团），请忠实按画面抄录，严禁强行套用无关团名：
$capped
''';
  }

  Future<ParsedTtResult> parseWithProfile({
    required LlmModelProfile profile,
    required Uint8List imageBytes,
    List<String> knownGroupNames = const [],
  }) async {
    if (!profile.isConfigured) {
      throw StateError('模型「${profile.name}」尚未填完 Base URL / API Key / Model');
    }
    final prompt = buildPrompt(knownGroupNames: knownGroupNames);
    final b64 = base64Encode(imageBytes);

    final body = <String, Object?>{
      'model': profile.model.trim(),
      'stream': true,
      'temperature': 0,
      'max_tokens': profile.maxTokens,
      'messages': [
        {
          'role': 'user',
          'content': [
            {
              'type': 'image_url',
              'image_url': {
                'url': 'data:image/jpeg;base64,$b64',
                'detail': 'high',
              },
            },
            {'type': 'text', 'text': prompt},
          ],
        },
      ],
    };
    if (profile.supportsQwenThinkingParam) {
      body['enable_thinking'] = profile.enableThinking;
    }

    final endpoint = _chatCompletionsUri(profile.baseUrl);
    final client = _httpClientFactory();
    client.connectionTimeout = const Duration(seconds: 20);
    client.idleTimeout = chunkIdleTimeout;
    try {
      final req = await client.postUrl(endpoint).timeout(const Duration(seconds: 30));
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${profile.apiKey.trim()}');
      req.headers.set(HttpHeaders.acceptHeader, 'text/event-stream, application/json');
      req.headers.contentType = ContentType.json;
      req.add(utf8.encode(jsonEncode(body)));
      final resp = await req.close().timeout(chunkIdleTimeout);

      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        final errText = await utf8.decodeStream(resp).timeout(const Duration(seconds: 15));
        final preview = errText.length > 240
            ? '${errText.substring(0, 240)}…'
            : errText;
        throw HttpException(
          '识图接口返回 HTTP ${resp.statusCode}: $preview',
          uri: endpoint,
        );
      }

      final ct = (resp.headers.contentType?.mimeType ?? '').toLowerCase();
      final text = ct.contains('text/event-stream')
          ? await _readSseContent(resp)
          : await _readJsonOrSseFallback(resp);
      if (text.trim().isEmpty) {
        throw const FormatException('模型返回内容为空，请确认该模型支持图片输入');
      }
      final parsedJson = extractJsonObject(text);
      return parseTtJsonPayload(
        parsedJson,
        primaryModelLabel: profile.model.trim(),
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<String> _readSseContent(HttpClientResponse resp) async {
    final buf = StringBuffer();
    final deadline = DateTime.now().add(requestTimeout);
    final lines = resp
        .timeout(chunkIdleTimeout)
        .transform(utf8.decoder)
        .transform(const LineSplitter());
    await for (final rawLine in lines) {
      if (DateTime.now().isAfter(deadline)) {
        throw TimeoutException('识图总耗时超过上限');
      }
      final line = rawLine.trim();
      if (!line.startsWith('data:')) continue;
      final data = line.substring(5).trim();
      if (data.isEmpty || data == '[DONE]') continue;
      try {
        final obj = jsonDecode(data);
        if (obj is! Map) continue;
        final choices = obj['choices'];
        if (choices is! List || choices.isEmpty) continue;
        final first = choices.first;
        if (first is! Map) continue;
        final delta = first['delta'] ?? first['message'];
        if (delta is Map && delta['content'] != null) {
          buf.write(_flattenContent(delta['content']));
        }
      } catch (_) {
        // Ignore partial heartbeat/metadata SSE frames.
      }
    }
    return buf.toString();
  }

  Future<String> _readJsonOrSseFallback(HttpClientResponse resp) async {
    final respText = await utf8.decodeStream(resp).timeout(requestTimeout);
    if (respText.trimLeft().startsWith('data:')) {
      final buf = StringBuffer();
      for (final rawLine in const LineSplitter().convert(respText)) {
        final line = rawLine.trim();
        if (!line.startsWith('data:')) continue;
        final data = line.substring(5).trim();
        if (data.isEmpty || data == '[DONE]') continue;
        try {
          final obj = jsonDecode(data);
          if (obj is Map && obj['choices'] is List && (obj['choices'] as List).isNotEmpty) {
            final first = (obj['choices'] as List).first;
            if (first is Map) {
              final delta = first['delta'] ?? first['message'];
              if (delta is Map && delta['content'] != null) {
                buf.write(_flattenContent(delta['content']));
              }
            }
          }
        } catch (_) {}
      }
      return buf.toString();
    }
    final root = jsonDecode(respText);
    if (root is! Map) throw const FormatException('接口响应格式异常');
    final choices = root['choices'];
    if (choices is! List || choices.isEmpty) {
      throw const FormatException('模型未返回有效结果');
    }
    final first = choices.first;
    final message = first is Map ? first['message'] : null;
    final content = message is Map ? message['content'] : null;
    return _flattenContent(content);
  }

  /// Runs primary Vision LLM and optional no-think crosscheck model in parallel.
  /// Primary result is always authoritative; crosscheck failures degrade silently
  /// with a non-blocking warning while preserving primary results.
  Future<ParsedTtResult> parseWithOptionalCrosscheck({
    required LlmModelProfile primary,
    LlmModelProfile? crosscheck,
    required Uint8List imageBytes,
    List<String> knownGroupNames = const [],
  }) async {
    if (crosscheck == null || !crosscheck.isConfigured || crosscheck.id == primary.id) {
      return parseWithProfile(
        profile: primary,
        imageBytes: imageBytes,
        knownGroupNames: knownGroupNames,
      );
    }

    // Launch both models concurrently so crosscheck adds zero extra wait time!
    final primaryFuture = parseWithProfile(
      profile: primary,
      imageBytes: imageBytes,
      knownGroupNames: knownGroupNames,
    );
    final crosscheckFuture = parseWithProfile(
      profile: crosscheck.copyWith(enableThinking: false),
      imageBytes: imageBytes,
      knownGroupNames: knownGroupNames,
    ).then<({ParsedTtResult? result, String? error})>(
      (r) => (result: r, error: null),
      onError: (Object e) => (result: null, error: e.toString()),
    );

    final primaryResult = await primaryFuture;
    final secondaryOutcome = await crosscheckFuture;

    if (secondaryOutcome.result == null) {
      return ParsedTtResult(
        title: primaryResult.title,
        occurredOn: primaryResult.occurredOn,
        openTime: primaryResult.openTime,
        startTime: primaryResult.startTime,
        venue: primaryResult.venue,
        slots: primaryResult.slots,
        primaryModelLabel: primaryResult.primaryModelLabel,
        crosscheckModelLabel: crosscheck.model.trim(),
        crosscheckWarning: '复核模型本次未返回结果，已保留主模型结果',
      );
    }

    final diffs = computeCrosscheckDiffs(
      primaryResult.slots,
      secondaryOutcome.result!.slots,
    );
    return ParsedTtResult(
      title: primaryResult.title,
      occurredOn: primaryResult.occurredOn,
      openTime: primaryResult.openTime,
      startTime: primaryResult.startTime,
      venue: primaryResult.venue,
      slots: primaryResult.slots,
      primaryModelLabel: primaryResult.primaryModelLabel,
      crosscheckModelLabel: crosscheck.model.trim(),
      crosscheckDiffs: diffs,
    );
  }

  static Uri _chatCompletionsUri(String rawBaseUrl) {
    final trimmed = rawBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (trimmed.endsWith('/chat/completions')) {
      return Uri.parse(trimmed);
    }
    return Uri.parse('$trimmed/chat/completions');
  }

  static String _flattenContent(Object? content) {
    if (content is String) return content;
    if (content is List) {
      final buf = StringBuffer();
      for (final item in content) {
        if (item is Map && item['text'] is String) {
          buf.write(item['text']);
        }
      }
      return buf.toString();
    }
    return '';
  }
}
