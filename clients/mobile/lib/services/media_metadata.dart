import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:photo_manager/photo_manager.dart';

/// Rich MyPhoto application-layer metadata extracted from media bytes & device library
/// prior to uploading to the MeshImage storage base.
class ExtractedMediaMetadata {
  final DateTime? capturedAt;
  final int width;
  final int height;
  final int durationMs;
  final String format;
  final String mimeType;
  final double? latitude;
  final double? longitude;
  final String location;
  final Map<String, dynamic> exif;
  final String albumGroup;
  final bool isLivePhoto;

  const ExtractedMediaMetadata({
    this.capturedAt,
    this.width = 0,
    this.height = 0,
    this.durationMs = 0,
    this.format = '',
    this.mimeType = '',
    this.latitude,
    this.longitude,
    this.location = '',
    this.exif = const {},
    this.albumGroup = 'camera',
    this.isLivePhoto = false,
  });
}

/// Pure-Dart extractor returning only the embedded creation timestamp.
DateTime? extractMediaCreationTime(Uint8List bytes, {String? mediaType}) {
  return extractFullMediaMetadata(bytes, mediaType: mediaType).capturedAt;
}

/// Pure-Dart binary metadata parser extracting original creation time, resolution,
/// GPS latitude/longitude, format/MIME, camera EXIF, and smart album group hint.
ExtractedMediaMetadata extractFullMediaMetadata(
  Uint8List bytes, {
  String? filename,
  String? mediaType,
  String? relativePath,
  bool isScreenshot = false,
}) {
  final mtHint = (mediaType ?? '').toLowerCase();
  DateTime? capturedAt;
  int width = 0;
  int height = 0;
  int durationMs = 0;
  double? latitude;
  double? longitude;
  String format = '';
  String mimeType = '';
  final exif = <String, dynamic>{};

  _ParsedJpeg? jpgResult;
  if (bytes.length >= 12) {
    if (bytes[0] == 0xFF && bytes[1] == 0xD8) {
      format = 'JPEG';
      mimeType = 'image/jpeg';
      jpgResult = _parseJpegMetadata(bytes);
      capturedAt = jpgResult.capturedAt;
      width = jpgResult.width;
      height = jpgResult.height;
      latitude = jpgResult.latitude;
      longitude = jpgResult.longitude;
      exif.addAll(jpgResult.exif);
    } else if (_startsWith(bytes, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) && bytes.length >= 24) {
      format = 'PNG';
      mimeType = 'image/png';
      final bd = ByteData.sublistView(bytes);
      width = bd.getUint32(16, Endian.big);
      height = bd.getUint32(20, Endian.big);
    } else if (bytes.length >= 10 &&
        (ascii.decode(bytes.sublist(0, 6), allowInvalid: true) == 'GIF87a' ||
            ascii.decode(bytes.sublist(0, 6), allowInvalid: true) == 'GIF89a')) {
      format = 'GIF';
      mimeType = 'image/gif';
      final bd = ByteData.sublistView(bytes);
      width = bd.getUint16(6, Endian.little);
      height = bd.getUint16(8, Endian.little);
    } else if (bytes.length >= 30 &&
        ascii.decode(bytes.sublist(0, 4), allowInvalid: true) == 'RIFF' &&
        ascii.decode(bytes.sublist(8, 12), allowInvalid: true) == 'WEBP') {
      format = 'WEBP';
      mimeType = 'image/webp';
      final wh = _parseWebpDimensions(bytes);
      width = wh.$1;
      height = wh.$2;
    } else if (_looksLikeIsoBmff(bytes) || mtHint == 'video') {
      final bmff = _parseIsoBmffMetadata(bytes);
      capturedAt = bmff.capturedAt;
      width = bmff.width;
      height = bmff.height;
      durationMs = bmff.durationMs;
      format = bmff.format;
      mimeType = bmff.mimeType;
      latitude = bmff.latitude;
      longitude = bmff.longitude;
      exif.addAll(bmff.exif);
    }
  }

  // Detect Motion Photo: JPEG with embedded MP4 video.
  // Check XMP-based detection first (from initial parse), then fall back to
  // binary ftyp/EOI scan via findMotionPhotoVideoOffset.
  bool isLivePhoto = false;
  if (format == 'JPEG' && bytes.length > 1024 && jpgResult != null) {
    isLivePhoto = jpgResult.isMotionPhoto || findMotionPhotoVideoOffset(bytes) >= 0;
  }

  if (format.isEmpty) {
    final inferred = _inferFormatFromFilename(filename ?? '', mtHint);
    format = inferred.$1;
    mimeType = inferred.$2;
  }

  final locStr = (latitude != null && longitude != null) ? lookupOfflineCityLocation(latitude, longitude) : '';
  if (relativePath != null && relativePath.isNotEmpty) {
    exif['relative_path'] = relativePath;
  }

  final albumGroup = classifySmartAlbumGroup(
    filename: filename ?? '',
    relativePath: relativePath ?? '',
    mediaType: mtHint.isNotEmpty ? mtHint : (mimeType.startsWith('video/') ? 'video' : 'photo'),
    isScreenshot: isScreenshot,
    exif: exif,
  );

  return ExtractedMediaMetadata(
    capturedAt: capturedAt,
    width: width,
    height: height,
    durationMs: durationMs,
    format: format,
    mimeType: mimeType,
    latitude: latitude,
    longitude: longitude,
    location: locStr,
    exif: exif,
    albumGroup: albumGroup,
    isLivePhoto: isLivePhoto,
  );
}

