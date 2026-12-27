import 'dart:io';
import 'dart:typed_data';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../data/database/data_base.dart';
import 'event_store.dart';

enum PosterRetentionPolicy {
  days30('days_30', '30 天后清理原图', 30),
  days90('days_90', '90 天后清理原图', 90),
  days180('days_180', '180 天后清理原图', 180),
  never('never', '永不自动清理', null);

  const PosterRetentionPolicy(this.key, this.label, this.days);
  final String key;
  final String label;
  final int? days;

  static PosterRetentionPolicy fromKey(String? raw) => values.firstWhere(
    (p) => p.key == raw,
    orElse: () => PosterRetentionPolicy.days90,
  );
}

final class PosterStorageSummary {
  const PosterStorageSummary({
    required this.thumbCount,
    required this.thumbBytes,
    required this.originalCount,
    required this.originalBytes,
  });

  final int thumbCount;
  final int thumbBytes;
  final int originalCount;
  final int originalBytes;

  String get originalSizeLabel => _formatBytes(originalBytes);
  String get thumbSizeLabel => _formatBytes(thumbBytes);

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
}

/// Two-tier local poster storage under `app_flutter/event_posters/`:
/// - `thumbs/<eventId>.jpg`: lightweight thumbnails retained for instant lists
/// - `originals/<eventId>.jpg`: full/compressed originals eligible for scheduled
///   or manual cleanup (and NAS WebDAV archive offloading in v1.7.1).
class PosterStore {
  PosterStore({required this.rootDir, DateTime Function()? clock})
    : clock = clock ?? DateTime.now;

  static const retentionPrefKey = 'cheki_poster_retention_policy';
  static const thumbsRelDir = 'event_posters/thumbs';
  static const originalsRelDir = 'event_posters/originals';

  final Directory rootDir;
  final DateTime Function() clock;

  static Future<PosterStore> app({DateTime Function()? clock}) async {
    final dir = DatabaseHelper.pathResolver == null
        ? await getApplicationDocumentsDirectory()
        : File(await DatabaseHelper.pathResolver!()).parent;
    return PosterStore(rootDir: dir, clock: clock);
  }

  Directory get thumbsDir => Directory(p.join(rootDir.path, thumbsRelDir));
  Directory get originalsDir =>
      Directory(p.join(rootDir.path, originalsRelDir));

  File? resolveRelative(String? relativePath) {
    if (relativePath == null || relativePath.trim().isEmpty) return null;
    if (relativePath.contains('..') ||
        relativePath.startsWith('/') ||
        relativePath.contains('\\')) {
      return null;
    }
    return File(p.join(rootDir.path, relativePath));
  }

  Future<({String thumbRel, String originalRel})> savePosterBytes({
    required String eventId,
    required Uint8List originalBytes,
    Uint8List? thumbBytes,
  }) async {
    await thumbsDir.create(recursive: true);
    await originalsDir.create(recursive: true);
    final safeId = eventId.replaceAll(RegExp(r'[^A-Za-z0-9_\-]'), '_');
    final thumbRel = '$thumbsRelDir/$safeId.jpg';
    final originalRel = '$originalsRelDir/$safeId.jpg';
    await File(p.join(rootDir.path, originalRel)).writeAsBytes(originalBytes);
    await File(
      p.join(rootDir.path, thumbRel),
    ).writeAsBytes(thumbBytes ?? originalBytes);
    return (thumbRel: thumbRel, originalRel: originalRel);
  }

  Future<void> deleteEventPosters(
    String? thumbRel,
    String? originalRel,
  ) async {
    for (final rel in [thumbRel, originalRel]) {
      final f = resolveRelative(rel);
      if (f != null && await f.exists()) {
        await f.delete();
      }
    }
  }

  /// Reads retention policy without mutating SharedPreferences on cold start.
  Future<PosterRetentionPolicy> readRetentionPolicy() async {
    final prefs = await SharedPreferences.getInstance();
    return PosterRetentionPolicy.fromKey(prefs.getString(retentionPrefKey));
  }

  Future<void> writeRetentionPolicy(PosterRetentionPolicy policy) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(retentionPrefKey, policy.key);
  }

  Future<PosterStorageSummary> summary() async {
    var tc = 0, tb = 0, oc = 0, ob = 0;
    if (await thumbsDir.exists()) {
      await for (final e in thumbsDir.list()) {
        if (e is File) {
          tc++;
          tb += await e.length();
        }
      }
    }
    if (await originalsDir.exists()) {
      await for (final e in originalsDir.list()) {
        if (e is File) {
          oc++;
          ob += await e.length();
        }
      }
    }
    return PosterStorageSummary(
      thumbCount: tc,
      thumbBytes: tb,
      originalCount: oc,
      originalBytes: ob,
    );
  }

  /// Removes expired local original posters while preserving thumbnails,
  /// timetable data, and optional NAS remote archive references.
  Future<int> purgeExpiredOriginals(
    LiveEventStore eventStore, {
    PosterRetentionPolicy? policy,
    bool onlyIfArchived = false,
  }) async {
    final effective = policy ?? await readRetentionPolicy();
    final keepDays = effective.days;
    if (keepDays == null) return 0;
    final cutoff = clock().subtract(Duration(days: keepDays));
    final events = await eventStore.listEvents();
    var removed = 0;
    for (final ev in events) {
      if (ev.posterOriginalPath == null) continue;
      if (onlyIfArchived && ev.posterArchivedAt == null) continue;
      final file = resolveRelative(ev.posterOriginalPath);
      if (file == null || !await file.exists()) {
        await eventStore.clearOriginalPosterPath(ev.id);
        continue;
      }
      final stamp = DateTime.tryParse(ev.updatedAt) ?? await file.lastModified();
      if (stamp.isBefore(cutoff)) {
        await file.delete();
        await eventStore.clearOriginalPosterPath(ev.id);
        removed++;
      }
    }
    return removed;
  }

  /// Manually purges all local original posters to free space immediately.
  Future<int> purgeAllOriginals(LiveEventStore eventStore) async {
    final events = await eventStore.listEvents();
    var removed = 0;
    for (final ev in events) {
      if (ev.posterOriginalPath == null) continue;
      final file = resolveRelative(ev.posterOriginalPath);
      if (file != null && await file.exists()) {
        await file.delete();
        removed++;
      }
      await eventStore.clearOriginalPosterPath(ev.id);
    }
    if (await originalsDir.exists()) {
      await for (final e in originalsDir.list()) {
        if (e is File) {
          await e.delete();
          removed++;
        }
      }
    }
    return removed;
  }
}
