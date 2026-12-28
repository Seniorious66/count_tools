import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:count_tools/cheki/data/event_store.dart';
import 'package:count_tools/cheki/data/nas_archive_store.dart';
import 'package:count_tools/cheki/data/poster_store.dart';
import 'package:count_tools/cheki/data/vision_llm_client.dart';
import 'package:count_tools/cheki/data/vision_llm_settings.dart';
import 'package:count_tools/cheki/domain/live_event_contract.dart';
import 'package:count_tools/cheki/domain/tt_parse_contract.dart';
import 'package:count_tools/cheki/ui/event_pages.dart';
import 'package:count_tools/cheki/ui/event_settings_cards.dart';
import 'package:count_tools/data/database/data_base.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'storage_migration_test.dart' show legacyFixture;
import 'support/settle_io.dart';

class _FakeMediaPicker extends PosterMediaPicker {
  _FakeMediaPicker(this.image);
  final PickedPosterImage? image;

  @override
  Future<PickedPosterImage?> pickPoster() async => image;
}

class _FakeVisionLlmClient extends VisionLlmClient {
  _FakeVisionLlmClient(this.result);
  final ParsedTtResult result;

  @override
  Future<ParsedTtResult> parseWithOptionalCrosscheck({
    required LlmModelProfile primary,
    LlmModelProfile? crosscheck,
    required Uint8List imageBytes,
    List<String> knownGroupNames = const [],
  }) async => result;
}

