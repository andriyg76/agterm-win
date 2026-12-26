// swift-tools-version: 6.2
import Foundation
import PackageDescription

// scripts/make-icon.sh writes the icon resource from agterm's app icon; it is committed
let iconResource = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path + "/Resources/agterm.res"
let webviewArch = ProcessInfo.processInfo.environment["AGTERM_WEBVIEW2_ARCH"] ?? "x64"
// vendor paths are relative to this Package.swift (agterm-windows/); NativeWebView includes WebView2.h by source path.
let webviewRoot = "vendor/webview2"

let package = Package(
    name: "agterm-win",
    dependencies: [
        .package(path: "../agtermCore"),
        // the same pin as agtermCore's, for Settings ▸ Phones' QR code
        .package(url: "https://github.com/fwcd/swift-qrcode-generator", from: "2.0.2"),
        // the Mac's code highlighter for text pages, in a copy that builds on Windows
        .package(path: "Packages/SwiftHighlight"),
        // agtermCore's pin, for the native markdown page's parse (#862)
        .package(url: "https://github.com/swiftlang/swift-markdown", exact: "0.8.0"),
    ],
    targets: [
        // scripts/fetch-ghostty-vt.ps1 lays out the pinned libghostty-vt release here
        .binaryTarget(name: "GhosttyVT", path: "vendor/ghostty-vt.artifactbundle"),
        .target(
            name: "NativeShim",
            dependencies: ["GhosttyVT"],
            cxxSettings: [.define("GHOSTTY_STATIC"), .headerSearchPath("\(webviewRoot)/include")],
            linkerSettings: [.linkedLibrary("d2d1"), .linkedLibrary("dwrite"), .linkedLibrary("dwmapi"), .linkedLibrary("user32"),
                             .linkedLibrary("comctl32"), .linkedLibrary("uxtheme"), .linkedLibrary("gdi32"),
                             .linkedLibrary("ntdll"), .linkedLibrary("runtimeobject"), .linkedLibrary("advapi32"), .linkedLibrary("shell32"),
                             .linkedLibrary("ole32"), .linkedLibrary("oleaut32"), .linkedLibrary("shlwapi"), .linkedLibrary("version"), .linkedLibrary("shcore"), .linkedLibrary("windowscodecs"),
                             .linkedLibrary("uiautomationcore"), .linkedLibrary("oleacc"), .linkedLibrary("crypt32"), .linkedLibrary("bcrypt"),
                             .linkedLibrary("rstrtmgr"),
                             .unsafeFlags(["\(webviewRoot)/lib/\(webviewArch)/WebView2LoaderStatic.lib"])]
        ),
        // the Win32-free logic the native window runs, so `swift test` covers it on any host
        .target(name: "AgtermWinKit", dependencies: [.product(name: "agtermCore", package: "agtermCore"),
                                                     .product(name: "AgtermLaunchProfiles", package: "agtermCore"),
                                                     .product(name: "QRCodeGenerator", package: "swift-qrcode-generator"),
                                                     .product(name: "SwiftHighlight", package: "SwiftHighlight"),
                                                     .product(name: "Markdown", package: "swift-markdown")]),
        .testTarget(name: "AgtermWinKitTests", dependencies: ["AgtermWinKit"], path: "tests/AgtermWinKitTests"),
        // the Win32 windows agterm and agterm-server's tray icon both show (#948)
        .target(name: "AgtermWinUI", dependencies: ["NativeShim", "AgtermWinKit", .product(name: "agtermCore", package: "agtermCore")],
                swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(
            name: "agterm",
            dependencies: ["NativeShim", "AgtermWinKit", "AgtermWinUI", .product(name: "agtermCore", package: "agtermCore")],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedLibrary("user32"),
                .linkedLibrary("shell32"),
                .linkedLibrary("advapi32"),
                .linkedLibrary("userenv"),
                .linkedLibrary("winmm"),
                .linkedLibrary("comdlg32"),
                .linkedLibrary("imm32"),
                .unsafeFlags(["-Xlinker", "/SUBSYSTEM:WINDOWS", "-Xlinker", "/ENTRY:mainCRTStartup", "-Xlinker", iconResource]),
            ]
        ),
        // agterm-server's icon in the notification area (#948), shipped in the server's zip beside agterm-server.exe
        .executableTarget(
            name: "agterm-server-tray",
            dependencies: ["NativeShim", "AgtermWinKit", "AgtermWinUI", .product(name: "agtermCore", package: "agtermCore")],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedLibrary("user32"),
                .linkedLibrary("shell32"),
                .linkedLibrary("advapi32"),
                .unsafeFlags(["-Xlinker", "/SUBSYSTEM:WINDOWS", "-Xlinker", "/ENTRY:mainCRTStartup", "-Xlinker", iconResource]),
            ]
        ),
    ],
    cxxLanguageStandard: .cxx17
)
