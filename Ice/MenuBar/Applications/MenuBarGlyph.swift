//
//  MenuBarGlyph.swift
//  Ice
//

import CoreGraphics
import Foundation

/// Extract a status glyph from a composited menu bar. The blurred background
/// can vary horizontally. Sample both edges of each column, not adjacent icons.
enum MenuBarGlyph {
    static func extract(from crop: CGImage) -> CGImage? {
        let width = crop.width
        let height = crop.height
        guard
            width > 1, height > 3,
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ),
            let data = context.data
        else {
            return nil
        }
        context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.bindMemory(to: UInt8.self, capacity: context.bytesPerRow * height)
        var ink = 0
        for x in 0..<width {
            let top = x * 4 + context.bytesPerRow
            let bottom = x * 4 + (height - 2) * context.bytesPerRow
            let background = (0..<3).map { (Int(pixels[top + $0]) + Int(pixels[bottom + $0])) / 2 }
            for y in 0..<height {
                let index = y * context.bytesPerRow + x * 4
                var difference = 0
                for c in 0..<3 {
                    difference = max(difference, abs(Int(pixels[index + c]) - background[c]))
                }
                let alpha = min(255, max(0, (difference - 10) * 4))
                if alpha > 128 {
                    ink += 1
                }
                for c in 0..<3 {
                    pixels[index + c] = UInt8(Int(pixels[index + c]) * alpha / 255)
                }
                pixels[index + 3] = UInt8(alpha)
            }
        }
        // Empty, highlighted or obstructed crops should keep the app icon.
        guard ink > 4, ink < width * height * 3 / 4 else {
            return nil
        }
        return context.makeImage()
    }
}