/// Resolves complete MyPhoto metadata for a local [AssetEntity] + its bytes
/// (combining embedded EXIF/MP4 metadata with PhotoManager MediaStore/PhotoKit attributes).
Future<ExtractedMediaMetadata> resolveAssetMetadata(AssetEntity entity, Uint8List bytes) async {
  final fname = entity.title ?? '';
  final relPath = entity.relativePath ?? '';
  final isVideo = entity.type == AssetType.video;
  final isShot = fname.toLowerCase().contains('screenshot') ||
      relPath.toLowerCase().contains('screenshot');

  final parsed = extractFullMediaMetadata(
    bytes,
    filename: fname,
    mediaType: isVideo ? 'video' : 'photo',
    relativePath: relPath,
    isScreenshot: isShot,
  );

  // 1. Original creation time: embedded EXIF/MP4 -> AssetEntity.createDateTime -> modifiedDateTime -> file.lastModified
  DateTime? capturedAt = parsed.capturedAt;
  if (capturedAt == null && _isValidMediaDate(entity.createDateTime)) {
    capturedAt = entity.createDateTime.toUtc();
  }
  if (capturedAt == null && _isValidMediaDate(entity.modifiedDateTime)) {
    capturedAt = entity.modifiedDateTime.toUtc();
  }
  if (capturedAt == null) {
    try {
      final f = await entity.originFile;
      if (f != null) {
        final lm = await f.lastModified();
        if (_isValidMediaDate(lm)) capturedAt = lm.toUtc();
      }
    } catch (_) {}
  }

  // 2. Resolution: respect PhotoManager orientation & fallback to parsed headers
  var width = parsed.width;
  var height = parsed.height;
  if (entity.width > 0 && entity.height > 0) {
    final rot = entity.orientation;
    if (rot == 90 || rot == 270) {
      width = entity.height;
      height = entity.width;
    } else {
      width = entity.width;
      height = entity.height;
    }
  }

  // 3. Duration for video
  var durationMs = parsed.durationMs;
  if (isVideo && entity.duration > 0) {
    durationMs = entity.duration * 1000;
  }

  // 4. Location GPS: embedded EXIF/MP4/HEIC GPS -> fallback PhotoManager latlngAsync() -> native MediaStore.setRequireOriginal
  var lat = parsed.latitude;
  var lng = parsed.longitude;
  if (lat == null || lng == null) {
    try {
      await ensureOsMediaLocationPermission();
      final ll = await entity.latlngAsync();
      final lt = ll?.latitude ?? 0.0;
      final lg = ll?.longitude ?? 0.0;
      if (lt.abs() > 0.0001 || lg.abs() > 0.0001) {
        lat = lt;
        lng = lg;
      }
    } catch (_) {}
  }
  if (lat == null || lng == null) {
    try {
      final orig = await entity.originFile;
      final nativeLoc = await readOsOriginalMediaLocation(
        mediaId: entity.id,
        isVideo: isVideo,
        path: orig?.path ?? '',
      );
      if (nativeLoc != null) {
        lat = nativeLoc.$1;
        lng = nativeLoc.$2;
      }
    } catch (_) {}
  }
  final locStr = (lat != null && lng != null) ? lookupOfflineCityLocation(lat, lng) : parsed.location;

  // 5. Format / MIME type
  var mimeType = parsed.mimeType;
  try {
    final sysMime = await entity.mimeTypeAsync;
    if (sysMime != null && sysMime.isNotEmpty) {
      mimeType = sysMime;
    }
  } catch (_) {}
  final format = parsed.format.isNotEmpty ? parsed.format : _inferFormatFromFilename(fname, isVideo ? 'video' : 'photo').$1;

  final exifMap = Map<String, dynamic>.from(parsed.exif);
  if (lat != null && lng != null) {
    exifMap['latitude'] = lat;
    exifMap['longitude'] = lng;
  }

  return ExtractedMediaMetadata(
    capturedAt: capturedAt,
    width: width,
    height: height,
    durationMs: durationMs,
    format: format,
    mimeType: mimeType,
    latitude: lat,
    longitude: lng,
    location: locStr,
    exif: exifMap,
    albumGroup: classifySmartAlbumGroup(
      filename: fname,
      relativePath: relPath,
      mediaType: isVideo ? 'video' : 'photo',
      isScreenshot: isShot,
      exif: exifMap,
    ),
    isLivePhoto: parsed.isLivePhoto,
  );
}

/// Backward-compatible wrapper used by existing callers that only need creation time.
Future<DateTime?> resolveAssetCreationTime(AssetEntity entity, Uint8List bytes) async {
  return (await resolveAssetMetadata(entity, bytes)).capturedAt;
}

bool _containsToken(String text, List<String> tokens) {
  for (final tok in tokens) {
    if (RegExp('(^|[^a-z0-9])${RegExp.escape(tok)}([^a-z0-9]|\$)').hasMatch(text)) {
      return true;
    }
  }
  return false;
}

String classifySmartAlbumGroup({
  required String filename,
  String relativePath = '',
  String mediaType = 'photo',
  bool isScreenshot = false,
  Map<String, dynamic> exif = const {},
}) {
  final lowerName = filename.toLowerCase();
  final lowerRel = relativePath.toLowerCase();
  final lowerLens = '${exif['lens_model'] ?? ''} ${exif['model'] ?? ''}'.toLowerCase();
  if (isScreenshot || lowerName.contains('screenshot') || lowerRel.contains('screenshot') || lowerRel.contains('截屏')) {
    return 'screenshot';
  }
  if (mediaType.toLowerCase() == 'video') {
    return 'video';
  }
  const idcardLongKeys = [
    'idcard',
    'id_card',
    'id-card',
    'passport',
    'license',
    'bankcard',
    'bank_card',
    'credit_card',
    'certificate',
    '身份证',
    '护照',
    '驾驶证',
    '行驶证',
    '社保卡',
    '银行卡',
    '营业执照',
    '户口本',
    '卡证',
    '证件',
    '名片',
  ];
  const idcardShortTokens = ['cert', 'id'];
  if (idcardLongKeys.any((k) => lowerName.contains(k) || lowerRel.contains(k)) ||
      _containsToken(lowerName, idcardShortTokens) ||
      _containsToken(lowerRel, idcardShortTokens)) {
    return 'idcard';
  }
  const docLongKeys = [
    'document',
    'camscanner',
    'scanner',
    'receipt',
    'invoice',
    'contract',
    'whiteboard',
    '文档',
    '扫描',
    '全能扫描王',
    '发票',
    '合同',
    '票据',
    '白板',
    '笔记',
    '资料',
    '试卷',
    '表格',
  ];
  const docShortTokens = ['doc', 'docs', 'scan', 'pdf', 'ppt', 'slide', 'note', 'notes'];
  if (docLongKeys.any((k) => lowerName.contains(k) || lowerRel.contains(k)) ||
      _containsToken(lowerName, docShortTokens) ||
      _containsToken(lowerRel, docShortTokens)) {
    return 'document';
  }
  const selfieKeys = ['selfie', 'front', '自拍'];
  if (selfieKeys.any((k) => lowerName.contains(k) || lowerRel.contains(k) || lowerLens.contains(k))) {
    return 'selfie';
  }
  const peopleKeys = ['people', 'portrait', 'face', 'person', '人像', '人物'];
  if (peopleKeys.any((k) => lowerName.contains(k) || lowerRel.contains(k) || lowerLens.contains(k))) {
    return 'people';
  }
  return 'camera';
}

