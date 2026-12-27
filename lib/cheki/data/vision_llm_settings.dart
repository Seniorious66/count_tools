import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// User-configured OpenAI-compatible Vision LLM profile.
final class LlmModelProfile {
  const LlmModelProfile({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    this.enableThinking = false,
    this.maxTokens = 16384,
  });

  final String id;
  final String name;
  final String baseUrl;
  final String apiKey;
  final String model;
  final bool enableThinking;
  final int maxTokens;

  bool get isConfigured =>
      baseUrl.trim().isNotEmpty &&
      apiKey.trim().isNotEmpty &&
      model.trim().isNotEmpty;

  /// True for Qwen-family models that understand Bailian's `enable_thinking`.
  bool get supportsQwenThinkingParam =>
      model.toLowerCase().contains('qwen');

  LlmModelProfile copyWith({
    String? id,
    String? name,
    String? baseUrl,
    String? apiKey,
    String? model,
    bool? enableThinking,
    int? maxTokens,
  }) => LlmModelProfile(
    id: id ?? this.id,
    name: name ?? this.name,
    baseUrl: baseUrl ?? this.baseUrl,
    apiKey: apiKey ?? this.apiKey,
    model: model ?? this.model,
    enableThinking: enableThinking ?? this.enableThinking,
    maxTokens: maxTokens ?? this.maxTokens,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'baseUrl': baseUrl,
    'apiKey': apiKey,
    'model': model,
    'enableThinking': enableThinking,
    'maxTokens': maxTokens,
  };

  factory LlmModelProfile.fromJson(Map<String, Object?> json) => LlmModelProfile(
    id: (json['id'] as String? ?? '').trim(),
    name: (json['name'] as String? ?? '').trim(),
    baseUrl: (json['baseUrl'] as String? ?? '').trim(),
    apiKey: (json['apiKey'] as String? ?? '').trim(),
    model: (json['model'] as String? ?? '').trim(),
    enableThinking: json['enableThinking'] == true,
    maxTokens: (json['maxTokens'] as num?)?.toInt() ?? 16384,
  );

  static LlmModelProfile qwen4MaxPreset({String id = 'preset_qwen4_max'}) =>
      LlmModelProfile(
        id: id,
        name: 'Qwen qwen4-max（主力·开思考）',
        baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
        apiKey: '',
        model: 'qwen4-max',
        enableThinking: true,
        maxTokens: 16384,
      );

  static LlmModelProfile alayaDeepSeekPreset({
    String id = 'preset_alaya_deepseek',
  }) => LlmModelProfile(
    id: id,
    name: 'Alaya deepseek-v4.1-flash（无思考复核）',
    baseUrl: 'https://token.alayanew.com/v1',
    apiKey: '',
    model: 'deepseek-v4.1-flash',
    enableThinking: false,
    maxTokens: 16384,
  );

  static LlmModelProfile deepSeekFlashPreset({
    String id = 'preset_deepseek_flash',
  }) => LlmModelProfile(
    id: id,
    name: 'DeepSeek deepseek-flash（备选）',
    baseUrl: 'https://api.deepseek.com/v1',
    apiKey: '',
    model: 'deepseek-flash',
    enableThinking: false,
    maxTokens: 16384,
  );
}

final class VisionLlmConfig {
  const VisionLlmConfig({
    required this.profiles,
    this.primaryProfileId,
    this.crosscheckEnabled = false,
    this.crosscheckProfileId,
    this.injectLocalCatalog = true,
  });

  final List<LlmModelProfile> profiles;
  final String? primaryProfileId;
  final bool crosscheckEnabled;
  final String? crosscheckProfileId;
  final bool injectLocalCatalog;

  LlmModelProfile? get primaryProfile {
    if (profiles.isEmpty) return null;
    if (primaryProfileId != null) {
      for (final p in profiles) {
        if (p.id == primaryProfileId) return p;
      }
    }
    return profiles.first;
  }

  LlmModelProfile? get crosscheckProfile {
    if (!crosscheckEnabled || crosscheckProfileId == null) return null;
    for (final p in profiles) {
      if (p.id == crosscheckProfileId && p.id != primaryProfile?.id) {
        return p;
      }
    }
    return null;
  }

  List<LlmModelProfile> get configuredProfiles =>
      profiles.where((p) => p.isConfigured).toList();

  VisionLlmConfig copyWith({
    List<LlmModelProfile>? profiles,
    Object? primaryProfileId = _unset,
    bool? crosscheckEnabled,
    Object? crosscheckProfileId = _unset,
    bool? injectLocalCatalog,
  }) => VisionLlmConfig(
    profiles: profiles ?? this.profiles,
    primaryProfileId: identical(primaryProfileId, _unset)
        ? this.primaryProfileId
        : primaryProfileId as String?,
    crosscheckEnabled: crosscheckEnabled ?? this.crosscheckEnabled,
    crosscheckProfileId: identical(crosscheckProfileId, _unset)
        ? this.crosscheckProfileId
        : crosscheckProfileId as String?,
    injectLocalCatalog: injectLocalCatalog ?? this.injectLocalCatalog,
  );

  Map<String, Object?> toJson() => {
    'profiles': profiles.map((p) => p.toJson()).toList(),
    'primaryProfileId': primaryProfileId,
    'crosscheckEnabled': crosscheckEnabled,
    'crosscheckProfileId': crosscheckProfileId,
    'injectLocalCatalog': injectLocalCatalog,
  };

  factory VisionLlmConfig.defaults() => VisionLlmConfig(
    profiles: [
      LlmModelProfile.qwen4MaxPreset(),
      LlmModelProfile.alayaDeepSeekPreset(),
    ],
    primaryProfileId: 'preset_qwen4_max',
    crosscheckEnabled: true,
    crosscheckProfileId: 'preset_alaya_deepseek',
    injectLocalCatalog: true,
  );

  factory VisionLlmConfig.fromJson(Map<String, Object?> json) {
    final rawList = json['profiles'];
    final profiles = <LlmModelProfile>[];
    if (rawList is List) {
      for (final item in rawList) {
        if (item is Map) {
          final parsed = LlmModelProfile.fromJson(item.cast<String, Object?>());
          if (parsed.id.isNotEmpty) profiles.add(parsed);
        }
      }
    }
    if (profiles.isEmpty) {
      return VisionLlmConfig.defaults();
    }
    return VisionLlmConfig(
      profiles: profiles,
      primaryProfileId: json['primaryProfileId'] as String?,
      crosscheckEnabled: json['crosscheckEnabled'] == true,
      crosscheckProfileId: json['crosscheckProfileId'] as String?,
      injectLocalCatalog: json['injectLocalCatalog'] != false,
    );
  }
}

const Object _unset = Object();

class VisionLlmSettingsStore {
  static const prefKey = 'cheki_vision_llm_config';

  Future<VisionLlmConfig> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(prefKey);
    if (raw == null || raw.trim().isEmpty) {
      return VisionLlmConfig.defaults();
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return VisionLlmConfig.fromJson(decoded.cast<String, Object?>());
      }
    } catch (_) {
      // Fall back safely to defaults on malformed prefs.
    }
    return VisionLlmConfig.defaults();
  }

  Future<void> save(VisionLlmConfig config) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(prefKey, jsonEncode(config.toJson()));
  }
}
