// swift-tools-version: 6.0
import PackageDescription
import Foundation
let experiment = ProcessInfo.processInfo.environment["AIR6_OPUS_TRIAL"] == "1"
let package = Package(
    name: "Air6Phone",
    platforms: [.macOS(experiment ? "26.0":"15.0")],
    products: [.executable(name: "Air6Phone", targets: ["Air6Phone"])],
    targets: [
        .target(name: "Air6AudioC", cSettings:experiment ? [.define("A6_TRIAL")] : [],
                linkerSettings:experiment ? [.unsafeFlags(["/opt/homebrew/opt/opus/lib/libopus.a"])] : []),
        .target(name: "Air6Kit", dependencies: ["Air6AudioC"]),
        .executableTarget(name: "Air6Phone", dependencies: ["Air6Kit","Air6AudioC"]),
        .testTarget(name: "Air6KitTests", dependencies: ["Air6Kit"]),
        .testTarget(name: "Air6PhoneTests", dependencies: ["Air6Phone", "Air6Kit"])
    ],
    swiftLanguageModes: [.v5]
)