const MethodChannel _osFaceChannel = MethodChannel('meshimage/gallery');

/// Uses Android's built-in `android.media.FaceDetector` OS API to detect human faces
/// in an image without third-party ML SDKs. Returns 0 on unsupported platforms or errors.
Future<int> detectOsFaces({String localPath = '', Uint8List? bytes}) async {
  if (!Platform.isAndroid) return 0;
  try {
    final res = await _osFaceChannel.invokeMethod<int>('detectFaces', {
      'path': localPath,
      if (localPath.isEmpty && bytes != null) 'bytes': bytes,
    });
    return res ?? 0;
  } catch (_) {
    return 0;
  }
}

/// Uses lightweight on-device visual heuristics (bright neutral paper ratio, crisp text-stroke
/// edge density, low saturation, and card aspect ratio) on Android to classify photographed
/// documents (`document`) and ID/bank cards (`idcard`) that lack filename keywords.
Future<String> analyzeOsImageContent({String localPath = '', Uint8List? bytes}) async {
  if (!Platform.isAndroid) return '';
  try {
    final res = await _osFaceChannel.invokeMapMethod<String, dynamic>('analyzeImageContent', {
      'path': localPath,
      if (localPath.isEmpty && bytes != null) 'bytes': bytes,
    });
    return (res?['suggested_group'] ?? '').toString();
  } catch (_) {
    return '';
  }
}

bool _mediaLocPermChecked = false;

Future<bool> ensureOsMediaLocationPermission() async {
  if (!Platform.isAndroid) return true;
  if (_mediaLocPermChecked) return true;
  try {
    final granted = await _osFaceChannel.invokeMethod<bool>('ensureMediaLocationPermission') ?? false;
    if (granted) _mediaLocPermChecked = true;
    return granted;
  } catch (_) {
    return false;
  }
}

Future<(double, double)?> readOsOriginalMediaLocation({
  required String mediaId,
  required bool isVideo,
  String path = '',
}) async {
  if (!Platform.isAndroid) return null;
  try {
    final res = await _osFaceChannel.invokeMapMethod<String, dynamic>('readOriginalMediaLocation', {
      'mediaId': mediaId,
      'isVideo': isVideo,
      'path': path,
    });
    final lat = (res?['lat'] as num?)?.toDouble();
    final lng = (res?['lng'] as num?)?.toDouble();
    if (lat != null && lng != null && (lat.abs() > 0.0001 || lng.abs() > 0.0001)) {
      return (lat, lng);
    }
  } catch (_) {}
  return null;
}

/// Evaluates whether an asset should be included during full-sync given user toggles.
bool shouldIncludeInFullSync({
  required String albumGroup,
  required bool isScreenshot,
  required bool syncScreenshots,
  required bool syncDocuments,
  required bool syncIdCards,
}) {
  final grp = albumGroup.toLowerCase();
  if (!syncScreenshots && (isScreenshot || grp == 'screenshot')) {
    return false;
  }
  if (!syncDocuments && grp == 'document') {
    return false;
  }
  if (!syncIdCards && grp == 'idcard') {
    return false;
  }
  return true;
}

String formatCoordinates(double lat, double lng) {
  final ns = lat >= 0 ? 'N' : 'S';
  final ew = lng >= 0 ? 'E' : 'W';
  return '${lat.abs().toStringAsFixed(4)}°$ns, ${lng.abs().toStringAsFixed(4)}°$ew';
}

