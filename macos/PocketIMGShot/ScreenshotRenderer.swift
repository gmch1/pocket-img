import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import libwebp

enum ScreenshotRenderer {
    enum Output {
        case local
        case upload
    }

    private static let maxPixels: CGFloat = 19_000_000
    private static let maxPayloadBytes = 24 * 1024 * 1024
    private static let webPQuality = 0.82

    static func render(
        screenshot: CGImage,
        viewBounds: CGRect,
        selection: CGRect,
        annotations: [Annotation],
        output: Output = .local
    ) throws -> UploadPayload {
        guard viewBounds.width > 0, viewBounds.height > 0,
              selection.width > 0, selection.height > 0 else {
            throw CaptureError.imageEncodingFailed
        }

        let scaleX = CGFloat(screenshot.width) / viewBounds.width
        let scaleY = CGFloat(screenshot.height) / viewBounds.height
        let imageBounds = CGRect(
            x: 0,
            y: 0,
            width: CGFloat(screenshot.width),
            height: CGFloat(screenshot.height)
        )
        let pixelSelection = CGRect(
            x: floor(selection.minX * scaleX),
            y: floor(selection.minY * scaleY),
            width: ceil(selection.width * scaleX),
            height: ceil(selection.height * scaleY)
        ).intersection(imageBounds).integral
        guard pixelSelection.width > 0, pixelSelection.height > 0,
              let cropped = screenshot.cropping(to: pixelSelection) else {
            throw CaptureError.imageEncodingFailed
        }

        let sourcePixels = CGFloat(cropped.width) * CGFloat(cropped.height)
        let outputScale = min(1, sqrt(maxPixels / max(sourcePixels, 1)))
        let outputWidth = max(1, Int(CGFloat(cropped.width) * outputScale))
        let outputHeight = max(1, Int(CGFloat(cropped.height) * outputScale))
        let bytesPerRow = outputWidth * 4
        var rgbaBuffer = [UInt8](repeating: 0, count: bytesPerRow * outputHeight)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw CaptureError.imageEncodingFailed
        }

        var rendered = false
        var localImage: CGImage?
        rgbaBuffer.withUnsafeMutableBytes { buffer in
            guard let baseAddress = buffer.baseAddress,
                  let context = CGContext(
                    data: baseAddress,
                    width: outputWidth,
                    height: outputHeight,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue
                        | CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return
            }

            context.interpolationQuality = .high
            let outputRect = CGRect(
                x: 0,
                y: 0,
                width: CGFloat(outputWidth),
                height: CGFloat(outputHeight)
            )
            context.draw(cropped, in: outputRect)

            let annotationScaleX = CGFloat(outputWidth) / selection.width
            let annotationScaleY = CGFloat(outputHeight) / selection.height
            context.setLineCap(.round)
            context.setLineJoin(.round)
            for annotation in annotations {
                draw(
                    annotation,
                    in: context,
                    selection: selection,
                    scaleX: annotationScaleX,
                    scaleY: annotationScaleY,
                    outputHeight: CGFloat(outputHeight)
                )
            }
            rendered = true
            if output != .upload {
                localImage = context.makeImage()
            }
        }
        guard rendered else {
            throw CaptureError.imageEncodingFailed
        }

