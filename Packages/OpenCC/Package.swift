// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenCC",
    platforms: [
        .macOS(.v15),
        .iOS(.v18),
    ],
    products: [
        .library(name: "OpenCC", targets: ["OpenCC"]),
    ],
    targets: [
        .target(
            name: "COpenCC",
            path: "Sources/COpenCC",
            sources: ["src"],
            publicHeadersPath: "include",
            cxxSettings: [
                .define("Opencc_BUILT_AS_STATIC"),
                .headerSearchPath("include"),
                .headerSearchPath("src/opencc"),
                .headerSearchPath("src/marisa/include"),
                .headerSearchPath("src/marisa/lib"),
            ]
        ),
        .target(
            name: "OpenCC",
            dependencies: ["COpenCC"],
            path: "Sources/OpenCC",
            resources: [
                .copy("Resources"),
            ]
        ),
        .testTarget(
            name: "OpenCCTests",
            dependencies: ["OpenCC"],
            path: "Tests/OpenCCTests"
        ),
    ],
    cxxLanguageStandard: .cxx17
)
