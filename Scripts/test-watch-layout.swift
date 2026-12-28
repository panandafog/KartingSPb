import AppKit

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(1)
}

// The bottom control is a full-width capsule on black. Look for its broad band
// of filled rows, independent of the label, tint and simulator's screen size.
func buttonRows(in path: String) -> ClosedRange<Int> {
    guard let bytes = try? Data(contentsOf: URL(fileURLWithPath: path)),
          let image = NSBitmapImageRep(data: bytes) else { fail("Cannot open \(path)") }
    let width = image.pixelsWide
    let height = image.pixelsHigh
    var bottom: Int?
    for y in stride(from: height - 1, through: height / 3, by: -1) {
        var filled = 0
        for x in stride(from: 0, to: width, by: 4) {
            if let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.brightnessComponent > 0.1 { filled += 4 }
        }
        if filled > width / 3 {
            if bottom == nil { bottom = y }
        } else if let end = bottom {
            if end - y >= height / 8 {
                guard height - end - 1 < height / 8 else { fail("Action too far from the bottom in \(path)") }
                return (y + 1)...end
            }
            bottom = nil
        }
    }
    fail("Missing bottom action in \(path)")
}

let paths = CommandLine.arguments.dropFirst()
guard paths.count > 1, let first = paths.first else { fail("Pass watch screenshots to compare") }
let baseline = buttonRows(in: first)
for path in paths.dropFirst() {
    let rows = buttonRows(in: path)
    guard abs(rows.lowerBound - baseline.lowerBound) <= 1, abs(rows.upperBound - baseline.upperBound) <= 1 else {
        fail("Bottom action moved from rows \(baseline) in \(first) to \(rows) in \(path)")
    }
}
print("Bottom action stayed at rows \(baseline) in \(paths.count) screenshots.")