const List<(String, double, double)> _offlineCities = [
  ('中国 · 北京市', 39.9042, 116.4074),
  ('中国 · 上海市', 31.2304, 121.4737),
  ('中国 · 广州市', 23.1291, 113.2644),
  ('中国 · 深圳市', 22.5431, 114.0579),
  ('中国 · 杭州市', 30.2741, 120.1551),
  ('中国 · 成都市', 30.5728, 104.0668),
  ('中国 · 武汉市', 30.5928, 114.3055),
  ('中国 · 南京市', 32.0603, 118.7969),
  ('中国 · 西安市', 34.3416, 108.9398),
  ('中国 · 重庆市', 29.5630, 106.5516),
  ('中国 · 苏州市', 31.2989, 120.5853),
  ('中国 · 天津市', 39.3434, 117.3616),
  ('中国 · 长沙市', 28.2282, 112.9388),
  ('中国 · 郑州市', 34.7466, 113.6253),
  ('中国 · 青岛市', 36.0671, 120.3826),
  ('中国 · 厦门市', 24.4798, 118.0894),
  ('中国 · 合肥市', 31.8206, 117.2272),
  ('中国 · 昆明市', 24.8801, 102.8329),
  ('中国 · 沈阳市', 41.8057, 123.4315),
  ('中国 · 大连市', 38.9140, 121.6147),
  ('中国 · 福州市', 26.0745, 119.2965),
  ('中国 · 济南市', 36.6512, 117.1201),
  ('中国 · 宁波市', 29.8683, 121.5440),
  ('中国 · 无锡市', 31.4912, 120.3119),
  ('中国 · 东莞市', 23.0207, 113.7518),
  ('中国 · 佛山市', 23.0215, 113.1214),
  ('中国 · 珠海市', 22.2710, 113.5767),
  ('中国 · 中山市', 22.5176, 113.3928),
  ('中国 · 惠州市', 23.1118, 114.4162),
  ('中国 · 江门市', 22.5787, 113.0819),
  ('中国 · 肇庆市', 23.0472, 112.4651),
  ('中国 · 清远市', 23.6818, 113.0560),
  ('中国 · 汕头市', 23.3541, 116.6820),
  ('中国 · 湛江市', 21.2707, 110.3594),
  ('中国 · 韶关市', 24.8104, 113.5975),
  ('中国 · 廊坊市', 39.5380, 116.6838),
  ('中国 · 保定市', 38.8739, 115.4646),
  ('中国 · 唐山市', 39.6305, 118.1806),
  ('中国 · 石家庄市', 38.0428, 114.5149),
  ('中国 · 秦皇岛市', 39.9354, 119.5996),
  ('中国 · 张家口市', 40.8244, 114.8875),
  ('中国 · 承德市', 40.9515, 117.9634),
  ('中国 · 沧州市', 38.3045, 116.8388),
  ('中国 · 邯郸市', 36.6256, 114.5391),
  ('中国 · 太原市', 37.8706, 112.5489),
  ('中国 · 大同市', 40.0768, 113.3001),
  ('中国 · 呼和浩特市', 40.8414, 111.7519),
  ('中国 · 哈尔滨市', 45.8038, 126.5350),
  ('中国 · 长春市', 43.8171, 125.3235),
  ('中国 · 烟台市', 37.4638, 121.4479),
  ('中国 · 威海市', 37.5131, 122.1204),
  ('中国 · 潍坊市', 36.7069, 119.1618),
  ('中国 · 临沂市', 35.1047, 118.3564),
  ('中国 · 常州市', 31.8112, 119.9741),
  ('中国 · 徐州市', 34.2058, 117.2841),
  ('中国 · 南通市', 31.9802, 120.8943),
  ('中国 · 扬州市', 32.3942, 119.4129),
  ('中国 · 嘉兴市', 30.7468, 120.7555),
  ('中国 · 绍兴市', 30.0303, 120.5802),
  ('中国 · 金华市', 29.0791, 119.6474),
  ('中国 · 温州市', 27.9943, 120.6994),
  ('中国 · 台州市', 28.6564, 121.4208),
  ('中国 · 泉州市', 24.8741, 118.6757),
  ('中国 · 漳州市', 24.5130, 117.6471),
  ('中国 · 南昌市', 28.6820, 115.8579),
  ('中国 · 洛阳市', 34.6197, 112.4540),
  ('中国 · 宜昌市', 30.6919, 111.2865),
  ('中国 · 襄阳市', 32.0090, 112.1224),
  ('中国 · 南宁市', 22.8170, 108.3665),
  ('中国 · 桂林市', 25.2736, 110.2902),
  ('中国 · 贵阳市', 26.6477, 106.6302),
  ('中国 · 遵义市', 27.7257, 106.9274),
  ('中国 · 大理白族自治州', 25.6065, 100.2676),
  ('中国 · 丽江市', 26.8550, 100.2278),
  ('中国 · 拉萨市', 29.6525, 91.1721),
  ('中国 · 兰州市', 36.0611, 103.8343),
  ('中国 · 西宁市', 36.6171, 101.7782),
  ('中国 · 银川市', 38.4872, 106.2309),
  ('中国 · 乌鲁木齐市', 43.8256, 87.6168),
  ('中国 · 海口市', 20.0440, 110.1983),
  ('中国 · 三亚市', 18.2528, 109.5119),
  ('中国 · 香港', 22.3193, 114.1694),
  ('中国 · 澳门', 22.1987, 113.5439),
  ('中国 · 台北市', 25.0330, 121.5654),
  ('日本 · 东京', 35.6762, 139.6503),
  ('日本 · 大阪', 34.6937, 135.5023),
  ('日本 · 京都', 35.0116, 135.7681),
  ('日本 · 札幌', 43.0618, 141.3545),
  ('日本 · 冲绳', 26.2124, 127.6809),
  ('韩国 · 首尔', 37.5665, 126.9780),
  ('韩国 · 釜山', 35.1796, 129.0756),
  ('韩国 · 济州岛', 33.4996, 126.5312),
  ('泰国 · 曼谷', 13.7563, 100.5018),
  ('泰国 · 普吉岛', 7.8804, 98.3923),
  ('泰国 · 清迈', 18.7883, 98.9853),
  ('泰国 · 芭提雅', 12.9236, 100.8825),
  ('泰国 · 苏梅岛', 9.5120, 100.0136),
  ('马来西亚 · 吉隆坡', 3.1390, 101.6869),
  ('马来西亚 · 槟城', 5.4141, 100.3288),
  ('马来西亚 · 亚庇', 5.9804, 116.0735),
  ('印度尼西亚 · 巴厘岛', -8.3405, 115.0920),
  ('越南 · 胡志明市', 10.8231, 106.6297),
  ('越南 · 河内', 21.0278, 105.8342),
  ('越南 · 芽庄', 12.2388, 109.1967),
  ('新加坡', 1.3521, 103.8198),
  ('阿联酋 · 迪拜', 25.2048, 55.2708),
  ('英国 · 伦敦', 51.5072, -0.1276),
  ('法国 · 巴黎', 48.8566, 2.3522),
  ('意大利 · 罗马', 41.9028, 12.4964),
  ('瑞士 · 苏黎世', 47.3769, 8.5417),
  ('美国 · 纽约', 40.7128, -74.0060),
  ('美国 · 旧金山', 37.7749, -122.4194),
  ('美国 · 洛杉矶', 34.0522, -118.2437),
  ('澳大利亚 · 悉尼', -33.8688, 151.2093),
  ('澳大利亚 · 墨尔本', -37.8136, 144.9631),
];

String lookupOfflineCityLocation(double lat, double lng) {
  if (lat.abs() < 0.0001 && lng.abs() < 0.0001) return '';
  var bestDist = 999999.0;
  var bestCity = '';
  for (final c in _offlineCities) {
    final dLat = lat - c.$2;
    final dLng = (lng - c.$3) * math.cos(lat * math.pi / 180.0);
    final dist = math.sqrt(dLat * dLat + dLng * dLng);
    if (dist < bestDist) {
      bestDist = dist;
      bestCity = c.$1;
    }
  }
  final coords = formatCoordinates(lat, lng);
  if (bestCity.isNotEmpty && bestDist <= 1.25) {
    return '$bestCity ($coords)';
  }
  return coords;
}

/// Formats a local [DateTime] into concise `YYYY-MM-DD HH:mm` text.
String formatAssetTimestamp(DateTime dt) {
  final y = dt.year.toString().padLeft(4, '0');
  final m = dt.month.toString().padLeft(2, '0');
  final d = dt.day.toString().padLeft(2, '0');
  final hh = dt.hour.toString().padLeft(2, '0');
  final mm = dt.minute.toString().padLeft(2, '0');
  return '$y-$m-$d $hh:$mm';
}

