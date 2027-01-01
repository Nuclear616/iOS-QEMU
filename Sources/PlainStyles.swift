import Foundation
#if canImport(ImageIO)
import ImageIO
#endif

/// Styles of iOS 15's and 16's text and icons on blurred backgrounds that change the colors behind them, as plain colors.
///
/// The text's color is made from the background with a matrix, which CoreAnimation does with Metal alone: with OpenGL ES,
/// it leaves out everything with such a style, like the tabs that aren't selected. For a grey background, a matrix is the
/// same as a color that lets a part of the background through.
enum PlainStyles {
    /// `file` is what a .visualstyleset or .descendantstyleset holds. Gives nil if nothing in it has to change.
    static func converted(_ file: Data, named name: String) throws -> Data? {
        guard var list = try PropertyListSerialization.propertyList(from: file, format: nil) as? [String: Any] else { return nil }
        var isChanged = convertStyles(in: &list, of: name)
        if var more = list["descendantDescription"] as? [String: Any], convertStyles(in: &more, of: name) {
            list["descendantDescription"] = more
            isChanged = true
        }
        return isChanged ? try PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0) : nil
    }

    private static func convertStyles(in list: inout [String: Any], of file: String) -> Bool {
        guard var styles = list["styles"] as? [String: Any] else { return false }
        var isChanged = false
        for (name, style) in styles {
            guard let style = style as? [String: Any],
                  let plain = plain(style, isDark: name.contains("Dark") || file.contains("Dark") || file.hasPrefix("module")) else { continue }
            styles[name] = plain
            isChanged = true
        }
        list["styles"] = styles
        return isChanged
    }

    private static func plain(_ style: [String: Any], isDark: Bool) -> [String: Any]? {
        guard let properties = (style["filtering"] as? [String: Any])?["filterProperties"] as? [String: Any],
              let matrix = properties["inputColorMatrix"] as? [String: Any] else { return nil }
        func at(_ row: Int, _ column: Int) -> Double { (matrix["m\(row)\(column)"] as? NSNumber)?.doubleValue ?? 0 }
        func clamped(_ value: Double) -> Double { min(max(value, 0), 1) }

        // Over a grey of the brightness d, each color is slope * d + base.
        let slopes = (1...3).map { at($0, 1) + at($0, 2) + at($0, 3) }, bases = (1...3).map { at($0, 4) + at($0, 5) }
        let background = isDark ? 0.1 : 0.97
        var color = zip(slopes, bases).map { clamped($0 * background + $1) }
        var opacity = clamped((at(4, 1) + at(4, 2) + at(4, 3)) * background + at(4, 4) + at(4, 5))
        if let least = slopes.min(), let most = slopes.max(), most - least < 0.03,
           let lowest = bases.min(), let highest = bases.max(), highest - lowest < 0.03 {
            let slope = slopes.reduce(0, +) / 3, base = bases.reduce(0, +) / 3, result = color.reduce(0, +) / 3
            if slope < 0.97, 0...1 ~= base / (1 - slope) {
                color = [Double](repeating: base / (1 - slope), count: 3)
                opacity *= clamped(1 - slope)
            } else {
                let tone = result > background ? 1.0 : 0
                color = [Double](repeating: tone, count: 3)
                opacity *= clamped((result - background) / (tone - background))
            }
        }

        var style = style
        var tinting = style["tinting"] as? [String: Any] ?? [:]
        let old = ((tinting["tintColor"] as? [String: Any])?["alpha"] as? NSNumber)?.doubleValue ?? 1
        tinting["tintColor"] = ["red": color[0], "green": color[1], "blue": color[2], "alpha": old * opacity]
        style["tinting"] = tinting
        style["filtering"] = nil
        return style
    }
}

/// iOS's wallpapers are made of HEIC pictures. A phone decodes these with a part of its chip that the emulated one doesn't have,
/// and shows the colors behind them only. So the set-up makes PNGs of them. They keep their names, iOS looks at what is inside.
enum PlainPictures {
    /// The test on a computer has its own.
    nonisolated(unsafe) static var png: (Data) -> Data? = { picture in
        #if canImport(ImageIO)
        let result = NSMutableData()
        guard let source = CGImageSourceCreateWithData(picture as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let destination = CGImageDestinationCreateWithData(result, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? result as Data : nil
        #else
        return nil
        #endif
    }
}
