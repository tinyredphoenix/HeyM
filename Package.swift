// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "HeyMCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "HeyMCore", targets: ["HeyMCore"])],
    targets: [
        .target(name: "HeyMCore"),
        .testTarget(name: "HeyMCoreTests", dependencies: ["HeyMCore"])
    ]
)
