import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meshimage_mobile/screens/server_setup_screen.dart';
import 'package:meshimage_mobile/services/api_client.dart';
import 'package:meshimage_mobile/services/app_logger.dart';
import 'package:meshimage_mobile/services/backup_sync_service.dart';
import 'package:meshimage_mobile/services/hot_update.dart';
import 'package:meshimage_mobile/services/media_cache.dart';
import 'package:meshimage_mobile/services/media_metadata.dart';
import 'package:meshimage_mobile/services/oidc_service.dart';
import 'package:meshimage_mobile/services/transfer_manager.dart';
import 'package:meshimage_mobile/services/video_thumb_service.dart';
import 'package:meshimage_mobile/theme/ios_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('normalizeServerUrl adds http scheme and :8080 when omitted', () {
    expect(normalizeServerUrl('192.168.1.100'), 'http://192.168.1.100:8080');
    expect(normalizeServerUrl('http://10.0.0.2:9000/'), 'http://10.0.0.2:9000');
    expect(normalizeServerUrl('https://img.example.com/'), 'https://img.example.com');
  });
  test('MeshImageApiClient login, syncAlbums, and uploadBytesAndCommit with dedup', () async {
    final mock = MockClient((req) async {
      if (req.url.path == '/app/v1/auth/login') {
        return http.Response(jsonEncode({'token': 'jwt-123'}), 200);
      }
      if (req.url.path == '/app/v1/albums/sync') {
        return http.Response(
          jsonEncode({
            'assets': [
              {'id': 7, 'original_filename': 'ios.heic', 'storage_tier': 'ARCHIVE', 'restore_status': 'NONE'}
            ]
          }),
          200,
        );
      }
      if (req.url.path == '/app/v1/backup/batch-check') {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(jsonEncode({'existing': body['hashes']}), 200);
      }
      if (req.url.path == '/app/v1/backup/commit') {
        return http.Response(jsonEncode({'id': 8}), 201);
      }
      return http.Response('not found', 404);
    });

    final api = MeshImageApiClient(baseUrl: 'http://127.0.0.1:8080', client: mock);
    final loginRes = await api.login(username: 'ios-user');
    expect(loginRes.token, 'jwt-123');
    expect(api.mediaUrl(7, variant: 'thumb_sm'), 'http://127.0.0.1:8080/media/v1/assets/7/thumb_sm?token=jwt-123');

    final assets = await api.syncAlbums(userId: 1);
    expect(assets.length, 1);
    expect(assets.first.isArchivePendingRestore, true);

    await api.uploadBytesAndCommit(
      userId: 1,
      filename: 'test.jpg',
      bytes: Uint8List.fromList([1, 2, 3]),
    );
  });

  test('HotUpdateService caches hot_update_manifest and detects APK update', () async {
    SharedPreferences.setMockInitialValues({});
    final mock = MockClient((req) async {
      return http.Response(
        jsonEncode({
          'latest_version': '1.0.2+abc',
          'build_time': '2026-11-30 16:00:00',
          'has_update': true,
          'download_url': 'https://github.com/liyuliang/meshimage/releases/latest/download/meshimage-android.apk',
          'release_page_url': 'https://github.com/liyuliang/meshimage/releases/latest',
          'hot_update_manifest': {
            'config_version': 5,
            'announcement': 'Hotfix active',
            'gallery_page_size': 90,
          },
        }),
        200,
      );
    });
    final svc = HotUpdateService(baseUrl: 'http://127.0.0.1:8080', client: mock);
    final res = await svc.checkAndApply(currentVersion: '1.0.0');
    expect(res.hasApkUpdate, true);
    expect(res.hotConfig.configVersion, 5);
    final cached = await svc.loadCachedHotConfig();
    expect(cached.galleryPageSize, 90);
  });

  test('OidcService generates PKCE S256 pair and builds Logto auth URL', () {
    final pkce = OidcService.generatePkcePair();
    expect(pkce.verifier.length >= 43, true);
    expect(pkce.challenge.contains('='), false);
    final url = OidcService.buildAuthUrl(
      endpoint: 'https://iam.kutu.ltd/',
      appId: 'app-123',
      codeChallenge: pkce.challenge,
    );
    expect(url.toString(), contains('https://iam.kutu.ltd/oidc/auth?'));
    expect(url.queryParameters['redirect_uri'], OidcService.redirectUri);
    expect(url.queryParameters['code_challenge_method'], 'S256');
  });

  test('IOSTheme toggles light/dark theme and bilingual locale with persistence', () async {
    SharedPreferences.setMockInitialValues({});
    await IOSTheme.loadPreferences();
    expect(IOSTheme.isDark, true);
    expect(IOSTheme.isEn, false);
    expect(IOSTheme.tr('设置', 'Settings'), '设置');

    await IOSTheme.toggleDarkMode();
    await IOSTheme.toggleLanguage();
    expect(IOSTheme.isDark, false);
    expect(IOSTheme.isEn, true);
    expect(IOSTheme.tr('设置', 'Settings'), 'Settings');

    IOSTheme.darkMode.value = true;
    IOSTheme.isEnglish.value = false;
    await IOSTheme.loadPreferences();
    expect(IOSTheme.isDark, false);
    expect(IOSTheme.isEn, true);
  });

  test('MediaCacheService persists images to disk, serves from disk, and clears files', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final tmpDir = await Directory.systemTemp.createTemp('meshimage_cache_test_');
    try {
      var httpCalls = 0;
      final mock = MockClient((req) async {
        httpCalls++;
        return http.Response.bytes([137, 80, 78, 71, 13, 10, 26, 10], 200, headers: {'content-type': 'image/png'});
      });

      final cache = MediaCacheService(cacheDir: tmpDir, client: mock);
      final bytes1 = await cache.getOrFetch('asset_1_thumb_sm', 'http://127.0.0.1:8080/media/v1/assets/1/thumb_sm?token=abc');
      expect(bytes1?.length, 8);
      expect(httpCalls, 1);

      final st1 = await cache.stats();
      expect(st1.fileCount, 1);
      expect(st1.totalBytes, 8);

      // Fresh cache instance reading from the same disk directory must hit disk without calling HTTP.
      final cache2 = MediaCacheService(cacheDir: tmpDir, client: mock);
      final bytes2 = await cache2.getOrFetch('asset_1_thumb_sm', 'http://127.0.0.1:8080/media/v1/assets/1/thumb_sm?token=xyz');
      expect(bytes2?.length, 8);
      expect(httpCalls, 1);

      final freed = await cache2.clearCache();
      expect(freed, 8);
      final st2 = await cache2.stats();
      expect(st2.fileCount, 0);
      expect(st2.totalBytes, 0);
    } finally {
      if (tmpDir.existsSync()) {
        await tmpDir.delete(recursive: true);
      }
    }
  });

  test('MeshImageApiClient supports presigned direct_upload without Bearer token to OSS', () async {
    var directPutAuthHeader = '';
    var committedStorageNodeId = '';
    final mock = MockClient((req) async {
      if (req.url.path == '/app/v1/backup/batch-check') {
        return http.Response(jsonEncode({'existing': []}), 200);
      }
      if (req.url.path == '/app/v1/backup/upload-init') {
        return http.Response(
          jsonEncode({
            'direct_upload': true,
            'upload_url': 'https://oss.example.com/presigned-key?Signature=abc',
            'upload_headers': {'Content-Type': 'image/jpeg'},
            'target_node_id': 'oss-meshimage',
          }),
          200,
        );
      }
      if (req.url.host == 'oss.example.com') {
        directPutAuthHeader = req.headers['Authorization'] ?? '';
        return http.Response('', 200);
      }
      if (req.url.path == '/app/v1/backup/commit') {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        committedStorageNodeId = (body['storage_node_id'] ?? '') as String;
        return http.Response(jsonEncode({'id': 9}), 201);
      }
      return http.Response('not found', 404);
    });

    final api = MeshImageApiClient(baseUrl: 'http://127.0.0.1:8080', token: 'jwt-abc', client: mock);
    await api.uploadBytesAndCommit(userId: 1, filename: 'direct.jpg', bytes: Uint8List.fromList([1, 2, 3, 4]));
    expect(directPutAuthHeader, '');
    expect(committedStorageNodeId, 'oss-meshimage');
  });

  test('MeshImageApiClient supports getMe, updateAsset and deleteAssets CRUD', () async {
    String? patchFilename;
    List<dynamic>? deletedIds;
    final mock = MockClient((req) async {
      if (req.url.path == '/app/v1/auth/me' && req.method == 'GET') {
        return http.Response(
          jsonEncode({
            'id': 7,
            'username': 'alice',
            'email': 'alice@example.com',
            'role': 'user',
            'tier': 'pro',
            'last_login_region': 'cn-east',
            'quota_bytes': 5368709120,
            'used_bytes': 1073741824,
          }),
          200,
        );
      }
      if (req.url.path == '/app/v1/assets/12' && req.method == 'PATCH') {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        patchFilename = body['original_filename'] as String?;
        return http.Response(
          jsonEncode({
            'id': 12,
            'original_filename': patchFilename,
            'media_type': 'photo',
            'storage_tier': 'STANDARD',
            'restore_status': 'NONE',
            'size_bytes': 2048,
            'is_screenshot': false,
            'paired_video_hash': '',
            'captured_at': '2026-12-01T10:00:00Z',
          }),
          200,
        );
      }
      if (req.url.path == '/app/v1/assets/batch-delete' && req.method == 'POST') {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        deletedIds = body['asset_ids'] as List<dynamic>?;
        return http.Response(jsonEncode({'deleted': 1}), 200);
      }
      return http.Response('not found', 404);
    });

    final api = MeshImageApiClient(baseUrl: 'http://127.0.0.1:8080', token: 'jwt-abc', client: mock);
    final me = await api.getMe();
    expect(me.username, 'alice');
    expect(me.tier, 'pro');
    expect(me.quotaBytes, 5368709120);
    expect(me.usedBytes, 1073741824);
    expect(me.freeBytes, 4294967296);

    final updated = await api.updateAsset(assetId: 12, actorId: 7, originalFilename: 'renamed.jpg');
    expect(patchFilename, 'renamed.jpg');
    expect(updated.originalFilename, 'renamed.jpg');
    expect(updated.displayTime.year, 2026);

    await api.deleteAssets(actorId: 7, assetIds: [12]);
    expect(deletedIds, [12]);
  });

  test('extractMediaCreationTime parses JPEG EXIF DateTimeOriginal and MP4 mvhd creation_time', () async {
    // 1. Synthetic JPEG with Big-Endian TIFF ExifIFD DateTimeOriginal = 2022:07:15 09:30:45
    final tiff = BytesBuilder()
      ..add([0x4D, 0x4D, 0x00, 0x2A, 0x00, 0x00, 0x00, 0x08]) // MM 42 offset=8
      ..add([0x00, 0x01]) // IFD0 count=1
      ..add([0x87, 0x69, 0x00, 0x04, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 26]) // ExifIFD @ 26
      ..add([0x00, 0x00, 0x00, 0x00])
      ..add([0x00, 0x01]) // ExifIFD count=1
      ..add([0x90, 0x03, 0x00, 0x02, 0x00, 0x00, 0x00, 20, 0x00, 0x00, 0x00, 44]) // DateTimeOriginal @ 44
      ..add([0x00, 0x00, 0x00, 0x00])
      ..add(ascii.encode('2022:07:15 09:30:45\x00'));
    final tiffBytes = tiff.toBytes();
    final app1Len = 2 + 6 + tiffBytes.length;
    final jpeg = BytesBuilder()
      ..add([0xFF, 0xD8, 0xFF, 0xE1, (app1Len >> 8) & 0xFF, app1Len & 0xFF])
      ..add(ascii.encode('Exif'))
      ..add([0x00, 0x00])
      ..add(tiffBytes)
      ..add([0xFF, 0xD9]);
    final jpegBytes = jpeg.toBytes();
    final exifDt = extractMediaCreationTime(jpegBytes, mediaType: 'photo');
    expect(exifDt, isNotNull);
    final exifLocal = exifDt!.toLocal();
    expect(exifLocal.year, 2022);
    expect(exifLocal.month, 7);
    expect(exifLocal.day, 15);
    expect(exifLocal.hour, 9);
    expect(exifLocal.minute, 30);

    // 2. Synthetic MP4 with moov/mvhd creation_time = 2021-03-10T12:00:00Z
    final targetMp4 = DateTime.utc(2021, 3, 10, 12, 0, 0);
    final mp4Secs = targetMp4.difference(DateTime.utc(1904, 1, 1)).inSeconds;
    final mp4 = BytesBuilder()
      ..add([0x00, 0x00, 0x00, 12])
      ..add(ascii.encode('ftyp'))
      ..add(ascii.encode('isom'))
      ..add([0x00, 0x00, 0x00, 28])
      ..add(ascii.encode('moov'))
      ..add([0x00, 0x00, 0x00, 20])
      ..add(ascii.encode('mvhd'))
      ..add([0x00, 0x00, 0x00, 0x00])
      ..add([(mp4Secs >> 24) & 0xFF, (mp4Secs >> 16) & 0xFF, (mp4Secs >> 8) & 0xFF, mp4Secs & 0xFF])
      ..add([0x00, 0x00, 0x00, 0x00]);
    final mp4Dt = extractMediaCreationTime(mp4.toBytes(), mediaType: 'video');
    expect(mp4Dt, targetMp4);

    // 3. uploadBytesAndCommit auto-attaches captured_at from EXIF bytes and displayTime prefers captured_at
    String? committedCapturedAt;
    final mock = MockClient((req) async {
      if (req.url.path == '/app/v1/backup/batch-check') {
        return http.Response(jsonEncode({'existing': []}), 200);
      }
      if (req.url.path == '/app/v1/backup/upload-init') {
        return http.Response(jsonEncode({'direct_upload': false, 'upload_path': '/api/v1/objects'}), 200);
      }
      if (req.url.path == '/api/v1/objects' && req.method == 'PUT') {
        return http.Response('', 201);
      }
      if (req.url.path == '/app/v1/backup/commit') {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        committedCapturedAt = body['captured_at'] as String?;
        return http.Response(jsonEncode({'id': 21}), 201);
      }
      return http.Response('not found', 404);
    });
    final api = MeshImageApiClient(baseUrl: 'http://127.0.0.1:8080', token: 'jwt-abc', client: mock);
    await api.uploadBytesAndCommit(userId: 1, filename: 'old_photo.jpg', bytes: jpegBytes);
    expect(committedCapturedAt, isNotNull);
    expect(DateTime.parse(committedCapturedAt!).toLocal().year, 2022);

    final asset = MediaAsset.fromJson({
      'id': 21,
      'original_filename': 'old_photo.jpg',
      'media_type': 'photo',
      'mime_type': 'image/jpeg',
      'width': 4032,
      'height': 3024,
      'duration_ms': 0,
      'primary_object_hash': 'abc123def456',
      'device_id': 'Pixel-9',
      'captured_at': '2021-03-10T12:00:00Z',
      'uploaded_at': '2026-12-02T00:00:00Z',
    });
    expect(asset.hasCapturedTime, isTrue);
    expect(asset.displayTime.toUtc().year, 2021);
    expect(asset.displayTime.toUtc().month, 3);
    expect(asset.mimeType, 'image/jpeg');
    expect(asset.width, 4032);
    expect(asset.height, 3024);
    expect(asset.primaryObjectHash, 'abc123def456');
    expect(asset.deviceId, 'Pixel-9');
  });

  test('extractFullMediaMetadata parses PNG resolution, JPEG GPS location & smart 8 categories', () async {
    // 1. Minimal valid PNG header with 1920x1080 IHDR dimensions
    final png = Uint8List.fromList([
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // signature
      0x00, 0x00, 0x00, 0x0D, // IHDR length
      0x49, 0x48, 0x44, 0x52, // 'IHDR'
      0x00, 0x00, 0x07, 0x80, // width = 1920
      0x00, 0x00, 0x04, 0x38, // height = 1080
      0x08, 0x02, 0x00, 0x00, 0x00,
    ]);
    final pngMeta = extractFullMediaMetadata(png, filename: 'receipt_scan.png');
    expect(pngMeta.format, 'PNG');
    expect(pngMeta.mimeType, 'image/png');
    expect(pngMeta.width, 1920);
    expect(pngMeta.height, 1080);
    expect(pngMeta.albumGroup, 'document');

    // 2. Smart album category matching across all 8 MyPhoto groups
    final locAsset = MediaAsset.fromJson({
      'id': 1,
      'original_filename': 'IMG_1.JPG',
      'media_type': 'photo',
      'album_group': 'selfie',
      'location': '上海市',
      'exif_json': jsonEncode({'latitude': 31.2304, 'longitude': 121.4737}),
    });
    expect(locAsset.matchesAlbumCategory('location'), isTrue);
    expect(locAsset.hasCoordinates, isTrue);
    expect(locAsset.displayCoordinates, contains('31.230400, 121.473700'));
    expect(
      MediaAsset.fromJson({
        'id': 2,
        'original_filename': 'passport_scan.jpg',
        'media_type': 'photo',
        'album_group': 'idcard',
      }).matchesAlbumCategory('idcard'),
      isTrue,
    );
  });

  test('TransferManager supports resumable chunked upload skipping uploaded chunks & Range download', () async {
    SharedPreferences.setMockInitialValues({});
    final tmpDl = await Directory.systemTemp.createTemp('meshimage_dl_test_');
    final uploadedChunkIndexes = <int>[];
    var sawRangeHeader = '';
    final fullPayload = Uint8List.fromList(List.generate(12, (i) => i + 65)); // ABCDEFGHIJKL

    final mock = MockClient((req) async {
      if (req.url.path == '/app/v1/backup/batch-check') {
        return http.Response(jsonEncode({'existing': []}), 200);
      }
      if (req.url.path == '/app/v1/backup/upload-init') {
        return http.Response(jsonEncode({'direct_upload': false, 'upload_path': '/api/v1/objects'}), 200);
      }
      if (req.url.path == '/app/v1/backup/chunks/init') {
        // Simulate chunk 0 already uploaded on server so resume skips chunk 0
        return http.Response(
          jsonEncode({'upload_id': 'u-chunk-1', 'chunk_size': 6, 'total_chunks': 2, 'uploaded_chunks': [0]}),
          200,
        );
      }
      if (req.url.path.startsWith('/app/v1/backup/chunks/u-chunk-1/') && req.method == 'PUT') {
        final idx = int.parse(req.url.pathSegments.last);
        uploadedChunkIndexes.add(idx);
        return http.Response(jsonEncode({'index': idx}), 200);
      }
      if (req.url.path == '/app/v1/backup/chunks/u-chunk-1/complete') {
        return http.Response(jsonEncode({'hash': 'ok'}), 201);
      }
      if (req.url.path == '/app/v1/backup/commit') {
        return http.Response(jsonEncode({'id': 99}), 201);
      }
      if (req.url.path == '/media/v1/assets/99/original') {
        sawRangeHeader = req.headers['Range'] ?? '';
        if (sawRangeHeader == 'bytes=4-') {
          return http.Response.bytes(fullPayload.sublist(4), 206);
        }
        return http.Response.bytes(fullPayload, 200);
      }
      return http.Response('not found', 404);
    });

    final api = MeshImageApiClient(baseUrl: 'http://127.0.0.1:8080', token: 'jwt-abc', client: mock);
    final mgr = TransferManager.createForTest(downloadDir: tmpDl);

    // Chunked upload skipping already-uploaded chunk 0
    final upTask = await mgr.enqueueUpload(
      api: api,
      userId: 1,
      filename: 'resumable.jpg',
      bytes: fullPayload,
      chunkSize: 6,
      autoStart: false,
    );
    await mgr.resumeTask(upTask.id, api);
    expect(upTask.status, TransferStatus.completed);
    expect(uploadedChunkIndexes, [1]);

    // Resumable download with pre-existing .part file of 4 bytes -> sends Range: bytes=4-
    final partFile = File('${tmpDl.path}/resumable_dl.jpg.part');
    await partFile.writeAsBytes(fullPayload.sublist(0, 4));
    final asset = MediaAsset.fromJson({'id': 99, 'original_filename': 'resumable_dl.jpg', 'media_type': 'photo', 'size_bytes': 12});
    final dlTask = await mgr.enqueueDownload(api: api, asset: asset, autoStart: false);
    await mgr.resumeTask(dlTask.id, api);
    expect(sawRangeHeader, 'bytes=4-');
    expect(dlTask.status, TransferStatus.completed);
    expect(await File('${tmpDl.path}/resumable_dl.jpg').readAsBytes(), fullPayload);

    await tmpDl.delete(recursive: true);
  });

  test('MeshImageApiClient.getSimilarGroups parses duplicate cluster groups', () async {
    final mock = MockClient((req) async {
      if (req.url.path == '/app/v1/albums/similar-groups') {
        return http.Response(
          jsonEncode({
            'groups': [
              {
                'recommended_keep_id': 102,
                'assets': [
                  {'id': 101, 'original_filename': 'burst1.jpg', 'media_type': 'photo', 'size_bytes': 1000},
                  {'id': 102, 'original_filename': 'burst2.jpg', 'media_type': 'photo', 'size_bytes': 4000},
                ],
              }
            ],
          }),
          200,
        );
      }
      return http.Response('not found', 404);
    });
    final api = MeshImageApiClient(baseUrl: 'http://127.0.0.1:8080', token: 'jwt-abc', client: mock);
    final groups = await api.getSimilarGroups(userId: 1);
    expect(groups.length, 1);
    expect(groups.first.recommendedKeepId, 102);
    expect(groups.first.assets.length, 2);
  });

  test('lookupOfflineCityLocation and MP4 xyz GPS extraction work offline', () {
    expect(lookupOfflineCityLocation(31.2304, 121.4737), contains('上海市'));
    expect(lookupOfflineCityLocation(0.0, 0.0), isEmpty);

    // Minimal MP4 ftyp + udta + ©xyz ISO-6709 GPS atom
    final payload = <int>[
      0, 0, 0, 16, ...ascii.encode('ftyp'), ...ascii.encode('mp42'), 0, 0, 0, 0,
      0, 0, 0, 32, 0xA9, ...ascii.encode('xyz'), 0, 20, 0x15, 0xC7,
      ...ascii.encode('+31.2304+121.4737+012.0/'),
    ];
    final meta = extractFullMediaMetadata(
      Uint8List.fromList(payload),
      filename: 'clip.mp4',
      mediaType: 'video',
    );
    expect(meta.latitude, closeTo(31.2304, 0.001));
    expect(meta.longitude, closeTo(121.4737, 0.001));
    expect(meta.location, contains('上海市'));
  });

  test('MeshImageApiClient.getMe updates sharedProfile notifier', () async {
    MeshImageApiClient.sharedProfile.value = null;
    final mock = MockClient((req) async {
      if (req.url.path == '/app/v1/auth/me') {
        return http.Response(
          jsonEncode({'id': 7, 'username': 'synced-user', 'role': 'admin', 'tier': 'pro', 'quota_bytes': 1024, 'used_bytes': 256}),
          200,
        );
      }
      return http.Response('not found', 404);
    });
    final api = MeshImageApiClient(baseUrl: 'http://127.0.0.1:8080', token: 'tok', client: mock);
    final profile = await api.getMe();
    expect(profile.username, 'synced-user');
    expect(MeshImageApiClient.sharedProfile.value?.username, 'synced-user');
    expect(MeshImageApiClient.sharedProfile.value?.usedBytes, 256);
  });

  test('TransferManager.enqueueDownload reuses local file matching primaryObjectHash without network', () async {
    SharedPreferences.setMockInitialValues({});
    final tmpDl = await Directory.systemTemp.createTemp('meshimage_dl_dedup_');
    final payload = Uint8List.fromList(utf8.encode('cross-device-same-photo'));
    // Expected sha256 for "cross-device-same-photo": computed via sha256File or crypto
    // Save under another filename locally to simulate already downloaded/backed up file
    await File('${tmpDl.path}/earlier_copy.jpg').writeAsBytes(payload, flush: true);

    var hitNetwork = false;
    final mock = MockClient((req) async {
      hitNetwork = true;
      return http.Response('unexpected network call', 500);
    });
    final api = MeshImageApiClient(baseUrl: 'http://127.0.0.1:8080', token: 'tok', client: mock);
    final mgr = TransferManager.createForTest(downloadDir: tmpDl);

    // Match hash of "cross-device-same-photo" dynamically from upload task digest
    final probeUp = await mgr.enqueueUpload(
      api: api,
      userId: 1,
      filename: 'probe.jpg',
      bytes: payload,
      autoStart: false,
    );
    final asset = MediaAsset.fromJson({
      'id': 303,
      'original_filename': 'iphone_name.jpg',
      'media_type': 'photo',
      'size_bytes': payload.length,
      'primary_object_hash': probeUp.objectHash,
    });

    final dlTask = await mgr.enqueueDownload(api: api, asset: asset, autoStart: true);
    expect(hitNetwork, false);
    expect(dlTask.status, TransferStatus.completed);
    expect(await File('${tmpDl.path}/iphone_name.jpg').readAsBytes(), payload);

    await tmpDl.delete(recursive: true);
  });

  test('VideoThumbnailService extracts frame, caches locally and backfills thumb_sm_hash', () async {
    final tmpCache = await Directory.systemTemp.createTemp('meshimage_vthumb_');
    final fakeJpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4]);
    var extractCalls = 0;
    String? patchedThumbHash;

    final mock = MockClient((req) async {
      if (req.url.path == '/app/v1/backup/batch-check') {
        return http.Response(jsonEncode({'existing': []}), 200);
      }
      if (req.url.path == '/app/v1/backup/chunks/init') {
        return http.Response(jsonEncode({'upload_id': 'up-thumb-1', 'total_chunks': 1, 'uploaded_chunks': []}), 200);
      }
      if (req.url.path == '/app/v1/backup/chunks/up-thumb-1/0') {
        return http.Response('{}', 200);
      }
      if (req.url.path == '/app/v1/backup/chunks/up-thumb-1/complete') {
        return http.Response('{}', 200);
      }
      if (req.method == 'PATCH' && req.url.path == '/app/v1/assets/501') {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        patchedThumbHash = body['thumb_sm_hash'] as String?;
        return http.Response(
          jsonEncode({'id': 501, 'media_type': 'video', 'thumb_sm_hash': patchedThumbHash ?? ''}),
          200,
        );
      }
      return http.Response('not found', 404);
    });

    final cache = MediaCacheService(cacheDir: tmpCache, client: mock);
    final api = MeshImageApiClient(baseUrl: 'http://127.0.0.1:8080', token: 'tok', client: mock);
    final svc = VideoThumbnailService.createForTest(
      cache: cache,
      extractor: (url, headers) async {
        extractCalls++;
        expect(url, contains('/media/v1/assets/501/original'));
        return fakeJpeg;
      },
    );

    final asset = MediaAsset.fromJson({'id': 501, 'original_filename': 'clip.mp4', 'media_type': 'video', 'size_bytes': 4096});
    final first = await svc.getOrExtract(api: api, userId: 1, asset: asset);
    expect(first, fakeJpeg);
    expect(extractCalls, 1);

    // Allow background backfill future to complete
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(patchedThumbHash, isNotNull);
    expect(patchedThumbHash!.length, 64);

    // Second call must hit local disk/memory cache without invoking extractor again
    final second = await svc.getOrExtract(api: api, userId: 1, asset: asset);
    expect(second, fakeJpeg);
    expect(extractCalls, 1);

    await tmpCache.delete(recursive: true);
  });

  test('MediaAsset.thumbCacheKey versions cache key by thumbnail hash', () {
    final noThumb = MediaAsset.fromJson({'id': 11, 'original_filename': 'a.jpg', 'media_type': 'photo'});
    expect(noThumb.thumbCacheKey('http://s', variant: 'thumb_sm'), 'http://s_asset_11_thumb_sm');
    expect(noThumb.thumbCacheKey('http://s', variant: 'thumb_md'), 'http://s_asset_11_thumb_md');

    final withSm = MediaAsset.fromJson({
      'id': 11,
      'original_filename': 'a.jpg',
      'media_type': 'photo',
      'thumb_sm_hash': 'abcdef1234567890',
    });
    expect(withSm.thumbCacheKey('http://s', variant: 'thumb_sm'), 'http://s_asset_11_thumb_sm_abcdef123456');
    expect(withSm.thumbCacheKey('http://s', variant: 'thumb_md'), 'http://s_asset_11_thumb_md_abcdef123456');
  });

  test('MediaCacheService rejects video/invalid thumbnail responses and heals poisoned disk cache', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final tmpDir = await Directory.systemTemp.createTemp('meshimage_cache_poison_');
    try {
      var mode = 'video';
      final validJpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]);
      final mock = MockClient((req) async {
        if (mode == 'video') {
          return http.Response.bytes([0, 0, 0, 16, 0x66, 0x74, 0x79, 0x70], 200, headers: {'content-type': 'video/mp4'});
        }
        return http.Response.bytes(validJpeg, 200, headers: {'content-type': 'image/jpeg'});
      });

      final cache = MediaCacheService(cacheDir: tmpDir, client: mock);
      await expectLater(
        cache.getOrFetch('http://s_asset_9_thumb_sm', 'http://127.0.0.1:8080/media/v1/assets/9/thumb_sm'),
        throwsException,
      );
      expect((await cache.stats()).fileCount, 0);

      // Poison disk cache manually with non-image bytes and verify getOrFetch evicts and re-fetches valid JPEG
      await cache.putCached('http://s_asset_9_thumb_sm', Uint8List.fromList([1, 2, 3, 4, 5]));
      final cacheFresh = MediaCacheService(cacheDir: tmpDir, client: mock);
      mode = 'jpeg';
      final recovered = await cacheFresh.getOrFetch(
        'http://s_asset_9_thumb_sm',
        'http://127.0.0.1:8080/media/v1/assets/9/thumb_sm',
      );
      expect(recovered, validJpeg);
    } finally {
      if (tmpDir.existsSync()) {
        await tmpDir.delete(recursive: true);
      }
    }
  });

  test('TransferManager persists and uploads both thumb_sm and thumb_md across restart', () async {
    SharedPreferences.setMockInitialValues({});
    final tmpDir = await Directory.systemTemp.createTemp('meshimage_dual_thumb_');
    try {
      final mainFile = File('${tmpDir.path}/photo.heic');
      final mainBytes = Uint8List.fromList(utf8.encode('heic-payload-bytes'));
      await mainFile.writeAsBytes(mainBytes, flush: true);

      final smBytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2]);
      final mdBytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 3, 4, 5]);
      Map<String, dynamic>? committedBody;

      final mock = MockClient((req) async {
        if (req.url.path == '/app/v1/backup/batch-check') {
          return http.Response(jsonEncode({'existing': []}), 200);
        }
        if (req.url.path == '/app/v1/backup/upload-init') {
          return http.Response(jsonEncode({'direct_upload': false}), 200);
        }
        if (req.url.path == '/app/v1/backup/chunks/init') {
          final b = jsonDecode(req.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({'upload_id': 'up_${b['object_hash']}', 'total_chunks': 1, 'uploaded_chunks': []}),
            200,
          );
        }
        if (req.url.path.startsWith('/app/v1/backup/chunks/') && req.method == 'PUT') {
          return http.Response('{}', 200);
        }
        if (req.url.path.endsWith('/complete')) {
          return http.Response(jsonEncode({'hash': 'ok'}), 201);
        }
        if (req.url.path == '/app/v1/backup/commit') {
          committedBody = jsonDecode(req.body) as Map<String, dynamic>;
          return http.Response(jsonEncode({'id': 88}), 201);
        }
        return http.Response('not found', 404);
      });

      final api = MeshImageApiClient(baseUrl: 'http://127.0.0.1:8080', token: 'tok', client: mock);
      final mgr1 = TransferManager.createForTest(downloadDir: tmpDir);
      final queued = await mgr1.enqueueUpload(
        api: api,
        userId: 1,
        filename: 'photo.heic',
        bytes: mainBytes,
        localPath: mainFile.path,
        thumbBytes: smBytes,
        thumbMdBytes: mdBytes,
        autoStart: false,
      );
      expect(queued.localThumbSmPath.isNotEmpty, true);
      expect(queued.localThumbMdPath.isNotEmpty, true);

      // Simulate app restart with a fresh TransferManager instance loading from SharedPreferences
      final mgr2 = TransferManager.createForTest(downloadDir: tmpDir);
      await mgr2.ensureInitialized(api);
      final restored = mgr2.tasks.firstWhere((t) => t.id == queued.id);
      await mgr2.resumeTask(restored.id, api);

      expect(restored.status, TransferStatus.completed);
      expect(committedBody, isNotNull);
      expect((committedBody!['thumb_sm_hash'] as String?)?.length, 64);
      expect((committedBody!['thumb_md_hash'] as String?)?.length, 64);
      expect(File(queued.localThumbSmPath).existsSync(), false);
      expect(File(queued.localThumbMdPath).existsSync(), false);
    } finally {
      if (tmpDir.existsSync()) {
        await tmpDir.delete(recursive: true);
      }
    }
  });

  test('MediaAsset.fromJson trims space-padded CHAR(64) hashes', () {
    final blank64 = ' ' * 64;
    final asset = MediaAsset.fromJson({
      'id': 3,
      'original_filename': 'TITANS_20261201_172931.jpg',
      'media_type': 'photo',
      'storage_tier': 'STANDARD',
      'restore_status': 'NONE',
      'size_bytes': 431960,
      'is_screenshot': false,
      'primary_object_hash': '  526139ca82a9  ',
      'paired_video_hash': blank64,
      'thumb_sm_hash': blank64,
      'thumb_md_hash': blank64,
    });
    expect(asset.primaryObjectHash, '526139ca82a9');
    expect(asset.pairedVideoHash, '');
    expect(asset.thumbSmHash, '');
    expect(asset.thumbMdHash, '');
    expect(asset.isLivePhoto, false);
  });

  test('TransferManager download saves image and video to original or fallback system gallery', () async {
    SharedPreferences.setMockInitialValues({});
    final tmpDl = await Directory.systemTemp.createTemp('meshimage_dl_gallery_');
    final savedCalls = <({String path, bool isVideo, String title, String relativePath, DateTime? creationDate})>[];
    final imgBytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]);
    final vidBytes = Uint8List.fromList([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70]);

    final mock = MockClient((req) async {
      if (req.url.path == '/media/v1/assets/501/original') {
        return http.Response.bytes(imgBytes, 200);
      }
      if (req.url.path == '/media/v1/assets/502/original') {
        return http.Response.bytes(vidBytes, 200);
      }
      return http.Response('not found', 404);
    });

    final api = MeshImageApiClient(baseUrl: 'http://127.0.0.1:8080', token: 'tok', client: mock);
    final mgr = TransferManager.createForTest(
      downloadDir: tmpDl,
      saveToGallery: (filePath, {required bool isVideo, required String title, required String relativePath, DateTime? creationDate}) async {
        savedCalls.add((path: filePath, isVideo: isVideo, title: title, relativePath: relativePath, creationDate: creationDate));
        return true;
      },
    );

    final imgAsset = MediaAsset.fromJson({
      'id': 501,
      'original_filename': 'pic_501.jpg',
      'media_type': 'photo',
      'mime_type': 'image/jpeg',
      'captured_at': '2026-11-29T10:50:00Z',
      'exif_json': jsonEncode({'relative_path': 'DCIM/Camera/'}),
      'size_bytes': imgBytes.length,
    });
    final vidAsset = MediaAsset.fromJson({
      'id': 502,
      'original_filename': 'clip_502.mp4',
      'media_type': 'video',
      'mime_type': 'video/mp4',
      'size_bytes': vidBytes.length,
    });

    final t1 = await mgr.enqueueDownload(api: api, asset: imgAsset, autoStart: false);
    await mgr.resumeTask(t1.id, api);
    final t2 = await mgr.enqueueDownload(api: api, asset: vidAsset, autoStart: false);
    await mgr.resumeTask(t2.id, api);

    expect(t1.status, TransferStatus.completed);
    expect(t1.error, isEmpty);
    expect(t2.status, TransferStatus.completed);
    expect(t2.error, isEmpty);
    expect(savedCalls.length, 2);
    expect(savedCalls[0].isVideo, false);
    expect(savedCalls[0].title, 'pic_501.jpg');
    expect(savedCalls[0].relativePath, 'DCIM/Camera');
    expect(savedCalls[0].creationDate?.toUtc(), DateTime.utc(2026, 11, 29, 10, 50, 0));
    expect(savedCalls[1].isVideo, true);
    expect(savedCalls[1].title, 'clip_502.mp4');
    expect(savedCalls[1].relativePath, 'Movies/MyPhoto');
    expect(savedCalls[1].creationDate, isNull);

    // Filename timestamp fallback when neither captured_at nor EXIF is present
    final fnMock = MockClient((req) async => http.Response.bytes(imgBytes, 200));
    final fnApi = MeshImageApiClient(baseUrl: 'http://127.0.0.1:8080', token: 'tok', client: fnMock);
    DateTime? fnCaptured;
    final fnMgr = TransferManager.createForTest(
      downloadDir: tmpDl,
      saveToGallery: (filePath, {required bool isVideo, required String title, required String relativePath, DateTime? creationDate}) async {
        fnCaptured = creationDate;
        return true;
      },
    );
    final fnAsset = MediaAsset.fromJson({
      'id': 503,
      'original_filename': 'TITANS_20261201_172931.jpg',
      'media_type': 'photo',
      'mime_type': 'image/jpeg',
      'size_bytes': imgBytes.length,
    });
    final t3 = await fnMgr.enqueueDownload(api: fnApi, asset: fnAsset, autoStart: false);
    await fnMgr.resumeTask(t3.id, fnApi);
    expect(fnCaptured, DateTime(2026, 12, 1, 17, 29, 31));

    expect(TransferManager.resolveTargetGalleryRelativePath('Pictures/WeiXin/', isVideo: false), 'Pictures/WeiXin');
    expect(TransferManager.resolveTargetGalleryRelativePath('/storage/emulated/0/Movies/Clips/', isVideo: true), 'Movies/Clips');
    expect(TransferManager.resolveTargetGalleryRelativePath('Download/Tmp', isVideo: false), 'Pictures/MyPhoto');

    await tmpDl.delete(recursive: true);
  });

  test('MeshImageApiClient handles 401 unauthorized, network errors, and session refresh', () async {
    var unauthCalls = 0;
    String? refreshedToken;

    final unauthMock = MockClient((req) async => http.Response('{"error":"expired"}', 401));
    final api1 = MeshImageApiClient(
      baseUrl: 'http://127.0.0.1:8080',
      token: 'old-tok',
      client: unauthMock,
      onUnauthorized: () => unauthCalls++,
    );
    await expectLater(
      () => api1.syncAlbums(userId: 1),
      throwsA(isA<ApiException>().having((e) => e.isUnauthorized, 'isUnauthorized', true)),
    );
    expect(unauthCalls, 1);

    final offlineMock = MockClient((req) async => throw const SocketException('Network unreachable'));
    final api2 = MeshImageApiClient(
      baseUrl: 'http://127.0.0.1:8080',
      token: 'old-tok',
      client: offlineMock,
      onUnauthorized: () => unauthCalls++,
    );
    await expectLater(
      () => api2.syncAlbums(userId: 1),
      throwsA(isA<ApiException>().having((e) => e.isNetworkError, 'isNetworkError', true)),
    );
    expect(unauthCalls, 1); // Offline must not clear token

    final refreshMock = MockClient((req) async {
      if (req.url.path == '/app/v1/auth/refresh' && req.method == 'POST') {
        return http.Response(
          jsonEncode({
            'token': 'fresh-jwt-token',
            'user': {'id': 9, 'username': 'refreshed-user'},
          }),
          200,
        );
      }
      return http.Response('not found', 404);
    });
    final api3 = MeshImageApiClient(
      baseUrl: 'http://127.0.0.1:8080',
      token: 'old-tok',
      client: refreshMock,
      onTokenRefreshed: (tok) => refreshedToken = tok,
    );
    final nextTok = await api3.refreshSession();
    expect(nextTok, 'fresh-jwt-token');
    expect(api3.token, 'fresh-jwt-token');
    expect(refreshedToken, 'fresh-jwt-token');
    expect(MeshImageApiClient.sharedProfile.value?.username, 'refreshed-user');
  });

  test('TransferManager detects current phone camera album and restores camera photos into it', () async {
    SharedPreferences.setMockInitialValues({});
    final tmpDl = await Directory.systemTemp.createTemp('meshimage_cam_detect_');
    final savedPaths = <String>[];
    final imgBytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]);
    final mock = MockClient((req) async => http.Response.bytes(imgBytes, 200));
    final api = MeshImageApiClient(baseUrl: 'http://127.0.0.1:8080', token: 'tok', client: mock);

    final mgr = TransferManager.createForTest(
      downloadDir: tmpDl,
      detectCameraAlbum: () async => 'DCIM/100ANDRO/',
      saveToGallery: (filePath, {required bool isVideo, required String title, required String relativePath, DateTime? creationDate}) async {
        savedPaths.add('$title=>$relativePath');
        return true;
      },
    );

    expect(await mgr.detectDefaultCameraAlbumRelativePath(), 'DCIM/100ANDRO');

    // Camera photo from another phone (`DCIM/`) -> routed to current phone's detected camera album
    final otherCam = MediaAsset.fromJson({
      'id': 601,
      'original_filename': 'other_cam.jpg',
      'media_type': 'photo',
      'mime_type': 'image/jpeg',
      'exif_json': jsonEncode({'relative_path': 'DCIM/'}),
      'size_bytes': imgBytes.length,
    });
    // iOS/Web camera photo (no relative_path, has EXIF make/model) -> routed to detected camera album
    final iosCam = MediaAsset.fromJson({
      'id': 602,
      'original_filename': 'ios_cam.jpg',
      'media_type': 'photo',
      'mime_type': 'image/jpeg',
      'exif_json': jsonEncode({'make': 'Apple', 'model': 'iPhone 16 Pro'}),
      'size_bytes': imgBytes.length,
    });
    // Non-camera WeChat photo -> keeps its own folder
    final wechat = MediaAsset.fromJson({
      'id': 603,
      'original_filename': 'wx.jpg',
      'media_type': 'photo',
      'mime_type': 'image/jpeg',
      'exif_json': jsonEncode({'relative_path': 'Pictures/WeiXin/'}),
      'size_bytes': imgBytes.length,
    });
    // Xiaomi screenshot under DCIM/Screenshots -> NOT treated as camera album
    final miuiShot = MediaAsset.fromJson({
      'id': 604,
      'original_filename': 'shot.jpg',
      'media_type': 'photo',
      'mime_type': 'image/jpeg',
      'is_screenshot': false,
      'exif_json': jsonEncode({'relative_path': 'DCIM/Screenshots/'}),
      'size_bytes': imgBytes.length,
    });

    expect(otherCam.belongsToCameraAlbum, true);
    expect(iosCam.belongsToCameraAlbum, true);
    expect(wechat.belongsToCameraAlbum, false);
    expect(miuiShot.belongsToCameraAlbum, false);

    for (final a in [otherCam, iosCam, wechat, miuiShot]) {
      final t = await mgr.enqueueDownload(api: api, asset: a, autoStart: false);
      await mgr.resumeTask(t.id, api);
    }

    expect(savedPaths, [
      'other_cam.jpg=>DCIM/100ANDRO',
      'ios_cam.jpg=>DCIM/100ANDRO',
      'wx.jpg=>Pictures/WeiXin',
      'shot.jpg=>DCIM/Screenshots',
    ]);

    await tmpDl.delete(recursive: true);
  });

  test('AppLogger persists diagnostic entries and uploads to /app/v1/logs', () async {
    SharedPreferences.setMockInitialValues({});
    await AppLogger.instance.clear();
    AppLogger.instance.info('DL_TEST', 'resolved DCIM/Camera');
    AppLogger.instance.warn('DL_TEST', 'fallback trigger');

    Map<String, dynamic>? capturedBody;
    final mock = MockClient((req) async {
      if (req.url.path == '/app/v1/logs' && req.method == 'POST') {
        capturedBody = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(jsonEncode({'ok': true, 'id': 42, 'accepted_lines': 2}), 201);
      }
      return http.Response('not found', 404);
    });

    final api = MeshImageApiClient(baseUrl: 'http://127.0.0.1:8080', token: 'jwt-test', client: mock);
    final res = await AppLogger.instance.uploadLogs(
      api,
      reason: 'manual',
      includeDeviceProbe: false,
      summary: 'test summary',
    );
    expect(res['ok'], true);
    expect(res['id'], 42);
    expect(capturedBody?['reason'], 'manual');
    expect(capturedBody?['summary'], 'test summary');
    final sentLogs = (capturedBody?['logs'] as List).map((e) => e.toString()).toList();
    expect(sentLogs.any((l) => l.contains('[DL_TEST] resolved DCIM/Camera')), true);
    expect(sentLogs.any((l) => l.contains('[DL_TEST] fallback trigger')), true);
  });

  test('shouldIncludeInFullSync and MediaAsset.hasPersonExif handle filters and face metadata', () {
    expect(
      shouldIncludeInFullSync(
        albumGroup: 'screenshot',
        isScreenshot: true,
        syncScreenshots: false,
        syncDocuments: true,
        syncIdCards: true,
      ),
      false,
    );
    expect(
      shouldIncludeInFullSync(
        albumGroup: 'document',
        isScreenshot: false,
        syncScreenshots: true,
        syncDocuments: false,
        syncIdCards: true,
      ),
      false,
    );
    expect(
      shouldIncludeInFullSync(
        albumGroup: 'idcard',
        isScreenshot: false,
        syncScreenshots: true,
        syncDocuments: true,
        syncIdCards: false,
      ),
      false,
    );
    expect(
      shouldIncludeInFullSync(
        albumGroup: 'camera',
        isScreenshot: false,
        syncScreenshots: false,
        syncDocuments: false,
        syncIdCards: false,
      ),
      true,
    );

    final personAsset = MediaAsset.fromJson({
      'id': 701,
      'original_filename': 'IMG_20261210_100000.jpg',
      'media_type': 'photo',
      'album_group': 'camera',
      'exif_json': jsonEncode({'face_count': 2, 'has_person': true}),
    });
    expect(personAsset.hasPersonExif, true);
    expect(personAsset.matchesAlbumCategory('people'), true);
    expect(personAsset.matchesAlbumCategory('camera'), true);
  });

  test('BackupSyncService persists auto-sync and category filter settings', () async {
    SharedPreferences.setMockInitialValues({});
    final defaults = await BackupSyncService.instance.loadSettings();
    expect(defaults.autoSyncNewMedia, false);
    expect(defaults.syncScreenshots, true);
    expect(defaults.syncDocuments, true);
    expect(defaults.syncIdCards, true);

    await BackupSyncService.instance.updateSettings(
      defaults.copyWith(autoSyncNewMedia: true, syncScreenshots: false),
    );
    expect(BackupSyncService.instance.settings.autoSyncNewMedia, true);
    expect(BackupSyncService.instance.settings.syncScreenshots, false);

    BackupSyncService.instance.wifiCheckOverride = () async => false;
    expect(await BackupSyncService.instance.isWifiConnected(), false);
    BackupSyncService.instance.wifiCheckOverride = () async => true;
    expect(await BackupSyncService.instance.isWifiConnected(), true);
    BackupSyncService.instance.wifiCheckOverride = null;
  });

  test('MeshImageApiClient.getCityFootprints parses country percentage and city levels', () async {
    final mock = MockClient((req) async {
      if (req.url.path == '/app/v1/albums/footprints') {
        expect(req.url.queryParameters['country'], 'CN');
        return http.Response(
          jsonEncode({
            'country': 'CN',
            'country_name': '中国',
            'total_cities': 40,
            'visited_cities': 2,
            'visited_pct': 5.0,
            'total_photos': 30,
            'countries': [
              {'code': 'CN', 'name': '中国', 'total_cities': 40, 'visited_cities': 2, 'visited_pct': 5.0},
            ],
            'cities': [
              {'city': '广州市', 'country': 'CN', 'lat': 23.1291, 'lng': 113.2644, 'count': 25, 'level': 3, 'cover_asset_id': 11},
              {'city': '北京市', 'country': 'CN', 'lat': 39.9042, 'lng': 116.4074, 'count': 5, 'level': 1, 'cover_asset_id': 12},
            ],
            'baseline': [],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      return http.Response('not found', 404);
    });

    final api = MeshImageApiClient(baseUrl: 'http://127.0.0.1:8080', token: 'jwt', client: mock);
    final fp = await api.getCityFootprints(userId: 1, country: 'CN');
    expect(fp.country, 'CN');
    expect(fp.visitedCities, 2);
    expect(fp.totalCities, 40);
    expect(fp.visitedPct, 5.0);
    expect(fp.cities.first.city, '广州市');
    expect(fp.cities.first.level, 3);
  });
}
