import 'dart:convert';
import 'dart:typed_data';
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

  if (bytes.length >= 12) {
    if (bytes[0] == 0xFF && bytes[1] == 0xD8) {
      format = 'JPEG';
      mimeType = 'image/jpeg';
      final jpg = _parseJpegMetadata(bytes);
      capturedAt = jpg.capturedAt;
      width = jpg.width;
      height = jpg.height;
      latitude = jpg.latitude;
      longitude = jpg.longitude;
      exif.addAll(jpg.exif);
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
    }
  }

  if (format.isEmpty) {
    final inferred = _inferFormatFromFilename(filename ?? '', mtHint);
    format = inferred.$1;
    mimeType = inferred.$2;
  }

  final locStr = (latitude != null && longitude != null) ? formatCoordinates(latitude, longitude) : '';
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

  // 4. Location GPS: embedded EXIF GPS -> fallback PhotoManager latlngAsync()
  var lat = parsed.latitude;
  var lng = parsed.longitude;
  if (lat == null || lng == null) {
    try {
      final ll = await entity.latlngAsync();
      final lt = ll?.latitude ?? 0.0;
      final lg = ll?.longitude ?? 0.0;
      if (lt.abs() > 0.0001 || lg.abs() > 0.0001) {
        lat = lt;
        lng = lg;
      }
    } catch (_) {}
  }
  final locStr = (lat != null && lng != null) ? formatCoordinates(lat, lng) : parsed.location;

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
  );
}

/// Backward-compatible wrapper used by existing callers that only need creation time.
Future<DateTime?> resolveAssetCreationTime(AssetEntity entity, Uint8List bytes) async {
  return (await resolveAssetMetadata(entity, bytes)).capturedAt;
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
  if (isScreenshot || lowerName.contains('screenshot') || lowerRel.contains('screenshot')) {
    return 'screenshot';
  }
  if (mediaType.toLowerCase() == 'video') {
    return 'video';
  }
  const idcardKeys = ['idcard', 'passport', 'license', 'cert', 'bankcard', '身份证', '护照', '驾驶证', '行驶证', '卡证', '证件'];
  if (idcardKeys.any((k) => lowerName.contains(k) || lowerRel.contains(k))) {
    return 'idcard';
  }
  const docKeys = ['doc', 'scan', 'receipt', 'invoice', 'contract', 'whiteboard', '文档', '扫描', '发票', '合同'];
  if (docKeys.any((k) => lowerName.contains(k) || lowerRel.contains(k))) {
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

String formatCoordinates(double lat, double lng) {
  final ns = lat >= 0 ? 'N' : 'S';
  final ew = lng >= 0 ? 'E' : 'W';
  return '${lat.abs().toStringAsFixed(4)}°$ns, ${lng.abs().toStringAsFixed(4)}°$ew';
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
    } else if (type == 5 && valCount > 0 && valCount <= 8) {
      final ratStart = tiffStart + bd.getUint32(entry + 8, endian);
      if (ratStart >= tiffStart && ratStart + valCount * 8 <= segEnd) {
        final vals = <double>[];
        for (var r = 0; r < valCount; r++) {
          final num = bd.getUint32(ratStart + r * 8, endian);
          final den = bd.getUint32(ratStart + r * 8 + 4, endian);
          vals.add(den == 0 ? 0.0 : num / den);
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
    if (boxType == 'moov' || boxType == 'trak') {
      _scanBmffRange(bytes, bd, contentStart, boxEnd, depth + 1, out);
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
