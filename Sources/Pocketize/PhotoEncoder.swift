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

        // Multi-image HEIF files can mark any image as the primary one.
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
        let width = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let longEdge = max(width, height)
        guard longEdge > 0 else { throw Failure("Couldn't read image size") }
        let target = min(settings.photoSize.maxEdge ?? longEdge, longEdge)

        // Decoding via the thumbnail API scales while decoding (RAW included) and
        // applies the EXIF orientation, so the output is stored upright.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: target,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
            throw Failure("Couldn't decode image")
        }

        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.heic.identifier as CFString, 1, nil) else {
            throw Failure("HEIC encoding isn't available")
        }
        let destOptions = [kCGImageDestinationLossyCompressionQuality: quality(settings.quality)] as CFDictionary
        if let metadata = metadata(from: source, index: index, image: image) {
            CGImageDestinationAddImageAndMetadata(dest, image, metadata, destOptions)
        } else {
            CGImageDestinationAddImage(dest, image, destOptions)
        }
        guard CGImageDestinationFinalize(dest) else { throw Failure("Couldn't write HEIC") }
    }

    /// All source metadata (EXIF, GPS, IPTC, XMP, …), corrected for the re-rendered pixels.
    private static func metadata(from source: CGImageSource, index: Int, image: CGImage) -> CGImageMetadata? {
        guard let original = CGImageSourceCopyMetadataAtIndex(source, index, nil),
              let meta = CGImageMetadataCreateMutableCopy(original)
        else { return nil }
        let set = { (dictionary: CFString, key: CFString, value: Any) in
            _ = CGImageMetadataSetValueMatchingImageProperty(meta, dictionary, key, value as CFTypeRef)
        }
        // Pixels were rotated upright during decode.
        set(kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFOrientation, 1)
        set(kCGImagePropertyExifDictionary, kCGImagePropertyExifPixelXDimension, image.width)
        set(kCGImagePropertyExifDictionary, kCGImagePropertyExifPixelYDimension, image.height)
        return meta
    }
}
