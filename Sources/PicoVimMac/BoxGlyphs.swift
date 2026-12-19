import CoreGraphics

/// Box-drawing (U+2500–257F), block elements (U+2580–259F) and Powerline
/// separators (U+E0B0–E0BF) drawn as shapes that fill their cell exactly, so
/// lines join across cells and rows whatever the font's own glyphs measure.
/// Coordinates are the view's: flipped, y growing downward.
package enum BoxGlyphs {
    package struct Shape {
        package let path: CGPath
        /// Shades are drawn as the full cell at partial opacity.
        package let alpha: CGFloat
    }

    package static func handles(_ text: String) -> Bool {
        guard let scalar = single(text) else { return false }
        return covered(scalar)
    }

    /// The shape for `text` in `box`, or nil when the font should draw it.
    package static func shape(for text: String, in box: CGRect, scale: CGFloat) -> Shape? {
        guard let scalar = single(text), covered(scalar) else { return nil }
        let pen = Pen(box: box, scale: max(1, scale))
        switch scalar.value {
        case 0x2500...0x257F: return pen.box(scalar.value)
        case 0x2580...0x259F: return pen.block(scalar.value)
        default: return pen.powerline(scalar.value)
        }
    }

    private static func single(_ text: String) -> Unicode.Scalar? {
        let scalars = text.unicodeScalars
        guard scalars.count == 1 else { return nil }
        return scalars.first
    }

    private static func covered(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x2500...0x259F, 0xE0B0...0xE0BF: return true
        default: return false
        }
    }

    // Arms per character from U+2500, as up, right, down and left:
    // 0 none, 1 light, 2 heavy, 3 double. "-" marks characters drawn otherwise.
    private static let arms: [String] = [
        "0101", "0202", "1010", "2020", "-", "-", "-", "-", "-", "-", "-", "-",  // 2500–250B
        "0110", "0210", "0120", "0220", "0011", "0012", "0021", "0022",  // 250C–2513
        "1100", "1200", "2100", "2200", "1001", "1002", "2001", "2002",  // 2514–251B
        "1110", "1210", "2110", "1120", "2120", "2210", "1220", "2220",  // 251C–2523
        "1011", "1012", "2011", "1021", "2021", "2012", "1022", "2022",  // 2524–252B
        "0111", "0112", "0211", "0212", "0121", "0122", "0221", "0222",  // 252C–2533
        "1101", "1102", "1201", "1202", "2101", "2102", "2201", "2202",  // 2534–253B
        "1111", "1112", "1211", "1212", "2111", "1121", "2121", "2112",  // 253C–2543
        "2211", "1122", "1221", "2212", "1222", "2122", "2221", "2222",  // 2544–254B
        "-", "-", "-", "-",  // 254C–254F
        "0303", "3030", "0310", "0130", "0330", "0013", "0031", "0033",  // 2550–2557
        "1300", "3100", "3300", "1003", "3001", "3003", "1310", "3130",  // 2558–255F
        "3330", "1013", "3031", "3033", "0313", "0131", "0333", "1303",  // 2560–2567
        "3101", "3303", "1313", "3131", "3333",  // 2568–256C
        "-", "-", "-", "-", "-", "-", "-",  // 256D–2573
        "0001", "1000", "0100", "0010", "0002", "2000", "0200", "0020",  // 2574–257B
        "0201", "1020", "0102", "2010",  // 257C–257F
    ]

    private struct Pen {
        let box: CGRect
        let scale: CGFloat
        let light: CGFloat
        let heavy: CGFloat
        let center: CGPoint

        init(box: CGRect, scale: CGFloat) {
            self.box = box
            self.scale = scale
            // About a ninth of the cell's width, in whole device pixels.
            light = max(1, (box.width * scale / 9).rounded()) / scale
            heavy = light * 2
            func snap(_ value: CGFloat) -> CGFloat { (value * scale).rounded(.down) / scale }
            center = CGPoint(x: snap(box.midX), y: snap(box.midY))
        }

        /// Whole device pixels, so a one-pixel line lights one row of pixels fully.
        private func crisp(_ rect: CGRect) -> CGRect {
            func pixel(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
            let x = pixel(rect.minX)
            let y = pixel(rect.minY)
            return CGRect(
                x: x, y: y, width: max(1 / scale, pixel(rect.maxX) - x), height: max(1 / scale, pixel(rect.maxY) - y))
        }

        private func shape(_ build: (CGMutablePath) -> Void, alpha: CGFloat = 1) -> Shape {
            let path = CGMutablePath()
            build(path)
            return Shape(path: path, alpha: alpha)
        }

        private func width(_ weight: Int) -> CGFloat { weight == 2 ? heavy : light }

        // MARK: Box drawing

        func box(_ value: UInt32) -> Shape? {
            switch value {
            case 0x2504...0x250B: return dashed(value)
            case 0x254C...0x254F: return dashed(value)
            case 0x256D...0x2570: return arc(value)
            case 0x2571...0x2573: return diagonal(value)
            default: break
            }
            let code = BoxGlyphs.arms[Int(value - 0x2500)]
            guard code.count == 4 else { return nil }
            let weights = code.compactMap { $0.wholeNumberValue }
            return lines(up: weights[0], right: weights[1], down: weights[2], left: weights[3])
        }

        /// Half the width taken by an arm across its axis.
        private func half(_ weight: Int) -> CGFloat {
            switch weight {
            case 0: 0
            case 3: light * 1.5
            default: width(weight) / 2
            }
        }

        private func lines(up: Int, right: Int, down: Int, left: Int) -> Shape {
            let gap = light  // between the two strokes of a double line
            let across = max(half(up), half(down))  // the vertical stroke's half-width
            let along = max(half(left), half(right))  // the horizontal stroke's half-width
            return shape { path in
                // Horizontal arms, toward the right (sign 1) or left (sign -1).
                for (weight, sign) in [(right, CGFloat(1)), (left, CGFloat(-1))] where weight != 0 {
                    let edge = sign > 0 ? box.maxX : box.minX
                    if weight == 3 {
                        for (offset, neighbour) in [(-gap, up), (gap, down)] {
                            // Stop at an arm on this side (inner corner),
                            // otherwise reach past the vertical (outer corner).
                            let start = neighbour != 0 ? center.x + sign * half(neighbour) : center.x - sign * across
                            let y = center.y + offset - light / 2
                            path.addRect(span(from: start, to: edge, y: y, height: light))
                        }
                    } else {
                        let size = width(weight)
                        let start = center.x - sign * across
                        path.addRect(span(from: start, to: edge, y: center.y - size / 2, height: size))
                    }
                }
                for (weight, sign) in [(down, CGFloat(1)), (up, CGFloat(-1))] where weight != 0 {
                    let edge = sign > 0 ? box.maxY : box.minY
                    if weight == 3 {
                        for (offset, neighbour) in [(-gap, left), (gap, right)] {
                            let start = neighbour != 0 ? center.y + sign * half(neighbour) : center.y - sign * along
                            let x = center.x + offset - light / 2
                            path.addRect(column(from: start, to: edge, x: x, width: light))
                        }
                    } else {
                        let size = width(weight)
                        let start = center.y - sign * along
                        path.addRect(column(from: start, to: edge, x: center.x - size / 2, width: size))
                    }
                }
            }
        }

        private func span(from a: CGFloat, to b: CGFloat, y: CGFloat, height: CGFloat) -> CGRect {
            crisp(CGRect(x: min(a, b), y: y, width: abs(b - a), height: height))
        }

        private func column(from a: CGFloat, to b: CGFloat, x: CGFloat, width: CGFloat) -> CGRect {
            crisp(CGRect(x: x, y: min(a, b), width: width, height: abs(b - a)))
        }

        private func dashed(_ value: UInt32) -> Shape {
            // 2504–250B: triple then quadruple dashes; 254C–254F: double dashes.
            let (count, offset): (Int, UInt32) =
                switch value {
                case 0x2504...0x2507: (3, value - 0x2504)
                case 0x2508...0x250B: (4, value - 0x2508)
                default: (2, value - 0x254C)
                }
            let size = offset % 2 == 0 ? light : heavy
            let vertical = offset >= 2
            let length = vertical ? box.height : box.width
            let step = length / CGFloat(count)
            let dash = step * 0.6
            return shape { path in
                for index in 0..<count {
                    let start = CGFloat(index) * step + (step - dash) / 2
                    if vertical {
                        path.addRect(
                            crisp(CGRect(x: center.x - size / 2, y: box.minY + start, width: size, height: dash)))
                    } else {
                        path.addRect(
                            crisp(CGRect(x: box.minX + start, y: center.y - size / 2, width: dash, height: size)))
                    }
                }
            }
        }

        private func stroked(_ build: (CGMutablePath) -> Void) -> Shape {
            let line = CGMutablePath()
            build(line)
            return Shape(
                path: line.copy(strokingWithWidth: light, lineCap: .butt, lineJoin: .round, miterLimit: 1), alpha: 1)
        }

        private func arc(_ value: UInt32) -> Shape {
            // ╭ ╮ ╯ ╰: the edges each joins, as vertical then horizontal.
            let (yEdge, xEdge): (CGFloat, CGFloat) =
                switch value {
                case 0x256D: (box.maxY, box.maxX)
                case 0x256E: (box.maxY, box.minX)
                case 0x256F: (box.minY, box.minX)
                default: (box.minY, box.maxX)
                }
            let radius = min(box.width, box.height) / 2
            return stroked { path in
                path.move(to: CGPoint(x: center.x, y: yEdge))
                path.addArc(tangent1End: center, tangent2End: CGPoint(x: xEdge, y: center.y), radius: radius)
                path.addLine(to: CGPoint(x: xEdge, y: center.y))
            }
        }

        private func diagonal(_ value: UInt32) -> Shape {
            stroked { path in
                if value != 0x2572 {  // ╱ and ╳
                    path.move(to: CGPoint(x: box.maxX, y: box.minY))
                    path.addLine(to: CGPoint(x: box.minX, y: box.maxY))
                }
                if value != 0x2571 {  // ╲ and ╳
                    path.move(to: CGPoint(x: box.minX, y: box.minY))
                    path.addLine(to: CGPoint(x: box.maxX, y: box.maxY))
                }
            }
        }

        // MARK: Block elements

        func block(_ value: UInt32) -> Shape? {
            let w = box.width
            let h = box.height
            func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
                crisp(CGRect(x: box.minX + x * w, y: box.minY + y * h, width: width * w, height: height * h))
            }
            switch value {
            case 0x2580: return shape { $0.addRect(rect(0, 0, 1, 0.5)) }
            case 0x2581...0x2588:
                let part = CGFloat(value - 0x2580) / 8  // lower eighths up to the full block
                return shape { $0.addRect(rect(0, 1 - part, 1, part)) }
            case 0x2589...0x258F:
                let part = CGFloat(0x2590 - value) / 8  // left seven eighths down to one
                return shape { $0.addRect(rect(0, 0, part, 1)) }
            case 0x2590: return shape { $0.addRect(rect(0.5, 0, 0.5, 1)) }
            case 0x2591...0x2593:
                return shape({ $0.addRect(box) }, alpha: CGFloat(value - 0x2590) / 4)
            case 0x2594: return shape { $0.addRect(rect(0, 0, 1, 0.125)) }
            case 0x2595: return shape { $0.addRect(rect(0.875, 0, 0.125, 1)) }
            default:
                // Quadrants as upper left, upper right, lower left, lower right.
                let quadrants: [UInt32: [Int]] = [
                    0x2596: [2], 0x2597: [3], 0x2598: [0], 0x2599: [0, 2, 3], 0x259A: [0, 3],
                    0x259B: [0, 1, 2], 0x259C: [0, 1, 3], 0x259D: [1], 0x259E: [1, 2], 0x259F: [1, 2, 3],
                ]
                guard let parts = quadrants[value] else { return nil }
                return shape { path in
                    for part in parts {
                        path.addRect(rect(part % 2 == 0 ? 0 : 0.5, part < 2 ? 0 : 0.5, 0.5, 0.5))
                    }
                }
            }
        }

        // MARK: Powerline

        func powerline(_ value: UInt32) -> Shape? {
            let top = CGPoint(x: box.minX, y: box.minY)
            let topRight = CGPoint(x: box.maxX, y: box.minY)
            let bottom = CGPoint(x: box.minX, y: box.maxY)
            let bottomRight = CGPoint(x: box.maxX, y: box.maxY)
            let middleRight = CGPoint(x: box.maxX, y: box.midY)
            let middleLeft = CGPoint(x: box.minX, y: box.midY)
            func filled(_ points: [CGPoint]) -> Shape { shape { $0.addLines(between: points + [points[0]]) } }
            func chevron(_ points: [CGPoint]) -> Shape { stroked { $0.addLines(between: points) } }
            switch value {
            case 0xE0B0: return filled([top, middleRight, bottom])
            case 0xE0B1: return chevron([top, middleRight, bottom])
            case 0xE0B2: return filled([topRight, middleLeft, bottomRight])
            case 0xE0B3: return chevron([topRight, middleLeft, bottomRight])
            case 0xE0B4, 0xE0B5, 0xE0B6, 0xE0B7:
                // Half circles: flat side left for B4/B5, right for B6/B7.
                let right = value <= 0xE0B5
                let rect = CGRect(
                    x: right ? box.minX - box.width : box.minX, y: box.minY, width: box.width * 2, height: box.height)
                // The cell's clip keeps the half inside it.
                let ellipse = CGPath(ellipseIn: rect, transform: nil)
                if value == 0xE0B4 || value == 0xE0B6 { return Shape(path: ellipse, alpha: 1) }
                return Shape(
                    path: ellipse.copy(strokingWithWidth: light, lineCap: .butt, lineJoin: .round, miterLimit: 1),
                    alpha: 1)
            case 0xE0B8: return filled([top, bottom, bottomRight])
            case 0xE0BA: return filled([topRight, bottomRight, bottom])
            case 0xE0BC: return filled([top, topRight, bottom])
            case 0xE0BE: return filled([top, topRight, bottomRight])
            case 0xE0B9, 0xE0BF: return chevron([top, bottomRight])
            case 0xE0BB, 0xE0BD: return chevron([bottom, topRight])
            default: return nil
            }
        }
    }
}
