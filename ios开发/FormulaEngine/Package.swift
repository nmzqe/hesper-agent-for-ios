// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WenxiaFormula",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(name: "WenxiaFormula", targets: ["WenxiaFormula"])
    ],
    targets: [
        .target(name: "WenxiaFormula", swiftSettings: [
            .enableUpcomingFeature("ExistentialAny")
        ]),
        .testTarget(name: "WenxiaFormulaTests", dependencies: ["WenxiaFormula"], resources: [.copy("Fixtures")])
    ]
)
