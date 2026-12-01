import 'dart:convert';
import 'dart:typed_data';
import 'package:photo_manager/photo_manager.dart';

/// Pure-Dart extractor for original media creation timestamps embedded in
/// JPEG EXIF (`DateTimeOriginal` / `DateTimeDigitized` / `DateTime`) or
/// MP4/MOV (`moov/mvhd` creation_time) headers.
DateTime? extractMediaCreationTime(Uint8List bytes, {String? mediaType}) {
  if (bytes.length < 12) return null;
  final mt = (mediaType ?? '').toLowerCase();
  if (bytes[0] == 0xFF && bytes[1] == 0xD8) {
    final exifDt = _extractJpegExifDateTime(bytes);
    if (exifDt != null) return exifDt;
  }
  if (mt == 'video' || _looksLikeIsoBmff(bytes)) {
    final mp4Dt = _extractIsoBmffCreationTime(bytes);
    if (mp4Dt != null) return mp4Dt;
  }
  return null;
}

/// Resolves the best-known creation timestamp of a local [AssetEntity] and its bytes:
/// 1) Embedded EXIF / MP4 `mvhd` creation timestamp
/// 2) OS MediaStore / PhotoKit `entity.createDateTime`
/// 3) `entity.modifiedDateTime`
/// 4) Underlying `originFile.lastModified()`
Future<DateTime?> resolveAssetCreationTime(AssetEntity entity, Uint8List bytes) async {
  final embedded = extractMediaCreationTime(
    bytes,
    mediaType: entity.type == AssetType.video ? 'video' : 'photo',
  );
  if (embedded != null) return embedded;

  final created = entity.createDateTime;
  if (_isValidMediaDate(created)) return created.toUtc();

  final modified = entity.modifiedDateTime;
  if (_isValidMediaDate(modified)) return modified.toUtc();

  try {
    final file = await entity.originFile;
    if (file != null) {
      final statTime = await file.lastModified();
      if (_isValidMediaDate(statTime)) return statTime.toUtc();
    }
  } catch (_) {}

  return null;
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

bool _looksLikeIsoBmff(Uint8List bytes) {
  if (bytes.length < 8) return false;
  final tag = ascii.decode(bytes.sublist(4, 8), allowInvalid: true);
  return tag == 'ftyp' || tag == 'moov' || tag == 'mdat' || tag == 'free' || tag == 'wide';
}

DateTime? _extractJpegExifDateTime(Uint8List bytes) {
  final bd = ByteData.sublistView(bytes);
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
    if (marker == 0xD9 || marker == 0xDA) break; // EOI or SOS
    if (marker == 0x00 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
      continue;
    }
    if (pos + 2 > bytes.length) break;
    final segLen = bd.getUint16(pos, Endian.big);
    if (segLen < 2 || pos + segLen > bytes.length) break;

    if (marker == 0xE1 && segLen >= 10) {
      final headerStart = pos + 2;
      if (bytes[headerStart] == 0x45 && // E
          bytes[headerStart + 1] == 0x78 && // x
          bytes[headerStart + 2] == 0x69 && // i
          bytes[headerStart + 3] == 0x66 && // f
          bytes[headerStart + 4] == 0x00 &&
          bytes[headerStart + 5] == 0x00) {
        final dt = _parseTiffForExifDate(bytes, bd, headerStart + 6, pos + segLen);
        if (dt != null) return dt;
      }
    }
    pos += segLen;
  }
  return null;
}

DateTime? _parseTiffForExifDate(Uint8List bytes, ByteData bd, int tiffStart, int segEnd) {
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

  final exifPtr = ifd0Tags[0x8769]?.uintValue;
  if (exifPtr != null) {
    final exifTags = _readIfdTags(bytes, bd, tiffStart, segEnd, endian, tiffStart + exifPtr);
    final orig = _parseExifDateString(exifTags[0x9003]?.asciiValue);
    if (orig != null) return orig;
    final dig = _parseExifDateString(exifTags[0x9004]?.asciiValue);
    if (dig != null) return dig;
  }
  return _parseExifDateString(ifd0Tags[0x0132]?.asciiValue);
}

class _TiffTagVal {
  final int? uintValue;
  final String? asciiValue;
  const _TiffTagVal({this.uintValue, this.asciiValue});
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
    if (type == 4 && valCount == 1) {
      result[tag] = _TiffTagVal(uintValue: bd.getUint32(entry + 8, endian));
    } else if (type == 2 && valCount > 0 && valCount <= 64) {
      final strStart = valCount <= 4 ? (entry + 8) : (tiffStart + bd.getUint32(entry + 8, endian));
      if (strStart >= tiffStart && strStart + valCount <= segEnd) {
        final raw = ascii.decode(bytes.sublist(strStart, strStart + valCount), allowInvalid: true);
        result[tag] = _TiffTagVal(asciiValue: raw.replaceAll('\x00', '').trim());
      }
    }
  }
  return result;
}

DateTime? _parseExifDateString(String? raw) {
  if (raw == null || raw.length < 19) return null;
  // Expected: YYYY:MM:DD HH:MM:SS (optionally with offset/subsec)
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
  final localDt = DateTime(year, month, day, hour, min, sec);
  return localDt.toUtc();
}

DateTime? _extractIsoBmffCreationTime(Uint8List bytes) {
  final bd = ByteData.sublistView(bytes);
  return _scanBmffRange(bytes, bd, 0, bytes.length, false);
}

DateTime? _scanBmffRange(Uint8List bytes, ByteData bd, int start, int end, bool insideMoov) {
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
    if (!insideMoov && boxType == 'moov') {
      final dt = _scanBmffRange(bytes, bd, contentStart, boxEnd, true);
      if (dt != null) return dt;
    } else if (insideMoov && boxType == 'mvhd') {
      if (contentStart + 8 <= boxEnd) {
        final version = bytes[contentStart];
        int? creationSecs;
        if (version == 0 && contentStart + 8 <= boxEnd) {
          creationSecs = bd.getUint32(contentStart + 4, Endian.big);
        } else if (version == 1 && contentStart + 12 <= boxEnd) {
          creationSecs = bd.getUint64(contentStart + 4, Endian.big);
        }
        if (creationSecs != null && creationSecs > 0) {
          final dt = DateTime.utc(1904, 1, 1).add(Duration(seconds: creationSecs));
          if (dt.year >= 1990 && dt.year <= 2100) {
            return dt;
          }
        }
      }
    }
    pos = boxEnd;
  }
  return null;
}
