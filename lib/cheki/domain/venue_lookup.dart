import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// Canonical livehouse venue entry for city-aware fuzzy lookup.
final class VenueRule {
  const VenueRule({
    required this.canonicalName,
    this.city,
    this.aliases = const [],
    this.isMultiCityChain = false,
  });

  final String canonicalName;
  final String? city;
  final List<String> aliases;
  final bool isMultiCityChain;

  Map<String, Object?> toJson() => {
    'canonicalName': canonicalName,
    'city': city,
    'aliases': aliases,
  };

  factory VenueRule.fromJson(Map<String, Object?> json) => VenueRule(
    canonicalName: (json['canonicalName'] as String? ?? '').trim(),
    city: (json['city'] as String?)?.trim(),
    aliases: [
      for (final a in (json['aliases'] as List? ?? const []))
        if (a.toString().trim().isNotEmpty) a.toString().trim(),
    ],
  );
}

/// City-aware livehouse venue lookup & fuzzy canonicalizer.
///
/// Key guarantees:
/// 1. Same single-city venue with varying prefixes/addresses merges cleanly
///    (e.g. `新世界树剧场`, `上海·新世界树剧场`, `Neo YGG 新世界树剧场`,
///    `黄浦区南京西路2-68号新世界城12楼6号馆新世界树剧场` -> `上海·新世界树剧场`),
///    while a shared multi-hall building/floor address alone (e.g. `新世界城12F`
///    without a specific hall/venue name) NEVER swallows other halls on the same floor.
/// 2. Multi-city chains (`MAO Livehouse` / `猫`, `VAS` / `瓦肆`, `Modern Sky Lab`,
///    `疆进酒`, `VOX`, etc.) NEVER merge across different cities
///    (e.g. `上海猫` / `MAO LIVEHOUSE SHANGHAI` -> `上海·MAO Livehouse` stays
///    strictly distinct from `广州猫` / `MAO LIVEHOUSE GUANGZHOU` -> `广州·MAO Livehouse`,
///    and city-less `MAO Livehouse` leaves the city prefix blank as `MAO Livehouse`).
/// 3. Street names containing other city names (e.g. `重庆南路`, `南京西路`, `北京西路`)
///    do NOT mis-trigger wrong cities.
class VenueLookup {
  static const customRulesPrefKey = 'cheki_venue_lookup_rules';

  static const List<(String, List<String>)> _cityPatterns = [
    ('上海', ['上海', 'shanghai', '沪']),
    ('广州', ['广州', 'guangzhou', '穗']),
    ('北京', ['北京', 'beijing']),
    ('深圳', ['深圳', 'shenzhen']),
    ('杭州', ['杭州', 'hangzhou']),
    ('成都', ['成都', 'chengdu']),
    ('武汉', ['武汉', 'wuhan']),
    ('南京', ['南京', 'nanjing']),
    ('苏州', ['苏州', 'suzhou']),
    ('重庆', ['重庆', 'chongqing']),
    ('天津', ['天津', 'tianjin']),
    ('西安', ['西安', 'xian', "xi'an"]),
    ('长沙', ['长沙', 'changsha']),
    ('厦门', ['厦门', 'xiamen']),
    ('青岛', ['青岛', 'qingdao']),
    ('合肥', ['合肥', 'hefei']),
    ('郑州', ['郑州', 'zhengzhou']),
    ('宁波', ['宁波', 'ningbo']),
    ('无锡', ['无锡', 'wuxi']),
    ('福州', ['福州', 'fuzhou']),
    ('沈阳', ['沈阳', 'shenyang']),
    ('大连', ['大连', 'dalian']),
    ('昆明', ['昆明', 'kunming']),
    ('香港', ['香港', 'hongkong', 'hong kong']),
    ('台北', ['台北', 'taipei']),
    ('东京', ['东京', 'tokyo']),
    ('大阪', ['大阪', 'osaka']),
  ];

  /// Street/road names that contain city names (especially in Shanghai) and
  /// must be masked out before city extraction.
  static final RegExp _streetCityNoise = RegExp(
    r'(?:重庆|南京|北京|天津|成都|杭州|广州|武汉|苏州|深圳|长沙|西安|厦门|青岛|福州|宁波|无锡|合肥|郑州|大连|沈阳|昆明)[东西南北中]?(?:路|大道|街|巷|弄|桥|河)',
  );

