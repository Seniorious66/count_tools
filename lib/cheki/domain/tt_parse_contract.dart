import 'dart:convert';
import 'live_event_contract.dart';

/// Slot-level discrepancy detected when the optional no-think crosscheck model
/// disagrees with the primary Vision LLM output.
final class CrosscheckSlotDiff {
  const CrosscheckSlotDiff({
    required this.slotIndex,
    required this.crosscheckName,
    this.crosscheckLiveStartMin,
    this.crosscheckLiveEndMin,
    this.crosscheckMeetStartMin,
    this.crosscheckMeetEndMin,
    required this.reason,
  });

  final int slotIndex;
  final String crosscheckName;
  final int? crosscheckLiveStartMin;
  final int? crosscheckLiveEndMin;
  final int? crosscheckMeetStartMin;
  final int? crosscheckMeetEndMin;
  final String reason;

  String get summaryLabel {
    final parts = <String>[crosscheckName];
    final live = formatExtendedRange(
      crosscheckLiveStartMin,
      crosscheckLiveEndMin,
    );
    if (live.isNotEmpty) parts.add('Live $live');
    final meet = formatExtendedRange(
      crosscheckMeetStartMin,
      crosscheckMeetEndMin,
    );
    if (meet.isNotEmpty) parts.add('Meet $meet');
    return parts.join(' · ');
  }

  Map<String, Object?> toJson() => {
    'slotIndex': slotIndex,
    'crosscheckName': crosscheckName,
    'crosscheckLiveStartMin': crosscheckLiveStartMin,
    'crosscheckLiveEndMin': crosscheckLiveEndMin,
    'crosscheckMeetStartMin': crosscheckMeetStartMin,
    'crosscheckMeetEndMin': crosscheckMeetEndMin,
    'reason': reason,
  };

  factory CrosscheckSlotDiff.fromJson(Map<String, Object?> json) =>
      CrosscheckSlotDiff(
        slotIndex: (json['slotIndex'] as num).toInt(),
        crosscheckName: (json['crosscheckName'] as String? ?? '').trim(),
        crosscheckLiveStartMin: (json['crosscheckLiveStartMin'] as num?)?.toInt(),
        crosscheckLiveEndMin: (json['crosscheckLiveEndMin'] as num?)?.toInt(),
        crosscheckMeetStartMin: (json['crosscheckMeetStartMin'] as num?)?.toInt(),
        crosscheckMeetEndMin: (json['crosscheckMeetEndMin'] as num?)?.toInt(),
        reason: json['reason'] as String? ?? '名称或时间与复核模型存在差异',
      );
}

final class ParsedTtResult {
  const ParsedTtResult({
    required this.title,
    this.occurredOn,
    this.openTime,
    this.startTime,
    this.venue,
    required this.slots,
    required this.primaryModelLabel,
    this.crosscheckModelLabel,
    this.crosscheckDiffs = const {},
    this.crosscheckWarning,
  });

  final String title;
  final String? occurredOn;
  final String? openTime;
  final String? startTime;
  final String? venue;
  final List<LiveEventSlotDraft> slots;
  final String primaryModelLabel;
  final String? crosscheckModelLabel;
  final Map<int, CrosscheckSlotDiff> crosscheckDiffs;
  final String? crosscheckWarning;
}

/// Extracts the first top-level JSON object from an LLM response (handling
/// raw JSON or ```json ... ``` fenced output).
Map<String, Object?> extractJsonObject(String rawText) {
  var cleaned = rawText.trim();
  final fence = RegExp(r'```(?:json)?\s*(\{[\s\S]*\})\s*```').firstMatch(cleaned);
  if (fence != null) {
    cleaned = fence.group(1)!.trim();
  } else {
    final start = cleaned.indexOf('{');
    final end = cleaned.lastIndexOf('}');
    if (start >= 0 && end > start) {
      cleaned = cleaned.substring(start, end + 1);
    }
  }
  final decoded = jsonDecode(cleaned);
  if (decoded is! Map) {
    throw const FormatException('模型返回的不是 JSON 对象');
  }
  return decoded.cast<String, Object?>();
}

