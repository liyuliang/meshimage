import 'dart:typed_data';
import 'package:photo_manager/photo_manager.dart';

class ExtractedLocalThumbnails {
  final Uint8List? thumbSm;
  final Uint8List? thumbMd;

  const ExtractedLocalThumbnails({this.thumbSm, this.thumbMd});
}

/// Extracts both small (360px) and medium (960px) JPEG thumbnails via native
/// MediaStore / Photos framework so HEIC, RAW, and video covers are available
/// without server-side transcoding.
Future<ExtractedLocalThumbnails> extractLocalThumbnails(AssetEntity entity) async {
  Uint8List? sm;
  Uint8List? md;
  try {
    sm = await entity.thumbnailDataWithSize(const ThumbnailSize.square(360), quality: 80);
  } catch (_) {}
  try {
    md = await entity.thumbnailDataWithSize(const ThumbnailSize.square(960), quality: 82);
  } catch (_) {}
  return ExtractedLocalThumbnails(thumbSm: sm, thumbMd: md);
}
