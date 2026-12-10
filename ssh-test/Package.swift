// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ssh-tunnel-harness",
    platforms: [.macOS(.v12)],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio-ssh.git", from: "0.15.4")
    ],
    targets: [
        .executableTarget(
            name: "ssh-tunnel-harness",
            dependencies: [
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
                .product(name: "NIOPosix", package: "swift-nio-ssh"),
                .product(name: "NIOCore", package: "swift-nio-ssh")
            ],
            path: "Sources/Harness"
        )
    ]
)