/// Parses a structured TT JSON payload into a normalized [ParsedTtResult],
/// including deterministic extended 24h+ rollover (e.g. 00:15 -> 24:15, 04:00 -> 28:00).
ParsedTtResult parseTtJsonPayload(
  Map<String, Object?> json, {
  required String primaryModelLabel,
  String fallbackTitle = '未命名偶活',
}) {
  final rawTitle = _cleanStr(json['title']);
  final occurredOn = _normalizeDate(_cleanStr(json['occurred_on']));
  final openTime = _normalizeSimpleTime(_cleanStr(json['open_time']));
  final startTime = _normalizeSimpleTime(_cleanStr(json['start_time']));
  final venue = _cleanStr(json['venue']);

  final rawSlots = json['slots'];
  final parsedSlots = <LiveEventSlotDraft>[];
  if (rawSlots is List) {
    for (final entry in rawSlots) {
      if (entry is! Map) continue;
      final map = entry.cast<String, Object?>();
      final name = _cleanStr(map['raw_name']) ?? _cleanStr(map['name']);
      if (name == null || name.isEmpty) continue;
      final isInter = _parseBool(map['is_intermission']) || isLikelyInterlude(name);
      parsedSlots.add(
        LiveEventSlotDraft(
          rawName: name,
          kind: isInter
              ? LiveEventSlotKind.interlude
              : LiveEventSlotKind.group,
          liveStartMin: parseExtendedMinutes(
            _normalizeSimpleTime(_cleanStr(map['live_start'])),
          ),
          liveEndMin: parseExtendedMinutes(
            _normalizeSimpleTime(_cleanStr(map['live_end'])),
          ),
          meetStartMin: parseExtendedMinutes(
            _normalizeSimpleTime(_cleanStr(map['meet_start'])),
          ),
          meetEndMin: parseExtendedMinutes(
            _normalizeSimpleTime(_cleanStr(map['meet_end'])),
          ),
        ),
      );
    }
  }

  final normalizedSlots = normalizeOvernightSlots(
    parsedSlots,
    eventStartTime: startTime ?? openTime,
  );

  return ParsedTtResult(
    title: rawTitle ?? fallbackTitle,
    occurredOn: occurredOn,
    openTime: openTime,
    startTime: startTime,
    venue: venue,
    slots: normalizedSlots,
    primaryModelLabel: primaryModelLabel,
  );
}

/// Deterministic extended-clock normalizer:
/// guarantees that overnight events rolling past 00:00 accumulate +24h
/// (24:15, 25:30, 28:00, even multi-day 49:30) and never wrap back to 00:xx,
/// while tolerating out-of-order afternoon grids (e.g. irregular festival posters
/// where a 15:00 center box is emitted after 16:25) by sorting chronologically
/// instead of falsely adding 24h!
List<LiveEventSlotDraft> normalizeOvernightSlots(
  List<LiveEventSlotDraft> slots, {
  String? eventStartTime,
}) {
  if (slots.isEmpty) return const [];
  var cursor = parseExtendedMinutes(eventStartTime) ?? 0;
  var dayOffset = 0;
  final out = <LiveEventSlotDraft>[];

  for (final slot in slots) {
    var ls = slot.liveStartMin;
    var le = slot.liveEndMin;
    var ms = slot.meetStartMin;
    var me = slot.meetEndMin;

    if (ls != null) {
      if (ls < 24 * 60) {
        final prevMod = cursor % (24 * 60);
        // True midnight crossing: previous slot was late evening (>= 20:00)
        // and next slot is early morning (< 10:00).
        if (prevMod >= 20 * 60 && ls < 10 * 60 && ls + dayOffset < cursor) {
          dayOffset += 24 * 60;
        }
        ls += dayOffset;
      }
      if (ls > cursor) cursor = ls;
    }
    if (le != null) {
      if (le < 24 * 60) {
        le += dayOffset;
      }
      final base = ls ?? cursor;
      if (le < base && base % (24 * 60) >= 20 * 60 && (le % (24 * 60)) < 10 * 60) {
        le += 24 * 60;
        dayOffset += 24 * 60;
      } else {
        while (le! < base) {
          le += 24 * 60;
        }
      }
      if (le > cursor) cursor = le;
    }
    if (ms != null) {
      if (ms < 24 * 60) ms += dayOffset;
      final base = ls ?? cursor;
      while (ms! + 60 < base) {
        ms += 24 * 60;
      }
    }
    if (me != null) {
      if (me < 24 * 60) me += dayOffset;
      final base = ms ?? le ?? ls ?? cursor;
      while (me! < base) {
        me += 24 * 60;
      }
    }

    out.add(
      LiveEventSlotDraft(
        id: slot.id,
        rawName: slot.rawName,
        kind: slot.kind,
        groupId: slot.groupId,
        liveStartMin: ls,
        liveEndMin: le,
        meetStartMin: ms,
        meetEndMin: me,
        starred: slot.starred,
      ),
    );
  }

  // Sort chronologically if an irregular grid emitted an afternoon box out of order.
  final indexed = [for (var i = 0; i < out.length; i++) (i, out[i])];
  indexed.sort((a, b) {
    final am = a.$2.liveStartMin ?? a.$2.meetStartMin ?? 1 << 30;
    final bm = b.$2.liveStartMin ?? b.$2.meetStartMin ?? 1 << 30;
    final c = am.compareTo(bm);
    return c != 0 ? c : a.$1.compareTo(b.$1);
  });
  return [for (final item in indexed) item.$2];
}

