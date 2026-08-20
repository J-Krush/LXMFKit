// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "LXMFKit",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "LXMFKit", targets: ["LXMFKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/OurBigAdventure/ReticulumKit.git", revision: "811263e3216e6e2a928599d10ee6a4e48c780a8e"),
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