bool _isValidMediaDate(DateTime dt) => dt.year >= 1980 && dt.year <= 2100;

bool _startsWith(Uint8List bytes, List<int> prefix) {
  if (bytes.length < prefix.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (bytes[i] != prefix[i]) return false;
  }
  return true;
}

(String, String) _inferFormatFromFilename(String filename, String mediaType) {
  final dot = filename.lastIndexOf('.');
  if (dot >= 0 && dot < filename.length - 1) {
    final ext = filename.substring(dot + 1).toUpperCase();
    switch (ext) {
      case 'JPG':
      case 'JPEG':
        return ('JPEG', 'image/jpeg');
      case 'PNG':
        return ('PNG', 'image/png');
      case 'HEIC':
        return ('HEIC', 'image/heic');
      case 'HEIF':
        return ('HEIF', 'image/heif');
      case 'WEBP':
        return ('WEBP', 'image/webp');
      case 'GIF':
        return ('GIF', 'image/gif');
      case 'DNG':
      case 'RAW':
        return (ext, 'image/x-adobe-dng');
      case 'MOV':
        return ('MOV', 'video/quicktime');
      case 'MP4':
        return ('MP4', 'video/mp4');
      case 'MKV':
        return ('MKV', 'video/x-matroska');
    }
  }
  if (mediaType == 'video') return ('MP4', 'video/mp4');
  return ('JPEG', 'image/jpeg');
}

/// Detects embedded MP4 video in an Android Motion Photo / iOS Live Photo JPEG.
/// Returns the byte offset where the video starts, or -1 if not a Motion Photo.
///
/// Detection strategies (tried in order):
/// 1. XMP metadata: GCamera:MicroVideoOffset / MotionPhoto / MicroVideo markers
/// 2. ISO BMFF ftyp box scan after first 1 KB of JPEG data
/// 3. Backward scan from end for JPEG EOI (0xFF 0xD9) followed by ISOBMFF data
int findMotionPhotoVideoOffset(Uint8List bytes) {
  if (bytes.length < 16 || bytes[0] != 0xFF || bytes[1] != 0xD8) return -1;

  // Strategy 1: Use JPEG parser's XMP-based detection (most reliable for
  // Google Pixel, Samsung, and other Android cameras)
  final jpg = _parseJpegMetadata(bytes);
  if (jpg.isMotionPhoto && jpg.motionVideoOffset > 0 && jpg.motionVideoOffset < bytes.length) {
    return jpg.motionVideoOffset;
  }

  // Strategy 2: Scan for ftyp box after the first 1 KB
  final scanStart = bytes.length < 4096 ? 2 : 1024;
  for (var i = scanStart; i + 12 <= bytes.length; i++) {
    // ISO BMFF ftyp box: [4-byte size BE] [0x66 0x74 0x79 0x70] [4-byte brand]
    if (bytes[i + 4] == 0x66 &&
        bytes[i + 5] == 0x74 &&
        bytes[i + 6] == 0x79 &&
        bytes[i + 7] == 0x70) {
      final boxSize = (bytes[i] << 24) | (bytes[i + 1] << 16) |
          (bytes[i + 2] << 8) | bytes[i + 3];
      if (boxSize >= 12 && i + boxSize <= bytes.length) {
        // Verify brand is printable ASCII (mp41, isom, qt, etc.)
        if (bytes[i + 8] >= 0x20 && bytes[i + 8] <= 0x7E &&
            bytes[i + 9] >= 0x20 && bytes[i + 9] <= 0x7E &&
            bytes[i + 10] >= 0x20 && bytes[i + 10] <= 0x7E &&
            bytes[i + 11] >= 0x20 && bytes[i + 11] <= 0x7E) {
          return i;
        }
      }
    }
  }

  // Strategy 3: Scan backwards from end for JPEG EOI + embedded ISOBMFF data.
  // Some devices (Samsung) embed the video right after the JPEG EOI marker
  // without a leading ftyp — the video may start with mdat, moov, or free.
  final halfLen = math.max(bytes.length ~/ 2, 1024);
  for (var i = bytes.length - 2; i >= halfLen; i--) {
    if (bytes[i] == 0xFF && bytes[i + 1] == 0xD9) {
      final afterEoi = i + 2;
      if (afterEoi + 8 <= bytes.length) {
        final tag = ascii.decode(
          bytes.sublist(afterEoi + 4, afterEoi + 8),
          allowInvalid: true,
        );
        if (tag == 'ftyp' || tag == 'mdat' || tag == 'moov' ||
            tag == 'free' || tag == 'wide') {
          return afterEoi;
        }
      }
    }
  }

  // Strategy 3b: If XMP said MotionPhoto but we couldn't find the offset,
  // still mark it — the video might be in a companion file or format we
  // don't yet handle. Return -1 so callers know we couldn't extract it,
  // but isLivePhoto from the parsed metadata will still be true.
  return -1;
}

/// Extracts the embedded motion video bytes from a Motion Photo JPEG.
/// Returns null if not a Motion Photo.
Uint8List? extractMotionVideoBytes(Uint8List bytes) {
  final offset = findMotionPhotoVideoOffset(bytes);
  if (offset < 0) return null;
  return bytes.sublist(offset);
}

bool _looksLikeIsoBmff(Uint8List bytes) {
  if (bytes.length < 8) return false;
  final tag = ascii.decode(bytes.sublist(4, 8), allowInvalid: true);
  return tag == 'ftyp' || tag == 'moov' || tag == 'mdat' || tag == 'free' || tag == 'wide';
}

class _ParsedJpeg {
  DateTime? capturedAt;
  int width = 0;
  int height = 0;
  double? latitude;
  double? longitude;
  bool isMotionPhoto = false;
  int motionVideoOffset = -1; // byte offset from start, or -1
  final Map<String, dynamic> exif = {};
}

