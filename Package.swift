// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "LXMFKit",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "LXMFKit", targets: ["LXMFKit"]),
    ],
    dependencies: [
        // Temporary: needs Transport.dropPath (J-Krush/ReticulumKit#4) until that PR merges.
        .package(url: "https://github.com/OurBigAdventure/ReticulumKit.git", revision: "fdb08480f004d7387ec64b948fe3893469ff3199"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.6.0"),
        .package(url: "https://github.com/fumoboy007/msgpack-swift.git", from: "2.0.6"),
    ],
    targets: [
        .target(
            name: "LXMFKit",
            dependencies: [
                .product(name: "ReticulumKit", package: "ReticulumKit"),
                .product(name: "Logging", package: "swift-log"),
                .product(name: "DMMessagePack", package: "msgpack-swift"),
            ]
        ),
        .testTarget(
            name: "LXMFKitTests",
            dependencies: ["LXMFKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
