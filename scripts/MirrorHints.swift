import CoreGraphics
import Foundation

// Inspect the same frame as Vision. Only return geometry, never image data.
enum MirrorHints {
    static func stableButton(_ a: Thumb, _ b: Thumb, x: Double, y: Double) -> Bool {
        let col = Int(x * Double(Thumb.cols)), row = Int(y * Double(Thumb.rows))
        guard col >= 1, col + 1 < Thumb.cols, row >= 2, row + 2 < Thumb.rows else { return false }
        for cy in (row - 2)...(row + 2) {
            for cx in (col - 1)...(col + 1) {
                let index = cy * Thumb.cols + cx
                if abs(Int(a.cells[index]) - Int(b.cells[index])) > 12 { return false }
            }
        }
        return true
    }

    static func json(_ image: CGImage, view: ViewMapping, boxes: [TextBox]) -> String {
        let w = view.width, h = view.height
        guard let gray = Capture.scaled(image, width: w, height: h, gray: true),
              let data = gray.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return "" }
        func pixel(_ x: Int, _ y: Int) -> Int {
            Int(bytes[max(0, min(h - 1, y)) * gray.bytesPerRow + max(0, min(w - 1, x))])
        }
        let marks = boxes.compactMap { box -> Int? in
            guard box.center.x > w / 4, box.text.contains(":") || box.text.contains("：") ||
                box.text.contains("前") || box.text.contains("刚刚") else { return nil }
            let right = Int((box.rect.x + box.rect.w).rounded())
            let y = box.center.y
            // The crossed bell occupies the otherwise blank end of the preview line.
            let scale = max(8, min(18, Int(box.rect.h)))
            let low = y + scale, high = min(h, y + 3 * scale)
            guard low < high else { return y }
            let left = right - scale - 2
            var strokes = 0
            for row in low..<high {
                let bg = pixel(right + 3, row)
                let ink = (left...right).filter { abs(pixel($0, row) - bg) >= 18 }
                if ink.count >= 2 && ink.count < scale { strokes += 1 }
            }
            return strokes >= max(4, scale / 3) ? y : nil
        }
        let back = [0.292, 0.354, 0.375].filter { ratio in
            let x = Int(Double(w) * 0.897), y = Int(Double(h) * ratio)
            return hasChevron(pixel: pixel, x: x, y: y)
        }
        return #""chatTabs":\#(chatTabs(gray, bytes)),"fullWidthChat":\#(fullWidthChat(image)),"rowEdges":"\#(rowEdges(gray, bytes))","greenCenters":\#(greenCenters(image, view, boxes)),"markedY":\#(marks),"backY":\#(back),"#
    }

    private static func hasChevron(pixel: (Int, Int) -> Int, x: Int, y: Int) -> Bool {
        (-3...3).contains { offset in
            let cy = y + offset
            let bg = pixel(x + 10, cy)
            // A left-pointing chevron is open to the right of its vertex; a plus sign has ink there.
            guard abs(pixel(x + 2, cy) - bg) < 60 && abs(pixel(x + 4, cy) - bg) < 60 else { return false }
            let hits = (-7...7).filter { dy in
                let cx = x - 4 + abs(dy)
                let edge = (-2...2).contains { abs(pixel(cx + $0, cy + dy) - bg) > 78 }
                return edge && abs(pixel(cx + 5, cy + dy) - bg) < 60 &&
                    abs(pixel(cx - 5, cy + dy) - bg) < 60
            }
            return hits.count >= 12
        }
    }
}

extension MirrorHints {
    // Suppress messages showing through the translucent navigation bar on Duo.
    // Preserve image dimensions so Vision boxes map back to the original header.
    static func titleLayers(_ crop: CGImage) -> [CGImage] {
        let width = crop.width * 2, height = crop.height * 2
        let space = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width, space: space, bitmapInfo: CGImageAlphaInfo.none.rawValue),
            let buffer = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return [] }
        ctx.interpolationQuality = .high
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
        let source = Array(UnsafeBufferPointer(start: buffer, count: width * height))
        let samples = [width / 20, width / 10, width * 9 / 10, width * 19 / 20].flatMap { sx in
            [height / 4, height / 2, height * 3 / 4].map { sy in Int(source[sy * width + sx]) }
        }.sorted()
        let background = samples[samples.count / 2]
        return [68, 128].compactMap { threshold in
            for y in 0..<height {
                for x in 0..<width {
                    let i = y * width + x
                    let value = Int(source[i])
                    let ink = background < 110 ? 255 - value : value
                    let inBand = y >= height * 18 / 64 && y < height * 56 / 64
                    buffer[i] = inBand ? UInt8(clamping: (ink - threshold) * 5 + 128) : 255
                }
            }
            return ctx.makeImage()
        }
    }
}

