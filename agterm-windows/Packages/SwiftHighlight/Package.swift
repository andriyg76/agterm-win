// swift-tools-version: 6.0
// SwiftHighlight 1.0.0 (MIT, github.com/CreatureSurvive/SwiftHighlight), the Mac's pin, with two changes so it builds
// off Apple platforms: Tokenizer.swift and Matcher.swift import ucrt, and Theme.resolvedStyle sits outside the block
// that builds only on Apple platforms. Its benchmarks and tests are left out.
import PackageDescription

let package = Package(
    name: "SwiftHighlight",
    products: [.library(name: "SwiftHighlight", targets: ["SwiftHighlight"])],
    targets: [.target(name: "SwiftHighlight", swiftSettings: [.enableUpcomingFeature("ExistentialAny")])],
    swiftLanguageModes: [.v6]
)
