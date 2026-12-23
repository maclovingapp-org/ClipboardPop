import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Bounded ImageIO helpers. Dimensions come from the image header before anything is decoded,
/// so oversized images (including decompression bombs that are tiny on disk) are rejected early.
public enum ImageProcessing {
    public struct Inspection: Sendable, Equatable {
        public var pixelWidth: Int
        public var pixelHeight: Int
        public var hasAlpha: Bool
    }

    public enum Failure: Error, Equatable {
        case unreadable
        case tooLarge
    }

    public static let thumbnailMaxPixelSize = 360

    private static func source(_ data: Data) -> CGImageSource? {
        CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    /// Reads header properties only.
    public static func inspect(_ data: Data, maxPixels: Int, maxDimension: Int) throws(Failure) -> Inspection {
        guard let src = source(data), CGImageSourceGetCount(src) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, [kCGImageSourceShouldCache: false] as CFDictionary) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0
        else { throw .unreadable }
        guard width <= maxDimension, height <= maxDimension, width.multipliedReportingOverflow(by: height).partialValue <= maxPixels
        else { throw .tooLarge }
        let alpha = (props[kCGImagePropertyHasAlpha] as? NSNumber)?.boolValue ?? false
        return Inspection(pixelWidth: width, pixelHeight: height, hasAlpha: alpha)
    }

    /// A small preview image (PNG when it has transparency, otherwise JPEG), never larger than `maxPixelSize`.
    public static func thumbnail(from data: Data, hasAlpha: Bool, maxPixelSize: Int = thumbnailMaxPixelSize) -> Data? {
        guard let src = source(data) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
        return encode(image, as: hasAlpha ? .png : .jpeg, quality: 0.82)
    }

    /// Decodes a small image directly at display size (ImageIO subsamples where the format allows).
    public static func downsample(_ data: Data, maxPixelSize: Int) -> CGImage? {
        guard let src = source(data) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
    }

    /// LZW-compressed TIFF for apps that only accept TIFF (lossless, far smaller than raw TIFF).
    public static func tiffData(fromPNG data: Data) -> Data? {
        guard let src = source(data), let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        return encode(image, as: .tiff, quality: nil, extra: [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5]])
    }

    /// Converts (uncompressed) TIFF to PNG and makes the thumbnail from the same single decode.
    public static func pngAndThumbnail(fromTIFF data: Data, hasAlpha: Bool) -> (png: Data, thumbnail: Data?)? {
        guard let src = source(data), let image = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
              let png = encode(image, as: .png, quality: nil) else { return nil }
        return (png, scaledThumbnail(of: image, hasAlpha: hasAlpha))
    }

    static func scaledThumbnail(of image: CGImage, hasAlpha: Bool, maxPixelSize: Int = thumbnailMaxPixelSize) -> Data? {
        let scale = min(1, Double(maxPixelSize) / Double(max(image.width, image.height)))
        let width = max(1, Int(Double(image.width) * scale)), height = max(1, Int(Double(image.height) * scale))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: (hasAlpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let small = ctx.makeImage() else { return nil }
        return encode(small, as: hasAlpha ? .png : .jpeg, quality: 0.82)
    }

    static func encode(_ image: CGImage, as type: UTType, quality: Double?, extra: [CFString: Any] = [:]) -> Data? {
        let output = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(output as CFMutableData, type.identifier as CFString, 1, nil) else { return nil }
        var props: [CFString: Any] = extra
        if let quality { props[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return output as Data
    }
}
