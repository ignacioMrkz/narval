// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RingCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "RingCore", targets: ["RingCore"])],
    targets: [
        .target(name: "RingCore"),
        .executableTarget(name: "ringcheck", dependencies: ["RingCore"]),
    ],
    swiftLanguageModes: [.v5]
)