  /// Multi-city chain definitions: `(canonicalChainName, aliasKeywords)`.
  static const List<(String, List<String>)> _multiCityChains = [
    ('MAO Livehouse', ['maolivehouse', 'mao', '猫live', '上海猫', '广州猫', '北京猫', '杭州猫', '成都猫', '深圳猫', '武汉猫']),
    ('瓦肆 VAS', ['瓦肆', 'vaslive', 'vasest', 'vas']),
    ('Modern Sky Lab', ['modernskylab', 'modernsky', '摩登天空']),
    ('疆进酒', ['疆进酒', 'omnospace']),
    ('VOX Livehouse', ['voxlivehouse', 'vox']),
    ('声音共和', ['声音共和']),
    ('太空间', ['太空间', 'taispace']),
    ('CH8 冇独空间', ['ch8', '冇独空间']),
    ('稻香音乐空间', ['稻香音乐空间']),
    ('蛙厂 RMMF', ['蛙厂', 'rmmf']),
  ];

  /// Built-in well-known venues (address/brand clues -> canonical name).
  static const List<VenueRule> builtInRules = [
    VenueRule(
      canonicalName: '上海·新世界树剧场',
      city: '上海',
      aliases: [
        '新世界树剧场',
        '新世界树',
        '世界树剧场',
        'neoygg',
        'ygg剧场',
        '新世界城12楼6号馆',
        '新世界城12f6号馆',
        '新世界城12层6号馆',
      ],
    ),
    VenueRule(
      canonicalName: '上海·MAO Livehouse',
      city: '上海',
      aliases: [
        '上海mao',
        '上海猫',
        'maolivehouseshanghai',
        'maoshanghai',
        '重庆南路308',
      ],
    ),
    VenueRule(
      canonicalName: '广州·MAO Livehouse',
      city: '广州',
      aliases: [
        '广州mao',
        '广州猫',
        'maolivehouseguangzhou',
        'maoguangzhou',
        '永庆坊mao',
        '太古仓mao',
        '中大mao',
      ],
    ),
    VenueRule(
      canonicalName: '北京·MAO Livehouse',
      city: '北京',
      aliases: ['北京mao', '北京猫', 'maolivehousebeijing', '五棵松mao'],
    ),
    VenueRule(
      canonicalName: '杭州·MAO Livehouse',
      city: '杭州',
      aliases: ['杭州mao', '杭州猫', 'maolivehousehangzhou'],
    ),
    VenueRule(
      canonicalName: '成都·MAO Livehouse',
      city: '成都',
      aliases: ['成都mao', '成都猫', 'maolivehousechengdu'],
    ),
    VenueRule(
      canonicalName: '深圳·MAO Livehouse',
      city: '深圳',
      aliases: ['深圳mao', '深圳猫', 'maolivehouseshenzhen'],
    ),
    VenueRule(
      canonicalName: '武汉·MAO Livehouse',
      city: '武汉',
      aliases: ['武汉mao', '武汉猫', 'maolivehousewuhan'],
    ),
    VenueRule(
      canonicalName: '上海·瓦肆 VAS',
      city: '上海',
      aliases: ['上海vas', '上海瓦肆', '万航渡后路19', 'vaslivehouse', 'vasshanghai'],
    ),
    VenueRule(
      canonicalName: '上海·育音堂音乐公园',
      city: '上海',
      aliases: ['育音堂音乐公园', '愚园路1398'],
    ),
    VenueRule(
      canonicalName: '上海·育音堂',
      city: '上海',
      aliases: ['育音堂', '凯旋路851'],
    ),
    VenueRule(
      canonicalName: '上海·万代南梦宫 梦想剧场',
      city: '上海',
      aliases: ['梦想剧场'],
    ),
    VenueRule(
      canonicalName: '上海·万代南梦宫 未来剧场',
      city: '上海',
      aliases: ['未来剧场'],
    ),
    VenueRule(
      canonicalName: '上海·万代南梦宫上海文化中心',
      city: '上海',
      aliases: ['万代南梦宫', 'bandainamco'],
    ),
    VenueRule(
      canonicalName: '上海·星临天下',
      city: '上海',
      aliases: ['星临天下', '星临剧场'],
    ),
    VenueRule(
      canonicalName: '上海·Modern Sky Lab',
      city: '上海',
      aliases: ['上海modernsky', '瑞虹天地月亮湾'],
    ),
    VenueRule(
      canonicalName: '上海·THE BOXX',
      city: '上海',
      aliases: ['theboxx', 'boxx城市乐园'],
    ),
    VenueRule(
      canonicalName: '上海·CAVE ART VENUE',
      city: '上海',
      aliases: ['caveartvenue', 'caveart'],
    ),
    VenueRule(
      canonicalName: '上海·百联ZX创趣场',
      city: '上海',
      aliases: ['百联zx', 'zx创趣场'],
    ),
    VenueRule(
      canonicalName: '上海·大世界',
      city: '上海',
      aliases: ['上海大世界'],
    ),
    VenueRule(
      canonicalName: '深圳·B10 现场',
      city: '深圳',
      aliases: ['b10现场', 'b10live'],
    ),
    VenueRule(
      canonicalName: '深圳·BO LIVE',
      city: '深圳',
      aliases: ['bolive'],
    ),
    VenueRule(
      canonicalName: '杭州·酒球会',
      city: '杭州',
      aliases: ['酒球会', '9club'],
    ),
    VenueRule(
      canonicalName: '成都·正火艺术中心',
      city: '成都',
      aliases: ['正火艺术中心'],
    ),
    VenueRule(
      canonicalName: '北京·福浪 Livehouse',
      city: '北京',
      aliases: ['福浪livehouse', '福浪'],
    ),
  ];

