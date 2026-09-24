import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Converts photos (JPEG, PNG, camera RAW, …) to HEIC with ImageIO, keeping EXIF/GPS.
enum PhotoEncoder {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func quality(_ q: Quality) -> Double {
        switch q {
        case .high: 0.9
        case .balanced: 0.8
        case .small: 0.65
        }
    }

    static func encode(src: URL, out: URL, settings: EncodeSettings) throws {
        guard let source = CGImageSourceCreateWithURL(src as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0
        else { throw Failure("Couldn't open image") }

        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let width = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let longEdge = max(width, height)
        guard longEdge > 0 else { throw Failure("Couldn't read image size") }
        let target = min(settings.photoSize.maxEdge ?? longEdge, longEdge)

        // Decoding via the thumbnail API scales during decode (cheap even for 50 MP RAW)
        // and applies the EXIF orientation, so the output is stored upright.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: target,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw Failure("Couldn't decode image")
        }

        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.heic.identifier as CFString, 1, nil) else {
            throw Failure("HEIC encoding isn't available")
        }
        CGImageDestinationAddImage(dest, image, metadata(from: props, image: image, quality: quality(settings.quality)) as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw Failure("Couldn't write HEIC") }
    }

    /// Source metadata minus anything that no longer matches the re-rendered pixels.
    private static func metadata(from props: [CFString: Any], image: CGImage, quality: Double) -> [CFString: Any] {
        var meta: [CFString: Any] = [:]
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary,
                    kCGImagePropertyTIFFDictionary, kCGImagePropertyExifAuxDictionary] {
            if let dict = props[key] { meta[key] = dict }
        }
        // Pixels were rotated upright during decode.
        meta[kCGImagePropertyOrientation] = 1
        if var tiff = meta[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            meta[kCGImagePropertyTIFFDictionary] = tiff
        }
        if var exif = meta[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = image.width
            exif[kCGImagePropertyExifPixelYDimension] = image.height
            meta[kCGImagePropertyExifDictionary] = exif
        }
        meta[kCGImageDestinationLossyCompressionQuality] = quality
        return meta
    }
}
