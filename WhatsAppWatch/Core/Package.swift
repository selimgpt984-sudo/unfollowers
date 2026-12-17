// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "WACore",
    platforms: [.iOS(.v17), .watchOS(.v10), .macOS(.v14)],
    products: [.library(name: "WACore", targets: ["WACore"])],
    targets: [
        .target(name: "WACore"),
        .testTarget(name: "WACoreTests", dependencies: ["WACore"]),
    ]
)
