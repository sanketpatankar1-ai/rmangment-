// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OrderRestro",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "OrderRestro", targets: ["OrderRestro"])
    ],
    targets: [
        .executableTarget(
            name: "OrderRestro",
            path: "Sources/OrderRestro",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("WebKit"),
                .linkedFramework("Network")
            ]
        )
    ]
)