_ParsedJpeg _parseJpegMetadata(Uint8List bytes) {
  final out = _ParsedJpeg();
  final bd = ByteData.sublistView(bytes);
  var orientation = 1;
  var pos = 2;
  while (pos + 2 <= bytes.length) {
    while (pos < bytes.length && bytes[pos] != 0xFF) {
      pos++;
    }
    while (pos < bytes.length && bytes[pos] == 0xFF) {
      pos++;
    }
    if (pos >= bytes.length) break;
    final marker = bytes[pos++];
    if (marker == 0xD9 || marker == 0xDA) break;
    if (marker == 0x00 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
      continue;
    }
    if (pos + 2 > bytes.length) break;
    final segLen = bd.getUint16(pos, Endian.big);
    if (segLen < 2 || pos + segLen > bytes.length) break;

    if (marker == 0xE1 && segLen >= 10) {
      final headerStart = pos + 2;
      if (bytes[headerStart] == 0x45 &&
          bytes[headerStart + 1] == 0x78 &&
          bytes[headerStart + 2] == 0x69 &&
          bytes[headerStart + 3] == 0x66 &&
          bytes[headerStart + 4] == 0x00 &&
          bytes[headerStart + 5] == 0x00) {
        orientation = _parseTiffIntoOut(bytes, bd, headerStart + 6, pos + segLen, out) ?? orientation;
      } else {
        final xmpHeader = ascii.decode(bytes.sublist(headerStart, math.min(pos + segLen, headerStart + 40)), allowInvalid: true);
        if (xmpHeader.contains('ns.adobe.com/xap/1.0/') || xmpHeader.contains('xpacket')) {
          final xmpText = utf8.decode(bytes.sublist(headerStart, pos + segLen), allowMalformed: true);
          // GPS extraction
          if (out.latitude == null || out.longitude == null) {
            final latM = RegExp(r'exif:GPSLatitude[=>"\s]+([0-9]+),([0-9.]+)([NS])').firstMatch(xmpText);
            final lngM = RegExp(r'exif:GPSLongitude[=>"\s]+([0-9]+),([0-9.]+)([EW])').firstMatch(xmpText);
            if (latM != null && lngM != null) {
              var lat = double.parse(latM.group(1)!) + double.parse(latM.group(2)!) / 60.0;
              var lng = double.parse(lngM.group(1)!) + double.parse(lngM.group(2)!) / 60.0;
              if (latM.group(3) == 'S') lat = -lat;
              if (lngM.group(3) == 'W') lng = -lng;
              if (lat.abs() > 0.0001 || lng.abs() > 0.0001) {
                out.latitude = lat;
                out.longitude = lng;
              }
            }
          }
          // Motion Photo / Live Photo detection from XMP
          if (!out.isMotionPhoto) {
            // Google Camera: GCamera:MicroVideoOffset="<N>" (offset from end of file)
            final microOffsetM = RegExp(r'(?:GCamera:)?MicroVideoOffset[=>"' "'" r'\s]+(\d+)').firstMatch(xmpText);
            if (microOffsetM != null) {
              final offsetFromEnd = int.tryParse(microOffsetM.group(1)!);
              if (offsetFromEnd != null && offsetFromEnd > 0 && offsetFromEnd < bytes.length) {
                out.isMotionPhoto = true;
                out.motionVideoOffset = bytes.length - offsetFromEnd;
              }
            }
            // Google/Samsung: GCamera:MotionPhoto="1" or MotionPhoto="1" or MicroVideo="1"
            if (!out.isMotionPhoto) {
              final hasMotionTag = RegExp(r'(?:GCamera:)?MotionPhoto[=>"' "'" r'\s]+1').hasMatch(xmpText) ||
                  RegExp(r'(?:GCamera:)?MicroVideo[=>"' "'" r'\s]+1').hasMatch(xmpText);
              if (hasMotionTag) {
                out.isMotionPhoto = true;
                // Try to find video length from Container:Item entries
                final itemLenM = RegExp(r'(?:Item:Length|MicroVideoOffset)[=>"' "'" r'\s]+(\d+)').firstMatch(xmpText);
                if (itemLenM != null) {
                  final val = int.tryParse(itemLenM.group(1)!);
                  if (val != null && val > 0 && val < bytes.length) {
                    out.motionVideoOffset = bytes.length - val;
                  }
                }
              }
            }
          }
        }
      }
    } else if (marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC) {
      // SOF frame header: length(2), precision(1), height(2), width(2)
      if (segLen >= 7 && out.width == 0 && out.height == 0) {
        out.height = bd.getUint16(pos + 3, Endian.big);
        out.width = bd.getUint16(pos + 5, Endian.big);
      }
    }
    pos += segLen;
  }
  if (out.width > 0 && out.height > 0 && (orientation >= 5 && orientation <= 8)) {
    final tmp = out.width;
    out.width = out.height;
    out.height = tmp;
  }
  return out;
}

int? _parseTiffIntoOut(Uint8List bytes, ByteData bd, int tiffStart, int segEnd, _ParsedJpeg out) {
  if (tiffStart + 8 > segEnd) return null;
  Endian endian;
  if (bytes[tiffStart] == 0x49 && bytes[tiffStart + 1] == 0x49) {
    endian = Endian.little;
  } else if (bytes[tiffStart] == 0x4D && bytes[tiffStart + 1] == 0x4D) {
    endian = Endian.big;
  } else {
    return null;
  }
  if (bd.getUint16(tiffStart + 2, endian) != 0x002A) return null;
  final ifd0Rel = bd.getUint32(tiffStart + 4, endian);
  final ifd0Tags = _readIfdTags(bytes, bd, tiffStart, segEnd, endian, tiffStart + ifd0Rel);

  final make = ifd0Tags[0x010F]?.asciiValue;
  final model = ifd0Tags[0x0110]?.asciiValue;
  if (make != null && make.isNotEmpty) out.exif['make'] = make;
  if (model != null && model.isNotEmpty) out.exif['model'] = model;
  final orientation = ifd0Tags[0x0112]?.uintValue;
  if (orientation != null) out.exif['orientation'] = orientation;

  final exifPtr = ifd0Tags[0x8769]?.uintValue;
  if (exifPtr != null) {
    final exifTags = _readIfdTags(bytes, bd, tiffStart, segEnd, endian, tiffStart + exifPtr);
    out.capturedAt = _parseExifDateString(exifTags[0x9003]?.asciiValue) ??
        _parseExifDateString(exifTags[0x9004]?.asciiValue);
    final lens = exifTags[0xA434]?.asciiValue;
    if (lens != null && lens.isNotEmpty) out.exif['lens_model'] = lens;
  }
  out.capturedAt ??= _parseExifDateString(ifd0Tags[0x0132]?.asciiValue);

  final gpsPtr = ifd0Tags[0x8825]?.uintValue;
  if (gpsPtr != null) {
    final gpsTags = _readIfdTags(bytes, bd, tiffStart, segEnd, endian, tiffStart + gpsPtr);
    final latRef = (gpsTags[0x0001]?.asciiValue ?? 'N').toUpperCase();
    final lngRef = (gpsTags[0x0003]?.asciiValue ?? 'E').toUpperCase();
    final latVals = gpsTags[0x0002]?.rationals;
    final lngVals = gpsTags[0x0004]?.rationals;
    if (latVals != null && latVals.length >= 3 && lngVals != null && lngVals.length >= 3) {
      var lat = latVals[0] + latVals[1] / 60.0 + latVals[2] / 3600.0;
      var lng = lngVals[0] + lngVals[1] / 60.0 + lngVals[2] / 3600.0;
      if (latRef == 'S') lat = -lat;
      if (lngRef == 'W') lng = -lng;
      if (lat >= -90 && lat <= 90 && lng >= -180 && lng <= 180 && (lat.abs() > 0.0001 || lng.abs() > 0.0001)) {
        out.latitude = lat;
        out.longitude = lng;
      }
    }
  }
  return orientation;
}

