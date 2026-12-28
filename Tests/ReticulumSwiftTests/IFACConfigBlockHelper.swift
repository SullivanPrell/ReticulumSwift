//===----------------------------------------------------------------------===//
// Copyright (c) 2026 ReticulumSwift contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import XCTest

@testable import ReticulumSwift

/// Configure an interface's IFAC the way a config file does, for tests.
///
/// Every IFAC assertion in this package goes through `Reticulum.applyIfacConfiguration`, the entry
/// point `synthesizeInterfaces` uses, so the tests cover the production path. Keys are spelled as
/// in a config block, so the tests also cover the spellings Python accepts.
func configureIfacFromConfigBlock(
  on interface: any Interface,
  netname: String? = nil,
  netkey: String? = nil,
  sizeBits: Int? = nil
) {
  var parameters: [String: String] = [:]
  if let netname { parameters["network_name"] = netname }
  if let netkey { parameters["passphrase"] = netkey }
  if let sizeBits { parameters["ifac_size"] = String(sizeBits) }
  Reticulum.applyIfacConfiguration(
    to: interface,
    from: ReticulumConfig.InterfaceConfig(
      name: interface.name,
      type: "UDPInterface",
      enabled: true,
      parameters: parameters))
}
