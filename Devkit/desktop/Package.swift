// swift-tools-version:5.9
import PackageDescription
import Foundation

let library = Context.environment["LOOM_HOST_LIBRARY"] ?? Context.packageDirectory + "/../gpui/target/release"

#if os(Windows)
let rpaths: [LinkerSetting] = [.unsafeFlags(["-Xlinker", "/STACK:8388608", "-Xlinker", "/MANIFEST:EMBED", "-Xlinker", "/MANIFESTUAC:NO", "-Xlinker", "/MANIFESTINPUT:" + Context.packageDirectory + "/windows/LoomDesktop.exe.manifest"])]
#elseif os(macOS)
let rpaths: [LinkerSetting] = [
    .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path"]),
    .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", library], .when(configuration: .debug)),
]
#else
let rpaths: [LinkerSetting] = [
    .unsafeFlags(["-Xlinker", "-rpath=$ORIGIN"]),
    .unsafeFlags(["-Xlinker", "-rpath=" + library], .when(configuration: .debug)),
]
#endif

#if os(Linux)
let hostLibrary: [LinkerSetting] = [.unsafeFlags(["-L", library]), .linkedLibrary("loom_gpui"), .linkedLibrary("xcb"), .linkedLibrary("xkbcommon"), .linkedLibrary("xkbcommon-x11"), .linkedLibrary("asound")]
#elseif os(macOS)
let hostLibrary: [LinkerSetting] = [.unsafeFlags(["-L", library]), .linkedLibrary("loom_gpui"), .linkedFramework("Carbon"), .linkedFramework("UserNotifications"), .linkedFramework("AudioToolbox"), .linkedFramework("CoreAudio")]
#else
let hostLibrary: [LinkerSetting] = [.unsafeFlags(["-L", library]), .linkedLibrary("loom_gpui")]
#endif
let capture: [SwiftSetting] = Context.environment["LOOM_HOST_CAPTURE"] == "0" ? [] : [.define("LOOM_CAPTURE")]
let hostLink = hostLibrary + rpaths
#if os(Windows)
let secondTestLink = hostLibrary
#else
let secondTestLink = hostLink
#endif

#if os(macOS)
let isPortable = Context.environment["LOOM_PORTABLE"] == "1"
let measures: [Target.Dependency] = [.product(name: "LoomBenchSupport", package: "Loom")]
#else
let isPortable = Context.environment["LOOM_ANDROID"] == nil
let measures: [Target.Dependency] = []
#endif
let portable: [SwiftSetting] = isPortable ? [.define("LOOM_PORTABLE")] : []
let hostPlatforms: [Platform] = isPortable ? [.linux, .windows, .macOS] : [.linux, .windows]

let documentHost = Target.Dependency.product(name: "LoomUI", package: "Loom")

let package = Package(
    name: "LoomDesktop",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "LoomDesktop", targets: ["LoomDesktopMain"]), .library(name: "LoomDesktopHost", targets: ["LoomDesktop"])],
    dependencies: [.package(name: "Loom", path: "../..")],
    targets: [
        .target(name: "CLoomHost"),
        .target(name: "WindowsClipboard", dependencies: ["CLoomHost"]),
        .testTarget(name: "WindowsClipboardTests", dependencies: ["WindowsClipboard"], linkerSettings: secondTestLink),
        .testTarget(name: "SurfaceLifecycleTests", dependencies: ["CLoomHost"], linkerSettings: secondTestLink),
        .testTarget(name: "LoomDesktopTests", dependencies: ["LoomDesktop", documentHost, .product(name: "LoomTools", package: "Loom", condition: .when(platforms: hostPlatforms)), .product(name: "LoomWireBytes", package: "Loom"), .product(name: "LoomSpelling", package: "Loom", condition: .when(platforms: hostPlatforms))], exclude: ["CheckScreens"], swiftSettings: capture + portable, linkerSettings: hostLink),
        .executableTarget(name: "LoomDesktopMain", dependencies: ["LoomDesktop"], linkerSettings: rpaths),
        .target(
            name: "LoomDesktop",
            dependencies: ["CLoomHost", documentHost, .product(name: "LoomCore", package: "Loom"), .product(name: "LoomCompiler", package: "Loom"), .product(name: "LoomGeometry", package: "Loom"), .product(name: "LoomCoreAnimation", package: "Loom"), .product(name: "LoomLayoutPlans", package: "Loom"), .product(name: "LoomNavigation", package: "Loom"), .product(name: "LoomBenchScenes", package: "Loom"), .product(name: "LoomAudio", package: "Loom", condition: .when(platforms: hostPlatforms)), .product(name: "LoomAudioPayload", package: "Loom", condition: .when(platforms: hostPlatforms)), .product(name: "LoomSpelling", package: "Loom", condition: .when(platforms: hostPlatforms)), .product(name: "Loom3D", package: "Loom"), .product(name: "Loom2D", package: "Loom")] + measures,
            swiftSettings: capture + portable,
            linkerSettings: hostLibrary
        ),
    ]
)

