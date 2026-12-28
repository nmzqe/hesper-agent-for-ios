import Foundation
import CoreGraphics

@main struct FormulaScreenshotProbe {
    static func main() throws {
        var samples = [
            ("curl", #"\operatorname{rot}\vec A=\nabla\times\vec A=\begin{vmatrix}\vec i&\vec j&\vec k\\[1mm]\frac{\partial}{\partial x}&\frac{\partial}{\partial y}&\frac{\partial}{\partial z}\\[2mm]P&Q&R\end{vmatrix}"#),
            ("arc", #"s=\displaystyle\int_a^b\sqrt{1+y'^2}\,dx"#),
            ("surface", #"S=2\pi\displaystyle\int_a^b y\sqrt{1+y'^2}\,dx"#),
            ("green", #"\oint_L P\,dx+Q\,dy=\iint_D\left(\frac{\partial Q}{\partial x}-\frac{\partial P}{\partial y}\right)\,dxdy"#),
            ("gauss", #"\oiint_\Sigma P\,dydz+Q\,dzdx+R\,dxdy=\iiint_\Omega\left(\frac{\partial P}{\partial x}+\frac{\partial Q}{\partial y}+\frac{\partial R}{\partial z}\right)\,dV"#),
            ("stokes", #"\oint_\Gamma P\,dx+Q\,dy+R\,dz=\iint_\Sigma(\nabla\times\vec A)\cdot\vec n\,dS"#)
        ]
        if CommandLine.arguments.count > 1 {
            let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
            let values = try JSONSerialization.jsonObject(with: data) as! [[String: Any]]
            samples = values.map { ($0["id"] as! String, $0["source"] as! String) }
        }
        var results: [[String: Any]] = []
        for (name, source) in samples {
            do {
                let doc = try FormulaCompiler.compile(source: source, mode: .display)
                let layout = try FormulaTypesetter.layout(document: doc, style: .init(fontSize: 19, mode: .display))
                _ = try FormulaPainter.render(layout: layout, scale: 3)
                results.append(["name": name, "source": source, "width": layout.size.width, "height": layout.size.height, "parsed": true, "tree": String(describing: doc.children)])
            } catch { results.append(["name": name, "source": source, "parsed": false, "error": String(describing: error)]) }
        }
        print(String(data: try JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
    }
}
