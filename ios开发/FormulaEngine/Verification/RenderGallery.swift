// Offline macOS visual QA. Compiled together with the package sources by verify.sh.
import Foundation
import CoreGraphics
import CoreText
import ImageIO

private struct Sample: Decodable { let id: String; let source: String }

@main struct RenderGallery {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 3 else { fatalError("Usage: RenderGallery fixtures-directory output-directory") }
        let fixtures = URL(fileURLWithPath: args[1]), output = URL(fileURLWithPath: args[2])
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let samples = try JSONDecoder().decode([Sample].self, from: Data(contentsOf: fixtures.appendingPathComponent("formulas.json")))
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor {
            CGColor(colorSpace: space, components: [r, g, b, 1])!
        }
        func write(_ image: CGImage, _ name: String) throws {
            let url = output.appendingPathComponent(name)
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { throw FormulaError.invalidSize }
            CGImageDestinationAddImage(dest, image, nil)
            guard CGImageDestinationFinalize(dest) else { throw FormulaError.invalidSize }
        }
        var reports: [[String: Any]] = []
        for page in 0..<((samples.count + 9) / 10) {
            let pageSamples = samples.dropFirst(page * 10).prefix(10)
            let width = 1480, rowHeight = 164, height = pageSamples.count * rowHeight + 60
            let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                   space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            canvas.setFillColor(color(0.11, 0.12, 0.14))
            canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
            canvas.setFillColor(color(0.98, 0.98, 0.98))
            canvas.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
            func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ dark: Bool, _ size: CGFloat = 12) {
                let font = CTFontCreateWithName("Menlo" as CFString, size, nil)
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): dark ? color(0.65, 0.7, 0.78) : color(0.35, 0.38, 0.44)
                ]))
                canvas.textPosition = CGPoint(x: x, y: CGFloat(height) - y)
                CTLineDraw(line, canvas)
            }
            label("WenxiaFormula — light / display", 20, 28, false, 16)
            label("WenxiaFormula — dark / inline", 760, 28, true, 16)
            for (row, sample) in pageSamples.enumerated() {
                for (column, mode) in [FormulaMode.display, .inline].enumerated() {
                    let dark = column == 1
                    let x = CGFloat(column * width / 2 + 20), top = CGFloat(row * rowHeight + 60)
                    label(sample.id + " | " + String(sample.source.prefix(72)), x, top + 12, dark, 11)
                    let document = try FormulaCompiler.compile(source: sample.source, mode: mode)
                    let layout = try FormulaTypesetter.layout(document: document, style: .init(fontSize: 28, mode: mode))
                    let image = try FormulaPainter.render(layout: layout, color: dark ? .init(red: 1, green: 1, blue: 1) : .black, scale: 2)
                    let fit = min(1, 700 / layout.size.width, 120 / layout.size.height)
                    let size = CGSize(width: layout.size.width * fit, height: layout.size.height * fit)
                    canvas.draw(image, in: CGRect(x: x, y: CGFloat(height) - top - 30 - size.height, width: size.width, height: size.height))
                    try write(image, sample.id + "-" + mode.rawValue + ".png")
                    reports.append(["id": sample.id, "mode": mode.rawValue, "width": layout.size.width,
                                    "height": layout.size.height, "baseline": layout.baseline, "warnings": document.diagnostics.count])
                }
            }
            try write(canvas.makeImage()!, String(format: "gallery-%02d.png", page + 1))
        }
        let json = try JSONSerialization.data(withJSONObject: reports, options: [.prettyPrinted, .sortedKeys])
        try json.write(to: output.appendingPathComponent("report.json"))
        print("Rendered \(reports.count) images and \((samples.count + 9) / 10) gallery pages.")
    }
}