  static String _norm(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'[\s·・•\-_/\\.,，。()（）\[\]【】!！?？:：]+'), '');

  /// Extracts a city name from a raw venue/address string while ignoring
  /// street names that happen to include another city (e.g. 重庆南路 / 南京西路).
  static String? extractCity(String raw) {
    final masked = raw.replaceAll(_streetCityNoise, ' ').toLowerCase();
    for (final (city, tokens) in _cityPatterns) {
      for (final tok in tokens) {
        if (tok == '沪' || tok == '穗') {
          // Single-char shorthand only if prefixed/isolated
          if (RegExp('(^|[\\s·(（])$tok').hasMatch(masked)) return city;
        } else if (masked.contains(tok)) {
          return city;
        }
      }
    }
    return null;
  }

  /// Detects if a raw venue string belongs to a known multi-city livehouse chain.
  static String? detectMultiCityChain(String raw) {
    final norm = _norm(raw);
    if (norm.isEmpty) return null;
    for (final (chainName, keywords) in _multiCityChains) {
      for (final kw in keywords) {
        final nkw = _norm(kw);
        if (nkw == 'mao' || nkw == 'vas' || nkw == 'vox') {
          // Word-boundary check for short Latin chain codes so random words don't trigger.
          if (RegExp('(^|[^a-z])$nkw([^a-z]|\$)').hasMatch(raw.toLowerCase())) {
            return chainName;
          }
        } else if (norm.contains(nkw)) {
          return chainName;
        }
      }
    }
    // Special check for shorthand "<城市>猫" (e.g. 上海猫 / 广州猫 / 深圳猫)
    if (RegExp(r'(上海|广州|北京|深圳|杭州|成都|武汉|南京|重庆|长沙|西安)猫').hasMatch(norm)) {
      return 'MAO Livehouse';
    }
    return null;
  }

  /// Resolves a raw venue string to its canonical venue name using:
  /// 1) user custom alias rules;
  /// 2) built-in venue lookup rules (strictly city-guarded);
  /// 3) multi-city chain + city combination (`<城市>·<连锁名>`);
  /// 4) cleaned original string fallback.
  static String resolve(
    String? raw, {
    List<VenueRule> customRules = const [],
  }) {
    if (raw == null) return '未填写场地';
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '未填写场地';

    final city = extractCity(trimmed);
    final norm = _norm(trimmed);

    // 1. User custom rules first (highest priority, still city-safe).
    for (final rule in customRules) {
      if (_matchesRule(norm, city, rule)) {
        return rule.canonicalName;
      }
    }

    // 2. Built-in iconic venue rules.
    for (final rule in builtInRules) {
      if (_matchesRule(norm, city, rule)) {
        return rule.canonicalName;
      }
    }

    // 3. Multi-city chain handling: strictly separate by city (leave city blank if unspecified).
    final chain = detectMultiCityChain(trimmed);
    if (chain != null) {
      if (city != null) return '$city·$chain';
      return chain;
    }

    return trimmed;
  }

  static bool _matchesRule(String normRaw, String? rawCity, VenueRule rule) {
    // Strict city guard: never match a rule belonging to a DIFFERENT city!
    if (rawCity != null && rule.city != null && rawCity != rule.city) {
      return false;
    }
    final normCanon = _norm(rule.canonicalName);
    if (normRaw == normCanon) return true;
    for (final alias in rule.aliases) {
      final na = _norm(alias);
      if (na.isNotEmpty && normRaw.contains(na)) {
        return true;
      }
    }
    return false;
  }

  /// Groups a list of raw venue names into unified canonical display labels,
  /// applying city-guarded fuzzy clustering even for unlisted custom venues
  /// (e.g., `上海星梦剧院` + `星梦剧院` -> `上海星梦剧院`, while keeping
  /// `上海某某空间` and `广州某某空间` strictly separate!).
  static Map<String, String> buildCanonicalMap(
    Iterable<String?> rawVenues, {
    List<VenueRule> customRules = const [],
  }) {
    final result = <String, String>{};
    // Track unlisted cluster representatives: (city, hallKey, coreKey, displayLabel)
    final clusters =
        <({String? city, String? hallKey, String coreKey, String label})>[];

    for (final raw in rawVenues) {
      if (raw == null || raw.trim().isEmpty) continue;
      final trimmed = raw.trim();
      if (result.containsKey(trimmed)) continue;

      final resolved = resolve(trimmed, customRules: customRules);
      // If resolved matched a known rule or chain, use it directly.
      final matchedRuleOrChain =
          resolved != trimmed || detectMultiCityChain(trimmed) != null;
      if (matchedRuleOrChain) {
        result[trimmed] = resolved;
        continue;
      }

      // Dynamic city-guarded & hall-guarded fuzzy matching for unlisted venues.
      final city = extractCity(trimmed);
      final hallKey = _extractHallKey(trimmed);
      final coreKey = _stripCityAndNoise(trimmed, city);
      String? matchedLabel;

      for (var i = 0; i < clusters.length; i++) {
        final c = clusters[i];
        // NEVER merge across two different cities!
        if (city != null && c.city != null && city != c.city) continue;
        // NEVER merge distinct halls/rooms in the same building/floor
        // (e.g. 新世界城12F vs 新世界城12F 2号馆 vs 新世界城12F 3号馆)!
        if (hallKey != c.hallKey) continue;
        if (coreKey.length >= 2 &&
            c.coreKey.length >= 2 &&
            (coreKey == c.coreKey ||
                (coreKey.length >= 3 &&
                    c.coreKey.length >= 3 &&
                    (coreKey.contains(c.coreKey) ||
                        c.coreKey.contains(coreKey))))) {
          // Prefer the version that includes city info as the cluster label.
          if (c.city == null && city != null) {
            final upgraded = '$city·${c.label}';
            clusters[i] = (
              city: city,
              hallKey: c.hallKey,
              coreKey: c.coreKey,
              label: upgraded,
            );
            // Upgrade earlier mappings to this cluster too.
            for (final entry in result.entries.toList()) {
              if (entry.value == c.label) result[entry.key] = upgraded;
            }
            matchedLabel = upgraded;
          } else {
            matchedLabel = c.label;
          }
          break;
        }
      }

      if (matchedLabel != null) {
        result[trimmed] = matchedLabel;
      } else {
        clusters.add((
          city: city,
          hallKey: hallKey,
          coreKey: coreKey,
          label: trimmed,
        ));
        result[trimmed] = trimmed;
      }
    }
    return result;
  }

  static final RegExp _hallPattern = RegExp(
    r'(\d+\s*号(?:馆|厅|剧场|空间)|[a-z0-9]+\s*(?:号)?厅|hall\s*[a-z0-9]+|stage\s*[a-z0-9]+)',
    caseSensitive: false,
  );

  static String? _extractHallKey(String raw) {
    final m = _hallPattern.firstMatch(raw);
    return m == null ? null : _norm(m.group(0)!);
  }

  static String _stripCityAndNoise(String raw, String? city) {
    var s = raw.replaceAll(_streetCityNoise, ' ').toLowerCase();
    if (city != null) {
      for (final (c, tokens) in _cityPatterns) {
        if (c == city) {
          for (final tok in tokens) {
            if (tok.length >= 2) s = s.replaceAll(tok, '');
          }
        }
      }
    }
    s = s.replaceAll(RegExp(r'市|省|区'), '');
    return _norm(s);
  }

  static Future<List<VenueRule>> loadCustomRules() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(customRulesPrefKey);
    if (raw == null || raw.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return [
          for (final item in decoded)
            if (item is Map)
              VenueRule.fromJson(item.cast<String, Object?>()),
        ].where((r) => r.canonicalName.isNotEmpty).toList();
      }
    } catch (_) {}
    return const [];
  }

  static Future<void> saveCustomRules(List<VenueRule> rules) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      customRulesPrefKey,
      jsonEncode(rules.map((r) => r.toJson()).toList()),
    );
  }
}
