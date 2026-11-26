// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PizarraKit",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "CoreKit", targets: ["CoreKit"]),
        .library(name: "Domain", targets: ["Domain"]),
        .library(name: "DesignSystem", targets: ["DesignSystem"]),
        .library(name: "Data", targets: ["Data"]),
        .library(name: "BoardKit", targets: ["BoardKit"]),
        .library(name: "FeatureAuth", targets: ["FeatureAuth"]),
        .library(name: "FeatureClasses", targets: ["FeatureClasses"]),
        .library(name: "FeatureClassRoom", targets: ["FeatureClassRoom"]),
    ],
    targets: [
        .target(name: "CoreKit"),
        .target(name: "Domain", dependencies: ["CoreKit"]),
        .target(name: "DesignSystem", dependencies: ["CoreKit"]),
        .target(name: "Data", dependencies: ["Domain", "CoreKit"],
                resources: [.process("Resources")]),
        .target(name: "BoardKit", dependencies: ["Domain", "CoreKit", "DesignSystem"]),
        .target(name: "FeatureAuth", dependencies: ["Domain", "DesignSystem", "CoreKit"]),
        .target(name: "FeatureClasses", dependencies: ["Domain", "DesignSystem", "CoreKit"]),
        .target(name: "FeatureClassRoom", dependencies: ["Domain", "BoardKit", "Data", "DesignSystem", "CoreKit"]),
        .testTarget(name: "DomainTests", dependencies: ["Domain", "Data", "CoreKit", "BoardKit", "FeatureClassRoom"], path: "Tests/DomainTests"),
    ]
)