class _TiffTagVal {
  final int? uintValue;
  final String? asciiValue;
  final List<double>? rationals;
  const _TiffTagVal({this.uintValue, this.asciiValue, this.rationals});
}

Map<int, _TiffTagVal> _readIfdTags(
  Uint8List bytes,
  ByteData bd,
  int tiffStart,
  int segEnd,
  Endian endian,
  int ifdStart,
) {
  final result = <int, _TiffTagVal>{};
  if (ifdStart < tiffStart || ifdStart + 2 > segEnd) return result;
  final count = bd.getUint16(ifdStart, endian);
  var entry = ifdStart + 2;
  for (var i = 0; i < count && entry + 12 <= segEnd; i++, entry += 12) {
    final tag = bd.getUint16(entry, endian);
    final type = bd.getUint16(entry + 2, endian);
    final valCount = bd.getUint32(entry + 4, endian);
    if (type == 3 && valCount == 1) {
      result[tag] = _TiffTagVal(uintValue: bd.getUint16(entry + 8, endian));
    } else if (type == 4 && valCount == 1) {
      result[tag] = _TiffTagVal(uintValue: bd.getUint32(entry + 8, endian));
    } else if (type == 2 && valCount > 0 && valCount <= 64) {
      final strStart = valCount <= 4 ? (entry + 8) : (tiffStart + bd.getUint32(entry + 8, endian));
      if (strStart >= tiffStart && strStart + valCount <= segEnd) {
        final raw = ascii.decode(bytes.sublist(strStart, strStart + valCount), allowInvalid: true);
        result[tag] = _TiffTagVal(asciiValue: raw.replaceAll('\x00', '').trim());
      }
    } else if ((type == 5 || type == 10) && valCount > 0 && valCount <= 8) {
      final ratStart = tiffStart + bd.getUint32(entry + 8, endian);
      if (ratStart >= tiffStart && ratStart + valCount * 8 <= segEnd) {
        final vals = <double>[];
        for (var r = 0; r < valCount; r++) {
          if (type == 10) {
            final num = bd.getInt32(ratStart + r * 8, endian);
            final den = bd.getInt32(ratStart + r * 8 + 4, endian);
            vals.add(den == 0 ? 0.0 : num / den);
          } else {
            final num = bd.getUint32(ratStart + r * 8, endian);
            final den = bd.getUint32(ratStart + r * 8 + 4, endian);
            vals.add(den == 0 ? 0.0 : num / den);
          }
        }
        result[tag] = _TiffTagVal(rationals: vals);
      }
    }
  }
  return result;
}

DateTime? _parseExifDateString(String? raw) {
  if (raw == null || raw.length < 19) return null;
  final m = RegExp(r'^(\d{4})[:\-](\d{2})[:\-](\d{2})[ T](\d{2}):(\d{2}):(\d{2})').firstMatch(raw);
  if (m == null) return null;
  final year = int.parse(m.group(1)!);
  final month = int.parse(m.group(2)!);
  final day = int.parse(m.group(3)!);
  final hour = int.parse(m.group(4)!);
  final min = int.parse(m.group(5)!);
  final sec = int.parse(m.group(6)!);
  if (year < 1980 || year > 2100 || month < 1 || month > 12 || day < 1 || day > 31) {
    return null;
  }
  return DateTime(year, month, day, hour, min, sec).toUtc();
}

(int, int) _parseWebpDimensions(Uint8List bytes) {
  if (bytes.length < 30) return (0, 0);
  final chunk = ascii.decode(bytes.sublist(12, 16), allowInvalid: true);
  if (chunk == 'VP8X' && bytes.length >= 30) {
    final w = 1 + (bytes[24] | (bytes[25] << 8) | (bytes[26] << 16));
    final h = 1 + (bytes[27] | (bytes[28] << 8) | (bytes[29] << 16));
    return (w, h);
  }
  if (chunk == 'VP8L' && bytes.length >= 25) {
    final b0 = bytes[21];
    final b1 = bytes[22];
    final b2 = bytes[23];
    final b3 = bytes[24];
    final w = 1 + (((b1 & 0x3F) << 8) | b0);
    final h = 1 + (((b3 & 0x0F) << 10) | (b2 << 2) | ((b1 & 0xC0) >> 6));
    return (w, h);
  }
  if (chunk == 'VP8 ' && bytes.length >= 30) {
    final bd = ByteData.sublistView(bytes);
    final w = bd.getUint16(26, Endian.little) & 0x3FFF;
    final h = bd.getUint16(28, Endian.little) & 0x3FFF;
    return (w, h);
  }
  return (0, 0);
}

class _ParsedBmff {
  DateTime? capturedAt;
  int width = 0;
  int height = 0;
  int durationMs = 0;
  String format = 'MP4';
  String mimeType = 'video/mp4';
  double? latitude;
  double? longitude;
  final Map<String, dynamic> exif = {};
}