if !capture.isEmpty {
    package.targets.first { $0.name == "LoomDesktop" }?.dependencies += [
        .product(name: "LoomTools", package: "Loom", condition: .when(platforms: hostPlatforms)),
    ]
}

let services = URL(fileURLWithPath: Context.environment["LOOM_PLATFORM_SERVICES"] ?? Context.packageDirectory + "/../../../PlatformServices").standardized.path
if let rust = Context.environment["LOOM_ANDROID"] {
    package.products = [.library(name: "LoomAndroid", type: .dynamic, targets: ["LoomAndroid"])]
    package.targets = [
        .target(name: "CLoomHost"),
        .target(
            name: "LoomAndroid",
            dependencies: ["CLoomHost", .product(name: "LoomCore", package: "Loom"), .product(name: "LoomCompiler", package: "Loom"), .product(name: "LoomGeometry", package: "Loom")],
            path: "Sources/LoomDesktop",
            exclude: ["BackSwipe.swift", "Cards.swift", "HostWindow.swift", "PageBar.swift", "Pages.swift", "Window.swift", "Program"],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-u", "-Xlinker", "ANativeActivity_onCreate", rust]),
                .linkedLibrary("android"), .linkedLibrary("log"), .linkedLibrary("dl"), .linkedLibrary("m")
            ]
        )
    ]
} else if Context.environment["LOOM_PLATFORM_SERVICES"] != nil || isPortable && FileManager.default.fileExists(atPath: services + "/Package.swift") {
    package.dependencies.append(.package(name: "PlatformServices", path: services))
    #if os(Windows)
    package.dependencies.append(.package(name: "PlatformIsolation", path: URL(fileURLWithPath: services + "/../PlatformIsolation").standardized.path))
    package.targets.first { $0.name == "WindowsClipboard" }?.dependencies += [.product(name: "IsolatedProcess", package: "PlatformIsolation"), .product(name: "LoomAudioPayload", package: "Loom")]
    package.targets.append(.executableTarget(name: "MicrophoneCheck", dependencies: ["WindowsClipboard", "CLoomHost"], linkerSettings: hostLibrary + rpaths))
    package.targets.first { $0.name == "WindowsClipboardTests" }?.dependencies += ["HostInput", .product(name: "LoomAudioPayload", package: "Loom")]
    #endif
    package.targets += [
        .target(name: "HostInput", dependencies: ["CLoomHost"]),
        .testTarget(name: "HostInputTests", dependencies: ["HostInput"], linkerSettings: secondTestLink),
    ]
    package.targets.filter { $0.name.hasPrefix("WindowsClipboard") }.forEach { $0.dependencies.append("HostInput") }
    for target in package.targets where target.name != "CLoomHost" {
        target.swiftSettings = (target.swiftSettings ?? []) + [.define("LOOM_PLATFORM_SERVICES")]
        target.dependencies.append(.product(name: "PlatformServices", package: "PlatformServices"))
        if target.name == "LoomDesktop" { target.dependencies.append("WindowsClipboard") }
        target.dependencies.append(.product(name: "PlatformWindows", package: "PlatformServices"))
    }
    #if os(Linux)
    let linux: [Target.Dependency] = ["CLoomHost", "HostInput", .product(name: "PlatformServices", package: "PlatformServices"), .product(name: "PlatformLinux", package: "PlatformServices"), .product(name: "PlatformWindows", package: "PlatformServices")]
    let sounds: [Target.Dependency] = [.product(name: "LoomAudioPayload", package: "Loom")]
    package.targets += [
        .target(name: "LinuxPortal", dependencies: linux + sounds),
        .testTarget(name: "LinuxPortalTests", dependencies: linux + sounds + ["LinuxPortal"], linkerSettings: hostLink),
    ]
    package.targets.first { $0.name == "LoomDesktop" }?.dependencies.append("LinuxPortal")
    #endif
}
#if !os(macOS)
if Context.environment["LOOM_ANDROID"] == nil {
    package.targets.append(.executableTarget(name: "HostedEditorInput", dependencies: ["LoomDesktop", documentHost, .product(name: "LoomNavigation", package: "Loom"), .product(name: "LoomCompiler", package: "Loom"), .product(name: "LoomCore", package: "Loom")], path: "Tests/ime/hosted", linkerSettings: rpaths))
}
#endif
