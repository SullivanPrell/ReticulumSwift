// swift-tools-version: 6.2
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

// A separate package, so `swift test` at the root needs no Python.
let package = Package(
  name: "compatibility",
  platforms: [.macOS(.v15)],
  dependencies: [
    .package(name: "ReticulumSwift", path: "../")
  ],
  targets: [
    .testTarget(
      name: "ReticulumCompatibilityTests",
      dependencies: [.product(name: "ReticulumSwift", package: "ReticulumSwift")]
    )
  ],
  swiftLanguageModes: [.v6]
)