extension MirrorHints {
    // Only pass box centers to the app. A green margin on both sides distinguishes
    // an outgoing text bubble from a right-aligned line of an incoming message.
    static func greenCenters(_ image: CGImage, _ view: ViewMapping, _ boxes: [TextBox]) -> [[Int]] {
        let w = view.width, h = view.height
        let flags = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: space, bitmapInfo: flags),
              let pixels = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return [] }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        func green(_ x: Int, _ y: Int) -> Bool {
            guard x >= 0, x < w, y >= 0, y < h else { return false }
            let offset = (y * w + x) * 4
            let r = Int(pixels[offset]), g = Int(pixels[offset + 1]), b = Int(pixels[offset + 2])
            return g > 120 && g - r > 40 && g - b > 45
        }
        return boxes.compactMap { box in
            let left = Int(box.rect.x.rounded()), right = Int((box.rect.x + box.rect.w).rounded())
            let (x, y) = box.center
            let sides = [left - 3, right + 3]
            guard sides.allSatisfy({ col in (-3...3).filter { green(col, y + $0) }.count >= 5 }) else { return nil }
            return [x, y]
        }
    }
}

extension MirrorHints {
    // Horizontal edge energy in 16 bands, sampled every two rows. No screenshot leaves the helper.
    static func rowEdges(_ gray: CGImage, _ bytes: UnsafePointer<UInt8>) -> String {
        let w = gray.width, h = gray.height
        guard w >= 64, h >= 2 else { return "" }
        var result = Data(capacity: h / 2 * 16)
        for y in 0..<(h / 2) {
            let top = bytes.advanced(by: 2 * y * gray.bytesPerRow)
            let bottom = top.advanced(by: gray.bytesPerRow)
            for band in 0..<16 {
                let start = w * band / 16, end = w * (band + 1) / 16
                var energy = 0
                for x in (start + 1)..<end {
                    energy += abs(Int(top[x]) - Int(top[x - 1]))
                    energy += abs(Int(bottom[x]) - Int(bottom[x - 1]))
                }
                result.append(UInt8(clamping: energy / (end - start)))
            }
        }
        return result.base64EncodedString()
    }
}

extension MirrorHints {
    // Full-width Duo conversations have a chevron, three dots and a voice button.
    static func fullWidthChat(_ image: CGImage) -> Bool {
        guard abs(Double(image.height) / Double(image.width) - 590.0 / 405) < 0.035,
              let gray = Capture.scaled(image, width: 405, height: 590, gray: true),
              let data = gray.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return false }
        func edge(_ x: Int, _ y: Int, _ offset: Int) -> Bool {
            let i = y * gray.bytesPerRow + x
            let background = Int(bytes[i + offset])
            return (-1...1).contains { abs(Int(bytes[i + $0]) - background) > 75 }
        }
        let arrow = (-8...8).filter { edge(32 + abs($0), 36 + $0, -5) }
        let dots = [359, 367, 375].allSatisfy { edge($0, 36, 4) }
        let voice = (545...552).filter { edge(18, $0, -4) && edge(35, $0, 4) }
        return arrow.count >= 13 && dots && voice.count >= 4
    }
}

extension MirrorHints {
    // A visible or floating macOS toolbar can pull alphaBounds into the top 38 pt chrome.
    // Reconstruct the Duo phone viewport whenever the window matches the 8 pt / 38 pt frame.
    static func phoneBounds(_ bounds: CGRect, _ size: CGSize, _ scale: Double) -> CGRect {
        let w = size.width - 16, h = size.height - 46
        guard scale > 0, w > 200, abs(h / w - 590.0 / 405) < 0.015 else { return bounds }
        let fullOpaque = abs(bounds.width / scale - size.width) < 1.5 && abs(bounds.height / scale - size.height) < 1.5
        let toolbarBleed = bounds.minY / scale < 36 && bounds.height / scale > h + 2
        guard fullOpaque || toolbarBleed else { return bounds }
        return CGRect(x: 8 * scale, y: 38 * scale, width: w * scale, height: h * scale)
    }

    // Four vertically stacked tab icons. Blank gaps separate them from message text.
    static func chatTabs(_ gray: CGImage, _ bytes: UnsafePointer<UInt8>) -> Bool {
        let w = gray.width, h = gray.height
        guard abs(Double(h) / Double(w) - 590.0 / 405) < 0.035 else { return false }
        func ink(_ y: Int) -> Int {
            var n = 0
            for row in (y - 8)...(y + 8) {
                let offset = row * h / 590 * gray.bytesPerRow
                let bg = Int(bytes[offset + 349 * w / 405])
                for x in 354...372 where abs(Int(bytes[offset + x * w / 405]) - bg) > 65 { n += 1 }
            }
            return n
        }
        return ink(411) > 110 && [455, 498, 543].allSatisfy { ink($0) > 28 } &&
            [433, 476, 520].allSatisfy { ink($0) < 28 }
    }
}
