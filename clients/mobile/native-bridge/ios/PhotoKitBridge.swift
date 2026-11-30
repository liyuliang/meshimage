import Photos

/// Native iOS PhotoKit bridge for scanning Live Photos and Screenshots.
final class PhotoKitBridge {
    func extractMetadata(asset: PHAsset) -> [String: Any] {
        let isLivePhoto = asset.mediaSubtypes.contains(.photoLive)
        let isScreenshot = asset.mediaSubtypes.contains(.photoScreenshot)
        return [
            "localIdentifier": asset.localIdentifier,
            "isLivePhoto": isLivePhoto,
            "isScreenshot": isScreenshot,
            "pixelWidth": asset.pixelWidth,
            "pixelHeight": asset.pixelHeight,
            "creationDate": asset.creationDate?.timeIntervalSince1970 ?? 0
        ]
    }
}
