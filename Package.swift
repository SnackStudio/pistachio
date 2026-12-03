// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Pistachio",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "PistachioCore", targets: ["PistachioCore"]),
        // GitHub's sealed box, kept out of PistachioCore so the App Store build carries no encryption of its own.
        .library(name: "PistachioSeal", targets: ["PistachioSeal"]),
        .executable(name: "pistachio", targets: ["pistachio"]),
        .executable(name: "pst", targets: ["pistachio"]),
        .executable(name: "pist", targets: ["pistachio"]),
        .executable(name: "latchkey", targets: ["pistachio"]),
        .executable(name: "pistachio-browser-host", targets: ["pistachio-browser-host"]),
        .executable(name: "pistachio-broker", targets: ["pistachio-broker"]),
    ],
    targets: [
        .target(name: "PistachioCore"),
        .target(name: "PistachioSeal"),
        .executableTarget(name: "pistachio", dependencies: ["PistachioCore"]),
        .executableTarget(name: "pistachio-browser-host", dependencies: ["PistachioCore"]),
        .executableTarget(name: "pistachio-broker", dependencies: ["PistachioCore"]),
        .testTarget(name: "PistachioCoreTests", dependencies: ["PistachioCore", "PistachioSeal"]),
        .testTarget(name: "PistachioSealTests", dependencies: ["PistachioSeal"]),
        .testTarget(name: "PistachioRunTests", dependencies: ["pistachio"]),
    ]
)
