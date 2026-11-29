// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "OpenStage",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(
            name: "OpenStage",
            targets: ["OpenStage"]
        )
    ],
    targets: [
        .target(
            name: "OpenStagePersistence",
            dependencies: [],
            path: "Sources/OpenStage/Persistence"
        ),
        .target(
            name: "OpenStageSystem",
            dependencies: [
                "OpenStagePersistence"
            ],
            path: "Sources/OpenStage/System"
        ),
        .target(
            name: "OpenStageLayout",
            dependencies: [
                "OpenStagePersistence",
                "OpenStageSystem"
            ],
            path: "Sources/OpenStage/Layout"
        ),
        .target(
            name: "OpenStageCore",
            dependencies: [
                "OpenStagePersistence",
                "OpenStageSystem",
                "OpenStageLayout"
            ],
            path: "Sources/OpenStage/Core"
        ),
        .target(
            name: "OpenStageUI",
            dependencies: [
                "OpenStagePersistence",
                "OpenStageSystem",
                "OpenStageLayout",
                "OpenStageCore"
            ],
            path: "Sources/OpenStage/UI"
        ),
        .executableTarget(
            name: "OpenStage",
            dependencies: [
                "OpenStagePersistence",
                "OpenStageSystem",
                "OpenStageLayout",
                "OpenStageCore",
                "OpenStageUI"
            ],
            path: "Sources/OpenStage/App"
        ),
        .testTarget(
            name: "OpenStageTests",
            dependencies: [
                "OpenStagePersistence",
                "OpenStageSystem",
                "OpenStageLayout",
                "OpenStageCore",
                "OpenStageUI",
                "OpenStage"
            ],
            path: "Tests/OpenStageTests"
        ),
        .testTarget(
            name: "OpenStageE2ETests",
            dependencies: [
                "OpenStagePersistence",
                "OpenStageSystem",
                "OpenStageLayout",
                "OpenStageCore",
                "OpenStageUI",
                "OpenStage"
            ],
            path: "Tests/OpenStageE2ETests"
        )
    ]
)