_ParsedBmff _parseIsoBmffMetadata(Uint8List bytes) {
  final out = _ParsedBmff();
  final bd = ByteData.sublistView(bytes);
  if (bytes.length >= 12 && ascii.decode(bytes.sublist(4, 8), allowInvalid: true) == 'ftyp') {
    final brand = ascii.decode(bytes.sublist(8, 12), allowInvalid: true).trim();
    if (brand == 'qt') {
      out.format = 'MOV';
      out.mimeType = 'video/quicktime';
    } else if (brand == 'heic' || brand == 'heix' || brand == 'heim' || brand == 'heis') {
      out.format = 'HEIC';
      out.mimeType = 'image/heic';
    } else if (brand == 'mif1' || brand == 'msf1' || brand == 'heif') {
      out.format = 'HEIF';
      out.mimeType = 'image/heif';
    }
  }
  _scanBmffRange(bytes, bd, 0, bytes.length, 0, out);

  // Scan embedded Exif (common in HEIC/HEIF) or ©xyz ISO-6709 GPS (common in MP4/MOV)
  final scanLimit = math.min(bytes.length, 1024 * 1024);
  if (out.latitude == null || out.longitude == null || out.capturedAt == null) {
    for (var i = 0; i + 14 <= scanLimit; i++) {
      if (bytes[i] == 0x45 &&
          bytes[i + 1] == 0x78 &&
          bytes[i + 2] == 0x69 &&
          bytes[i + 3] == 0x66 &&
          bytes[i + 4] == 0x00 &&
          bytes[i + 5] == 0x00) {
        final jpgTmp = _ParsedJpeg();
        _parseTiffIntoOut(bytes, bd, i + 6, math.min(bytes.length, i + 6 + 65536), jpgTmp);
        out.capturedAt ??= jpgTmp.capturedAt;
        if (jpgTmp.latitude != null && jpgTmp.longitude != null) {
          out.latitude = jpgTmp.latitude;
          out.longitude = jpgTmp.longitude;
        }
        out.exif.addAll(jpgTmp.exif);
        break;
      }
    }
  }
  if (out.latitude == null || out.longitude == null) {
    for (var i = 0; i + 12 <= bytes.length; i++) {
      if (bytes[i] == 0xA9 && bytes[i + 1] == 0x78 && bytes[i + 2] == 0x79 && bytes[i + 3] == 0x7A) {
        final end = math.min(bytes.length, i + 64);
        final snippet = ascii.decode(bytes.sublist(i + 4, end), allowInvalid: true);
        final m = RegExp(r'([+-]\d{1,3}\.\d+)([+-]\d{1,3}\.\d+)').firstMatch(snippet);
        if (m != null) {
          final lat = double.tryParse(m.group(1)!);
          final lng = double.tryParse(m.group(2)!);
          if (lat != null && lng != null && lat >= -90 && lat <= 90 && lng >= -180 && lng <= 180 && (lat.abs() > 0.0001 || lng.abs() > 0.0001)) {
            out.latitude = lat;
            out.longitude = lng;
            break;
          }
        }
      }
    }
  }
  return out;
}

void _scanBmffRange(Uint8List bytes, ByteData bd, int start, int end, int depth, _ParsedBmff out) {
  if (depth > 4) return;
  var pos = start;
  while (pos + 8 <= end) {
    var boxSize = bd.getUint32(pos, Endian.big);
    final boxType = ascii.decode(bytes.sublist(pos + 4, pos + 8), allowInvalid: true);
    var headerLen = 8;
    if (boxSize == 1) {
      if (pos + 16 > end) break;
      final ext = bd.getUint64(pos + 8, Endian.big);
      if (ext < 16 || ext > 0x7FFFFFFF) break;
      boxSize = ext;
      headerLen = 16;
    } else if (boxSize == 0) {
      boxSize = end - pos;
    }
    if (boxSize < headerLen || pos + boxSize > end) break;

    final contentStart = pos + headerLen;
    final boxEnd = pos + boxSize;
    if (boxType == 'moov' || boxType == 'trak' || boxType == 'udta') {
      _scanBmffRange(bytes, bd, contentStart, boxEnd, depth + 1, out);
    } else if (boxType == 'meta' && contentStart + 4 < boxEnd) {
      _scanBmffRange(bytes, bd, contentStart + 4, boxEnd, depth + 1, out);
    } else if (boxType == 'mvhd' && contentStart + 8 <= boxEnd) {
      final version = bytes[contentStart];
      int? creationSecs;
      if (version == 0 && contentStart + 20 <= boxEnd) {
        creationSecs = bd.getUint32(contentStart + 4, Endian.big);
        final timescale = bd.getUint32(contentStart + 12, Endian.big);
        final dur = bd.getUint32(contentStart + 16, Endian.big);
        if (timescale > 0 && dur > 0) {
          out.durationMs = ((dur * 1000) / timescale).round();
        }
      } else if (version == 1 && contentStart + 32 <= boxEnd) {
        creationSecs = bd.getUint64(contentStart + 4, Endian.big);
        final timescale = bd.getUint32(contentStart + 20, Endian.big);
        final dur = bd.getUint64(contentStart + 24, Endian.big);
        if (timescale > 0 && dur > 0) {
          out.durationMs = ((dur * 1000) / timescale).round();
        }
      } else if (version == 0 && contentStart + 8 <= boxEnd) {
        creationSecs = bd.getUint32(contentStart + 4, Endian.big);
      }
      if (creationSecs != null && creationSecs > 0 && out.capturedAt == null) {
        final dt = DateTime.utc(1904, 1, 1).add(Duration(seconds: creationSecs));
        if (dt.year >= 1990 && dt.year <= 2100) {
          out.capturedAt = dt;
        }
      }
    } else if (boxType == 'tkhd') {
      final version = bytes[contentStart];
      final whOff = version == 1 ? contentStart + 88 : contentStart + 76;
      if (whOff + 8 <= boxEnd) {
        final w = bd.getUint32(whOff, Endian.big) >> 16;
        final h = bd.getUint32(whOff + 4, Endian.big) >> 16;
        if (w > 0 && h > 0 && w * h > out.width * out.height) {
          out.width = w;
          out.height = h;
        }
      }
    }
    pos = boxEnd;
  }
}