/// Compares primary (e.g. qwen4-max THINK) vs secondary no-think crosscheck
/// slots and returns ONLY slots where the two models meaningfully disagree.
Map<int, CrosscheckSlotDiff> computeCrosscheckDiffs(
  List<LiveEventSlotDraft> primary,
  List<LiveEventSlotDraft> secondary,
) {
  if (primary.isEmpty || secondary.isEmpty) return const {};
  final diffs = <int, CrosscheckSlotDiff>{};
  final usedSec = <int>{};

  for (var i = 0; i < primary.length; i++) {
    final p = primary[i];

    int? matchIdx;
    if (p.liveStartMin != null) {
      for (var j = 0; j < secondary.length; j++) {
        if (usedSec.contains(j)) continue;
        final s = secondary[j];
        if (s.liveStartMin == p.liveStartMin && s.liveEndMin == p.liveEndMin) {
          matchIdx = j;
          break;
        }
      }
    }
    if (matchIdx == null &&
        primary.length == secondary.length &&
        !usedSec.contains(i)) {
      matchIdx = i;
    }
    if (matchIdx == null) continue;
    usedSec.add(matchIdx);

    final s = secondary[matchIdx];
    final nameDiff = _normForDiff(p.rawName) != _normForDiff(s.rawName);
    final liveDiff =
        p.liveStartMin != s.liveStartMin || p.liveEndMin != s.liveEndMin;
    final meetDiff =
        p.meetStartMin != s.meetStartMin || p.meetEndMin != s.meetEndMin;

    if (nameDiff || liveDiff || meetDiff) {
      final parts = <String>[];
      if (nameDiff) parts.add('团名');
      if (liveDiff) parts.add('Live时间');
      if (meetDiff) parts.add('Meet时间');
      diffs[i] = CrosscheckSlotDiff(
        slotIndex: i,
        crosscheckName: s.rawName,
        crosscheckLiveStartMin: s.liveStartMin,
        crosscheckLiveEndMin: s.liveEndMin,
        crosscheckMeetStartMin: s.meetStartMin,
        crosscheckMeetEndMin: s.meetEndMin,
        reason: '${parts.join('/')}存在分歧',
      );
    }
  }
  return diffs;
}

String _normForDiff(String s) => s
    .trim()
    .toLowerCase()
    .replaceAll(RegExp(r'[\s·・•\-_]+'), '')
    .replaceAll('電', '电')
    .replaceAll('瑠', '琉');

String? _cleanStr(Object? raw) {
  if (raw == null) return null;
  final s = raw.toString().trim();
  if (s.isEmpty || s.toLowerCase() == 'null') return null;
  return s;
}

String? _normalizeDate(String? raw) {
  if (raw == null) return null;
  final m = RegExp(r'(\d{4})[-./年](\d{1,2})[-./月](\d{1,2})').firstMatch(raw);
  if (m == null) return null;
  final y = m.group(1)!;
  final mo = m.group(2)!.padLeft(2, '0');
  final d = m.group(3)!.padLeft(2, '0');
  return '$y-$mo-$d';
}

String? _normalizeSimpleTime(String? raw) {
  if (raw == null) return null;
  final m = RegExp(r'^(\d{1,2})\s*[:：]\s*(\d{2})$').firstMatch(raw.trim());
  if (m == null) return null;
  final h = int.tryParse(m.group(1)!);
  final min = int.tryParse(m.group(2)!);
  if (h == null || min == null || h < 0 || h > 99 || min < 0 || min > 59) {
    return null;
  }
  return '${h.toString().padLeft(2, '0')}:${min.toString().padLeft(2, '0')}';
}

bool _parseBool(Object? raw) {
  if (raw is bool) return raw;
  if (raw is num) return raw != 0;
  if (raw is String) return raw.trim().toLowerCase() == 'true';
  return false;
}
