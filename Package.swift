// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "Air6Phone",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "Air6Phone", targets: ["Air6Phone"])],
    targets: [
        .target(name: "Air6AudioC"),
        .target(name: "Air6Kit", dependencies: ["Air6AudioC"]),
        .executableTarget(name: "Air6Phone", dependencies: ["Air6Kit"]),
        .testTarget(name: "Air6KitTests", dependencies: ["Air6Kit"]),
        .testTarget(name: "Air6PhoneTests", dependencies: ["Air6Phone", "Air6Kit"])
    ],
    swiftLanguageModes: [.v5]
)
