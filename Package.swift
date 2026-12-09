// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MockTheta",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "MockTheta", targets: ["MockTheta"]),
        .executable(name: "mocktheta-server", targets: ["MockThetaServer"]),
    ],
    targets: [
        .target(name: "ThetaCore"),
        .executableTarget(name: "MockTheta", dependencies: ["ThetaCore"]),
        .executableTarget(name: "MockThetaServer", dependencies: ["ThetaCore"]),
        .testTarget(name: "ThetaCoreTests", dependencies: ["ThetaCore"]),
    ],
    swiftLanguageModes: [.v5]
)
