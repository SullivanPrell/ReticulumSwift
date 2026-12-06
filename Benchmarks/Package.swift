// swift-tools-version: 6.0
//===----------------------------------------------------------------------===//
// Copyright (c) 2026 ReticulumSwift contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import PackageDescription

// A separate package so the library gains no dependency, as swift-nio's `Benchmarks/` does.
let package = Package(
  name: "benchmarks",
  platforms: [.macOS(.v15)],
  dependencies: [
    .package(name: "ReticulumSwift", path: "../"),
    .package(url: "https://github.com/ordo-one/package-benchmark.git", from: "1.29.0"),
  ],
  targets: [
    .executableTarget(
      name: "ReticulumBenchmarks",
      dependencies: [
        .product(name: "Benchmark", package: "package-benchmark"),
        .product(name: "ReticulumSwift", package: "ReticulumSwift"),
      ],
      path: "Benchmarks/ReticulumBenchmarks",
      plugins: [.plugin(name: "BenchmarkPlugin", package: "package-benchmark")]
    )
  ],
  swiftLanguageModes: [.v5]
)
