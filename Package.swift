// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ReticulumSwift",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
        .tvOS(.v18),
        .watchOS(.v11)
    ],
    products: [
        .library(name: "ReticulumSwift", targets: ["ReticulumSwift"]),
        .executable(name: "rnsd", targets: ["rnsd"]),
        .executable(name: "rnstatus", targets: ["rnstatus"]),
        .executable(name: "rnpath", targets: ["rnpath"]),
        .executable(name: "rnprobe", targets: ["rnprobe"]),
        .executable(name: "rncp", targets: ["rncp"]),
        .executable(name: "rnid", targets: ["rnid"]),
        .executable(name: "rnx", targets: ["rnx"]),
        .executable(name: "rnir", targets: ["rnir"]),
        .executable(name: "rnpkg", targets: ["rnpkg"]),
        .executable(name: "rngcs", targets: ["rngcs"]),
        .executable(name: "git-remote-rns", targets: ["git-remote-rns"]),
        .executable(name: "rngit", targets: ["rngit"])
    ],
    dependencies: [
        // libsodium, for Curve25519. Apple's libraries do the rest: see `Sodium.swift`.
        .package(
            url: "https://github.com/jedisct1/swift-sodium.git", .upToNextMinor(from: "0.12.0"))
    ],
    targets: [
        // CBZip2: thin system-library module that exposes Apple's libbz2 to Swift.
        // bzlib.h and libbz2 ship in every Apple SDK (macOS, iOS, tvOS, watchOS).
        // pkgConfig = nil → SPM uses the Xcode SDK search paths directly.
        .systemLibrary(
            name: "CBZip2",
            pkgConfig: nil,
            providers: [.brew(["bzip2"]), .apt(["libbz2-dev"])]
        ),
        // CI2PD: embedded i2pd daemon static library (libi2pd + libi2pd_client + Boost + OpenSSL).
        // It has no headers; `CI2PDCShims` below supplies them.
        // `build_ci2pd_ios.sh` builds it from https://github.com/PurpleI2P/i2pd for macOS arm64,
        // iOS arm64 and iOS Simulator arm64. See CONTRIBUTING.md.
        .binaryTarget(
            name: "CI2PD",
            url: "https://github.com/SullivanPrell/ReticulumSwift/releases/download/ci2pd-2.60.0/CI2PD.xcframework.zip",
            checksum: "b597ce0735da422bc5bb135091bae4633c24c5ef8a2e36faa25ad2fc4ebb41c4"
        ),
        // CI2PDCShims: the headers and module map of the `CI2PD` Clang module.
        // They can't ship inside the xcframework. Xcode copies every xcframework's
        // `module.modulemap` to one shared path, so an app that also links LXSTSwift's
        // `codec2.xcframework` would fail with "Multiple commands produce module.modulemap".
        .target(
            name: "CI2PDCShims",
            path: "Sources/CI2PDCShims",
            publicHeadersPath: "include"
        ),
        .target(
            name: "ReticulumSwift",
            dependencies: [
                "CBZip2",
                .product(name: "Clibsodium", package: "swift-sodium"),
                // CI2PD (binary .a) and CI2PDCShims (its Clang module).
                .target(name: "CI2PDCShims", condition: .when(platforms: [.macOS, .iOS])),
                .target(name: "CI2PD", condition: .when(platforms: [.macOS, .iOS])),
            ],
            path: "Sources/ReticulumSwift",
            // Every pointer, C call and `nonisolated(unsafe)` access is marked `unsafe`.
            swiftSettings: [.strictMemorySafety()],
            // CI2PD embeds full i2pd (C++) + Boost + OpenSSL — needs C++ runtime.
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("c++abi"),
                // zlib — i2pd (CI2PD) references _crc32/_deflate/_deflateEnd for its
                // gzip + reseed code. libz ships in every Apple SDK (like the libbz2
                // CBZip2 relies on). The iOS and iOS Simulator links need it named.
                .linkedLibrary("z"),
            ]
        ),
        .executableTarget(
            name: "rnsd",
            dependencies: ["ReticulumSwift"],
            path: "Sources/rnsd",
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("c++abi"),
                .linkedLibrary("z"),
            ]
        ),
        .executableTarget(
            name: "rnstatus",
            dependencies: ["ReticulumSwift"],
            path: "Sources/rnstatus",
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("c++abi"),
                .linkedLibrary("z"),
            ]
        ),
        .executableTarget(
            name: "rnpath",
            dependencies: ["ReticulumSwift"],
            path: "Sources/rnpath",
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("c++abi"),
                .linkedLibrary("z"),
            ]
        ),
        .executableTarget(
            name: "rnprobe",
            dependencies: ["ReticulumSwift"],
            path: "Sources/rnprobe",
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("c++abi"),
                .linkedLibrary("z"),
            ]
        ),
        .executableTarget(
            name: "rncp",
            dependencies: ["ReticulumSwift"],
            path: "Sources/rncp",
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("c++abi"),
                .linkedLibrary("z"),
            ]
        ),
        .executableTarget(
            name: "rnid",
            dependencies: ["ReticulumSwift"],
            path: "Sources/rnid",
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("c++abi"),
                .linkedLibrary("z"),
            ]
        ),
        .executableTarget(
            name: "rnx",
            dependencies: ["ReticulumSwift"],
            path: "Sources/rnx",
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("c++abi"),
                .linkedLibrary("z"),
            ]
        ),
        .executableTarget(
            name: "rnir",
            dependencies: ["ReticulumSwift"],
            path: "Sources/rnir",
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("c++abi"),
                .linkedLibrary("z"),
            ]
        ),
        .executableTarget(
            name: "rnpkg",
            dependencies: ["ReticulumSwift"],
            path: "Sources/rnpkg",
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("c++abi"),
                .linkedLibrary("z"),
            ]
        ),
        .executableTarget(
            name: "rngcs",
            dependencies: ["ReticulumSwift"],
            path: "Sources/rngcs",
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("c++abi"),
                .linkedLibrary("z"),
            ]
        ),
        .executableTarget(
            name: "git-remote-rns",
            dependencies: ["ReticulumSwift"],
            path: "Sources/git-remote-rns",
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("c++abi"),
                .linkedLibrary("z"),
            ]
        ),
        .executableTarget(
            name: "rngit",
            dependencies: ["ReticulumSwift"],
            path: "Sources/rngit",
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("c++abi"),
                .linkedLibrary("z"),
            ]
        ),
        .testTarget(
            name: "ReticulumSwiftTests",
            dependencies: ["ReticulumSwift"],
            path: "Tests/ReticulumSwiftTests"
        )
    ],
    swiftLanguageModes: [.v6]
)
