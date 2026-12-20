// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "maplibre_gl",
    platforms: [
        .iOS("15.5"),
    ],
    products: [
        .library(name: "maplibre-gl", targets: ["maplibre_gl"])
    ],
    targets: [
        .binaryTarget(
            name: "MapLibre",
            url: "https://github.com/xande/maplibre-native/releases/download/ios-v7.0.0-of719.1/MapLibre.dynamic.xcframework.zip",
            checksum: "1a255be54ef8b96fe27b05b2ae292af4078eda5d63c1f7ca5a0ac9f669794f03"
        ),
        .target(
            name: "maplibre_gl",
            dependencies: [
                "maplibre_gl_objc",
                "MapLibre"
            ]
        ),
        // Catches the Objective-C exceptions MapLibre raises, which Swift cannot.
        .target(name: "maplibre_gl_objc")
    ]
)
