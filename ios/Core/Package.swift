// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RescueMateCore",
    platforms: [.iOS("26.0"), .macOS("15.0")],
    products: [
        .library(name: "RescueMateCore", targets: ["RescueMateCore"]),
    ],
    targets: [
        .target(name: "RescueMateCore"),
        .testTarget(name: "RescueMateCoreTests", dependencies: ["RescueMateCore"]),
    ]
)
