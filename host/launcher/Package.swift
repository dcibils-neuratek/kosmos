// swift-tools-version:5.10
// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// Kosmos Launcher, the host application that downloads Kosmos, keeps it up
// to date and starts it under QEMU (docs/hostlauncher.md).
//
// LauncherCore holds everything that is not a window - the QEMU command
// line, finding QEMU, the release check, downloads and their sums, the
// machines on disk, QMP - so a Windows version can follow the same shapes.
// KosmosLauncher is the SwiftUI window over it.
//
//   swift build --build-path ../../build/hostlauncher/swift
//   swift test  --build-path ../../build/hostlauncher/swift
//   sh Scripts/bundle.sh          the .app and its zip, universal

import PackageDescription

let package = Package(
    name: "KosmosLauncher",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "KosmosLauncher", targets: ["KosmosLauncher"]),
    ],
    targets: [
        .target(name: "LauncherCore"),
        .executableTarget(name: "KosmosLauncher", dependencies: ["LauncherCore"]),
        .testTarget(
            name: "LauncherCoreTests",
            dependencies: ["LauncherCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