        if output == .upload,
           let webP = encodeWebP(
                rgbaPixels: rgbaBuffer,
                width: outputWidth,
                height: outputHeight,
                bytesPerRow: bytesPerRow
           ),
           webP.count <= maxPayloadBytes {
            return UploadPayload(
                data: webP,
                fileName: "screenshot.webp",
                contentType: "image/webp",
                displaySize: selection.size
            )
        }
        let image: CGImage?
        if let localImage {
            image = localImage
        } else {
            image = rgbaBuffer.withUnsafeMutableBytes { buffer in
                guard let baseAddress = buffer.baseAddress,
                      let context = CGContext(
                        data: baseAddress,
                        width: outputWidth,
                        height: outputHeight,
                        bitsPerComponent: 8,
                        bytesPerRow: bytesPerRow,
                        space: colorSpace,
                        bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue
                            | CGImageAlphaInfo.premultipliedLast.rawValue
                      ) else {
                    return nil
                }
                return context.makeImage()
            }
        }
        guard let image else {
            throw CaptureError.imageEncodingFailed
        }
        if let png = encode(image, type: .png, properties: [:]), png.count <= maxPayloadBytes {
            return UploadPayload(
                data: png,
                fileName: "screenshot.png",
                contentType: "image/png",
                displaySize: selection.size
            )
        }
        guard let jpeg = encode(
            image,
            type: .jpeg,
            properties: [kCGImageDestinationLossyCompressionQuality: 0.88]
        ), jpeg.count <= maxPayloadBytes else {
            throw CaptureError.imageEncodingFailed
        }
        return UploadPayload(
            data: jpeg,
            fileName: "screenshot.jpg",
            contentType: "image/jpeg",
            displaySize: selection.size
        )
    }

    private static func draw(
        _ annotation: Annotation,
        in context: CGContext,
        selection: CGRect,
        scaleX: CGFloat,
        scaleY: CGFloat,
        outputHeight: CGFloat
    ) {
        func outputPoint(_ point: CGPoint) -> CGPoint {
            CGPoint(
                x: (point.x - selection.minX) * scaleX,
                y: outputHeight - (point.y - selection.minY) * scaleY
            )
        }

        switch annotation.tool {
        case .rectangle:
            context.setStrokeColor(annotation.color.cgColor)
            context.setLineWidth(max(1, annotation.resolvedStyleSize * min(scaleX, scaleY)))
            context.stroke(CGRect.between(outputPoint(annotation.start), outputPoint(annotation.end)))
        case .arrow:
            context.setStrokeColor(annotation.color.cgColor)
            context.setLineWidth(max(1, annotation.resolvedStyleSize * min(scaleX, scaleY)))
            let start = outputPoint(annotation.start)
            let end = outputPoint(annotation.end)
            let headLength = max(
                14,
                max(14, annotation.resolvedStyleSize * 4) * min(scaleX, scaleY)
            )
            let angle = atan2(end.y - start.y, end.x - start.x)
            let spread = CGFloat.pi / 7
            let first = CGPoint(
                x: end.x - headLength * cos(angle - spread),
                y: end.y - headLength * sin(angle - spread)
            )
            let second = CGPoint(
                x: end.x - headLength * cos(angle + spread),
                y: end.y - headLength * sin(angle + spread)
            )
            context.beginPath()
            context.move(to: start)
            context.addLine(to: end)
            context.move(to: first)
            context.addLine(to: end)
            context.addLine(to: second)
            context.strokePath()
        case .text:
            guard let value = annotation.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else {
                return
            }
            let fontSize = max(8, annotation.resolvedStyleSize * min(scaleX, scaleY))
            let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold) as CTFont
            guard let attributed = CFAttributedStringCreate(
                nil,
                value as CFString,
                [
                    kCTFontAttributeName: font,
                    kCTForegroundColorAttributeName: annotation.color.cgColor,
                ] as CFDictionary
            ) else {
                return
            }
            let line = CTLineCreateWithAttributedString(attributed)
            let origin = outputPoint(annotation.start)
            context.saveGState()
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: origin.x, y: origin.y - CTFontGetAscent(font))
            CTLineDraw(line, context)
            context.restoreGState()
        }
    }

    private static func encode(
        _ image: CGImage,
        type: UTType,
        properties: [CFString: Any]
    ) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            type.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    private static func encodeWebP(
        rgbaPixels: [UInt8],
        width: Int,
        height: Int,
        bytesPerRow: Int
    ) -> Data? {
        guard width > 0, height > 0,
              width <= Int(Int32.max), height <= Int(Int32.max),
              width <= Int(Int32.max) / 4 else {
            return nil
        }

        var encodedBytes: UnsafeMutablePointer<UInt8>?
        let encodedSize = rgbaPixels.withUnsafeBytes { buffer -> Int in
            guard let baseAddress = buffer.bindMemory(to: UInt8.self).baseAddress else {
                return 0
            }
            return WebPEncodeRGBA(
                baseAddress,
                Int32(width),
                Int32(height),
                Int32(bytesPerRow),
                Float(webPQuality * 100),
                &encodedBytes
            )
        }
        guard encodedSize > 0, let encodedBytes else { return nil }
        defer { WebPFree(encodedBytes) }
        return Data(bytes: encodedBytes, count: encodedSize)
    }
}
