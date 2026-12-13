// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "agtermCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "agtermCore", targets: ["agtermCore"]),
        .library(name: "AgtermResponsibility", targets: ["AgtermResponsibility"]),
        // Windows hosts' shells (agterm-win and agterm-server-win); a Mac or Linux host has one login shell
        .library(name: "AgtermLaunchProfiles", targets: ["AgtermLaunchProfiles"]),
        .executable(name: "agtermctl", targets: ["agtermctl"]),
        .executable(name: "agterm-server", targets: ["agterm-server"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.3.0"),
        .package(url: "https://github.com/dduan/TOMLDecoder", from: "0.4.5"),
        .package(url: "https://github.com/fwcd/swift-qrcode-generator", from: "2.0.2"),
    ],
    targets: [
        .target(name: "agtermCore", dependencies: [.product(name: "TOMLDecoder", package: "TOMLDecoder")]),
        .target(name: "AgtermResponsibility"),
        .target(name: "AgtermLaunchProfiles", dependencies: ["agtermCore"]),
        .testTarget(name: "AgtermLaunchProfilesTests", dependencies: ["AgtermLaunchProfiles"]),
        .testTarget(name: "agtermCoreTests", dependencies: ["agtermCore"]),
        .target(
            name: "agtermctlKit",
            dependencies: [
                "agtermCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "QRCodeGenerator", package: "swift-qrcode-generator"),
            ]
        ),
        .executableTarget(name: "agtermctl", dependencies: ["agtermCore", "agtermctlKit"]),
        // debug-only fixture: it imports agtermctlKit @testable, and release builds name their products.
        .executableTarget(name: "session-wait-watchdog-probe", dependencies: ["agtermctlKit"]),
        .testTarget(name: "agtermctlKitTests", dependencies: ["agtermctlKit", "agtermctl", "session-wait-watchdog-probe"]),
        .target(name: "AgtermServerKit", dependencies: ["agtermCore", "AgtermLaunchProfiles"]),
        .executableTarget(
            name: "agterm-server",
            dependencies: ["AgtermServerKit", "AgtermLaunchProfiles", "agtermCore", .product(name: "ArgumentParser", package: "swift-argument-parser")]
        ),
        .testTarget(
            name: "AgtermServerTests",
            dependencies: ["AgtermServerKit", "agterm-server", "agtermctlKit", .product(name: "ArgumentParser", package: "swift-argument-parser")]
        ),
    ],
    swiftLanguageModes: [.v6]
)

#if os(Linux) || os(Windows)
// Foundation's attributed Markdown parser is Darwin only; agterm-server and agterm-win parse with swift-markdown instead
package.dependencies.append(.package(url: "https://github.com/swiftlang/swift-markdown", exact: "0.8.0"))
package.targets[0].dependencies.append(.product(name: "Markdown", package: "swift-markdown"))
#endif

#if os(Windows)
// the Windows server ships as agterm-server-win.exe (docs/plans/20261205-remote-host-probe.md); its tests and
// agtermctl's run on macOS and Linux until the port reaches them.
package.products.removeAll { $0.name == "agterm-server" }
package.products.append(.executable(name: "agterm-server-win", targets: ["agterm-server"]))
package.targets.removeAll {
    ["AgtermServerTests", "session-wait-watchdog-probe", "agtermctlKitTests"].contains($0.name)
}
#endif

#if os(macOS)
package.products.append(.executable(name: "agterm-session-host", targets: ["agterm-session-host"]))
package.targets += [
    .target(name: "SessionHostTrampoline"),
    .target(name: "SessionHostRuntime", dependencies: ["SessionHostTrampoline", "AgtermResponsibility", "agtermCore"]),
    .executableTarget(name: "agterm-session-host", dependencies: ["SessionHostRuntime"]),
    // The fixtures need a socket client they can copy into a test bundle, which /usr/bin/nc
    // cannot be (see the target's own comment).
    .executableTarget(name: "session-host-test-client"),
    .executableTarget(name: "session-host-pty-probe"),
    .testTarget(name: "SessionHostRuntimeTests",
                dependencies: ["SessionHostRuntime", "agterm-session-host", "session-host-test-client",
                               "session-host-pty-probe"]),
]
#endif