void main() {
  late Directory scratch;
  late String dbPath;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    scratch = await Directory.systemTemp.createTemp('cheki-v171-');
    dbPath = '${scratch.path}/user_database.db';
    await legacyFixture(dbPath);
    DatabaseHelper.pathResolver = () async => dbPath;
    SharedPreferences.setMockInitialValues({});
    await DatabaseHelper().database;
  });

  tearDown(() async {
    PaintingBinding.instance.imageCache.clear();
    await DatabaseHelper().close();
    DatabaseHelper.pathResolver = null;
    if (await scratch.exists()) {
      try {
        await scratch.delete(recursive: true);
      } catch (_) {}
    }
  });

  group('v1.7.1 TT JSON parsing & 24h+ overnight normalization', () {
    test('extracts fenced JSON and deterministically rolls midnight to 24h+', () {
      const raw = '''```json
{
  "title": "2026 偶像之夜",
  "occurred_on": "2026.12.31",
  "open_time": "13:30",
  "start_time": "14:00",
  "venue": "上海·新世界树剧场",
  "slots": [
    {"raw_name": "電波TOXIC", "live_start": "23:20", "live_end": "23:40", "is_intermission": false},
    {"raw_name": "跨年SP环节", "live_start": "23:40", "live_end": "00:15", "is_intermission": true},
    {"raw_name": "凌晨12点", "live_start": "00:15", "live_end": "00:40", "is_intermission": false},
    {"raw_name": "SOLAMENTE", "live_start": "03:35", "live_end": "04:00", "is_intermission": false}
  ]
}
```''';

      final parsed = parseTtJsonPayload(
        extractJsonObject(raw),
        primaryModelLabel: 'qwen4-max',
      );
      expect(parsed.title, '2026 偶像之夜');
      expect(parsed.occurredOn, '2026-12-31');
      expect(parsed.openTime, '13:30');
      expect(parsed.startTime, '14:00');
      expect(parsed.slots.length, 4);

      expect(parsed.slots[0].liveStartMin, 23 * 60 + 20);
      expect(parsed.slots[0].liveEndMin, 23 * 60 + 40);
      expect(parsed.slots[1].kind, LiveEventSlotKind.interlude);
      expect(parsed.slots[1].liveStartMin, 23 * 60 + 40);
      expect(parsed.slots[1].liveEndMin, 24 * 60 + 15);
      expect(parsed.slots[2].kind, LiveEventSlotKind.group);
      expect(parsed.slots[2].liveStartMin, 24 * 60 + 15);
      expect(parsed.slots[2].liveEndMin, 24 * 60 + 40);
      expect(parsed.slots[3].liveStartMin, 27 * 60 + 35);
      expect(parsed.slots[3].liveEndMin, 28 * 60);
    });

    test('computeCrosscheckDiffs stays silent on agreement and flags diffs', () {
      final primary = [
        const LiveEventSlotDraft(
          rawName: '電波TOXIC',
          liveStartMin: 15 * 60 + 20,
          liveEndMin: 15 * 60 + 40,
        ),
        const LiveEventSlotDraft(
          rawName: 'YUMEHANABI',
          liveStartMin: 15 * 60 + 40,
          liveEndMin: 16 * 60,
        ),
      ];
      final secondary = [
        const LiveEventSlotDraft(
          rawName: '电波TOXIC',
          liveStartMin: 15 * 60 + 20,
          liveEndMin: 15 * 60 + 40,
        ),
        const LiveEventSlotDraft(
          rawName: 'YUMEHIBIKI',
          liveStartMin: 15 * 60 + 40,
          liveEndMin: 16 * 60,
        ),
      ];

      final diffs = computeCrosscheckDiffs(primary, secondary);
      expect(diffs.length, 1);
      expect(diffs.containsKey(0), isFalse);
      expect(diffs[1]?.crosscheckName, 'YUMEHIBIKI');
    });
  });

  group('v1.7.1 VisionLlmClient parallel crosscheck & catalog injection', () {
    test('runs qwen4-max THINK + alaya no-think in parallel over loopback', () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);
      final receivedRequests = <Map<String, Object?>>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);

      server.listen((req) async {
        final rawBody = await utf8.decodeStream(req);
        final payload = (jsonDecode(rawBody) as Map).cast<String, Object?>();
        receivedRequests.add(payload);
        final model = payload['model'] as String;
        final slot2Name = model == 'qwen4-max' ? 'YUMEHANABI' : 'YUMEHIBIKI';
        final responseJson = {
          'choices': [
            {
              'message': {
                'content': jsonEncode({
                  'title': 'YGG IDOL FES',
                  'occurred_on': '2026-12-26',
                  'open_time': '11:45',
                  'start_time': '12:00',
                  'venue': '新世界树剧场',
                  'slots': [
                    {
                      'raw_name': 'Sparkle',
                      'live_start': '12:00',
                      'live_end': '12:20',
                      'is_intermission': false,
                    },
                    {
                      'raw_name': slot2Name,
                      'live_start': '15:40',
                      'live_end': '16:00',
                      'is_intermission': false,
                    },
                  ],
                }),
              },
            },
          ],
        };
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(responseJson));
        await req.response.close();
      });

      final baseUrl = 'http://127.0.0.1:${server.port}/v1';
      final primary = LlmModelProfile.qwen4MaxPreset().copyWith(
        baseUrl: baseUrl,
        apiKey: 'test-qwen-key',
      );
      final crosscheck = LlmModelProfile.alayaDeepSeekPreset().copyWith(
        baseUrl: baseUrl,
        apiKey: 'test-alaya-key',
      );

      final client = VisionLlmClient();
      final result = await client.parseWithOptionalCrosscheck(
        primary: primary,
        crosscheck: crosscheck,
        imageBytes: Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]),
        knownGroupNames: const ['Sparkle', 'YUMEHIBIKI', 'Astoria'],
      );

      expect(receivedRequests.length, 2);
      final qwenReq = receivedRequests.firstWhere((r) => r['model'] == 'qwen4-max');
      final alayaReq = receivedRequests.firstWhere((r) => r['model'] == 'deepseek-v4.1-flash');
      expect(qwenReq['enable_thinking'], isTrue);
      expect(alayaReq.containsKey('enable_thinking'), isFalse);
      final promptText = jsonEncode(qwenReq['messages']);
      expect(promptText.contains('YUMEHIBIKI'), isTrue);

      expect(result.title, 'YGG IDOL FES');
      expect(result.slots.length, 2);
      expect(result.slots[1].rawName, 'YUMEHANABI');
      expect(result.crosscheckDiffs.length, 1);
      expect(result.crosscheckDiffs[1]?.crosscheckName, 'YUMEHIBIKI');
    });

    test('parses SSE streaming chunks while ignoring reasoning_content', () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) async {
        final rawBody = await utf8.decodeStream(req);
        final payload = (jsonDecode(rawBody) as Map).cast<String, Object?>();
        expect(payload['stream'], isTrue);
        req.response.headers.contentType = ContentType('text', 'event-stream', charset: 'utf-8');
        final fullJson = jsonEncode({
          'title': '2026 偶像之夜',
          'occurred_on': '2026-12-31',
          'venue': '上海·新世界树剧场',
          'slots': [
            {'raw_name': 'Sparkle', 'live_start': '21:00', 'live_end': '21:20'},
            {'raw_name': 'SORAYUME', 'live_start': '00:40', 'live_end': '01:05'},
          ],
        });
        req.response.writeln('data: ${jsonEncode({'choices': [{'delta': {'reasoning_content': '思考过程...'}}]})}\n');
        req.response.writeln('data: ${jsonEncode({'choices': [{'delta': {'content': fullJson.substring(0, 30)}}]})}\n');
        req.response.writeln('data: ${jsonEncode({'choices': [{'delta': {'content': fullJson.substring(30)}}]})}\n');
        req.response.writeln('data: [DONE]\n');
        await req.response.close();
      });

      final profile = LlmModelProfile.qwen4MaxPreset().copyWith(
        baseUrl: 'http://127.0.0.1:${server.port}/v1',
        apiKey: 'k-sse',
      );
      final res = await VisionLlmClient().parseWithProfile(
        profile: profile,
        imageBytes: Uint8List.fromList([1, 2, 3]),
      );
      expect(res.title, '2026 偶像之夜');
      expect(res.slots.length, 2);
      expect(res.slots[1].liveStartMin, 24 * 60 + 40);
      expect(res.slots[1].liveEndMin, 25 * 60 + 5);
    });
  });

  group('v1.7.1 LAN-only NAS WebDAV archive & on-demand fetch', () {
    test('uploads unarchived originals, frees local copy on immediate policy, fetches back', () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);
      final eventStore = LiveEventStore(() => DatabaseHelper().database);
      final posterStore = PosterStore(rootDir: scratch);

      final savedEv = await eventStore.saveEvent(
        const LiveEventDraft(title: 'LAN Archive Live', occurredOn: '2026-12-26'),
      );
      final origBytes = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
      final thumbBytes = Uint8List.fromList([9, 8, 7]);
      final paths = await posterStore.savePosterBytes(
        eventId: savedEv.id,
        originalBytes: origBytes,
        thumbBytes: thumbBytes,
      );
      await eventStore.saveEvent(
        LiveEventDraft(
          title: savedEv.title,
          occurredOn: savedEv.occurredOn,
          posterThumbPath: paths.thumbRel,
          posterOriginalPath: paths.originalRel,
        ),
        eventId: savedEv.id,
        autoCreateGroups: false,
        action: 'update',
      );

      final storedFiles = <String, Uint8List>{};
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) async {
        final auth = req.headers.value(HttpHeaders.authorizationHeader);
        if (auth == null || !auth.startsWith('Basic ')) {
          req.response.statusCode = 401;
          await req.response.close();
          return;
        }
        final path = req.uri.path;
        if (req.method == 'PROPFIND') {
          req.response.statusCode = 207;
        } else if (req.method == 'MKCOL') {
          req.response.statusCode = 201;
        } else if (req.method == 'PUT') {
          final bytes = <int>[];
          await for (final chunk in req) {
            bytes.addAll(chunk);
          }
          storedFiles[path] = Uint8List.fromList(bytes);
          req.response.statusCode = 201;
        } else if (req.method == 'GET') {
          final found = storedFiles[path];
          if (found == null) {
            req.response.statusCode = 404;
          } else {
            req.response.statusCode = 200;
            req.response.add(found);
          }
        } else {
          req.response.statusCode = 405;
        }
        await req.response.close();
      });

      final cfg = NasArchiveConfig(
        enabled: true,
        baseUrl: 'http://127.0.0.1:${server.port}',
        username: 'cheki-posters',
        password: 'secret-test-password',
        retentionPolicy: NasRetentionPolicy.immediate,
        weeklyTuesdayEnabled: true,
      );

      final nas = NasArchiveStore();
      final probe = await nas.testConnection(cfg);
      expect(probe.ok, isTrue);

      final run = await nas.archiveNow(
        eventStore: eventStore,
        posterStore: posterStore,
        configOverride: cfg,
      );
      expect(run.reachable, isTrue);
      expect(run.uploaded, 1);
      expect(run.pruned, 1);
      expect(run.failed, 0);

      final updated = (await eventStore.getEvent(savedEv.id))!;
      expect(updated.posterOriginalPath, isNull);
      expect(updated.posterArchivedAt, isNotNull);
      expect(updated.posterRemoteRef, startsWith('/2026/'));
      expect(posterStore.resolveRelative(paths.originalRel)!.existsSync(), isFalse);
      expect(posterStore.resolveRelative(paths.thumbRel)!.existsSync(), isTrue);

      final fetched = await nas.fetchOriginalFromNas(updated, configOverride: cfg);
      expect(fetched, origBytes);
    });
  });

  group('v1.7.1 UI: single-row 3-chip filter, TT upload & crosscheck adopt', () {
    testWidgets('LiveEventListPage shows only 3 filters on 1 row and hides 仅感兴趣', (
      tester,
    ) async {
      final store = LiveEventStore(() => DatabaseHelper().database);
      final posterStore = PosterStore(rootDir: scratch);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LiveEventListPage(
              store: store,
              posterStoreLoader: () async => posterStore,
            ),
          ),
        ),
      );
      await settleIo(tester);

      expect(find.byKey(const ValueKey('event-filter-row')), findsOneWidget);
      expect(find.byKey(const ValueKey('event-filter-all')), findsOneWidget);
      expect(find.byKey(const ValueKey('event-filter-attended')), findsOneWidget);
      expect(find.byKey(const ValueKey('event-filter-bought')), findsOneWidget);
      expect(find.text('仅感兴趣'), findsNothing);
      expect(find.byKey(const ValueKey('event-upload-tt-button')), findsOneWidget);
    });

    testWidgets('Settings pages render AI model & LAN NAS cards cleanly', (
      tester,
    ) async {
      final store = LiveEventStore(() => DatabaseHelper().database);
      final posterStore = PosterStore(rootDir: scratch);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                const VisionLlmSettingsCard(),
                NasArchiveSettingsCard(
                  eventStore: store,
                  posterStoreLoader: () async => posterStore,
                ),
              ],
            ),
          ),
        ),
      );
      await settleIo(tester);

      expect(find.text('AI 识图模型设置'), findsOneWidget);
      expect(find.text('局域网 NAS 原图归档'), findsOneWidget);
      expect(find.textContaining('每周二凌晨自动归档'), findsOneWidget);
    });

    testWidgets('TT upload direct auto-save with crosscheck diff adoption', (
      tester,
    ) async {
      final store = LiveEventStore(() => DatabaseHelper().database);
      final posterStore = PosterStore(rootDir: scratch);

      final settingsStore = VisionLlmSettingsStore();
      await tester.runAsync(
        () => settingsStore.save(
          VisionLlmConfig(
            profiles: [
              LlmModelProfile.qwen4MaxPreset().copyWith(apiKey: 'k1'),
              LlmModelProfile.alayaDeepSeekPreset().copyWith(apiKey: 'k2'),
            ],
            primaryProfileId: 'preset_qwen4_max',
            crosscheckEnabled: true,
            crosscheckProfileId: 'preset_alaya_deepseek',
          ),
        ),
      );

      final fakeClient = _FakeVisionLlmClient(
        const ParsedTtResult(
          title: '测试TT场次',
          occurredOn: '2026-12-26',
          venue: '新世界树剧场',
          primaryModelLabel: 'qwen4-max',
          crosscheckModelLabel: 'deepseek-v4.1-flash',
          slots: [
            LiveEventSlotDraft(
              rawName: 'YUMEHANABI',
              liveStartMin: 15 * 60 + 40,
              liveEndMin: 16 * 60,
            ),
          ],
          crosscheckDiffs: {
            0: CrosscheckSlotDiff(
              slotIndex: 0,
              crosscheckName: 'YUMEHIBIKI',
              crosscheckLiveStartMin: 15 * 60 + 40,
              crosscheckLiveEndMin: 16 * 60,
              reason: '团名存在分歧',
            ),
          },
        ),
      );

      final validPng = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
      );
      final fakeImg = PickedPosterImage(
        originalBytes: validPng,
        thumbBytes: validPng,
        width: 1,
        height: 1,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LiveEventListPage(
              store: store,
              posterStoreLoader: () async => posterStore,
              mediaPicker: _FakeMediaPicker(fakeImg),
              llmClient: fakeClient,
              llmSettingsStore: settingsStore,
            ),
          ),
        ),
      );
      await settleIo(tester);

      await tester.tap(find.byKey(const ValueKey('event-upload-tt-button')));
      await settleIo(
        tester,
        until: () => find.text('测试TT场次').evaluate().isNotEmpty,
      );

      expect(find.text('测试TT场次'), findsWidgets);
      expect(find.text('YUMEHANABI'), findsOneWidget);
      expect(find.text('复核有异'), findsOneWidget);

      await tester.tap(find.text('YUMEHANABI'));
      await settleIo(
        tester,
        until: () =>
            find.byKey(const ValueKey('slot-adopt-crosscheck')).evaluate().isNotEmpty,
      );
      await tester.tap(find.byKey(const ValueKey('slot-adopt-crosscheck')));
      await tester.pump();
      await tester.tap(find.text('保存'));
      await settleIo(
        tester,
        until: () => find.text('YUMEHIBIKI').evaluate().isNotEmpty,
      );

      expect(find.text('YUMEHIBIKI'), findsOneWidget);
      expect(find.text('复核有异'), findsNothing);
    });
  });
}
