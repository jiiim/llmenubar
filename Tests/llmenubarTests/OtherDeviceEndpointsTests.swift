// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import XCTest

@testable import llmenubar

final class OtherDeviceEndpointsTests: XCTestCase {
    private let names = LocalNetworkNames(hostName: "Jims-Mac.local", ipv4: "192.168.1.20")

    func testAnAllNetworksServerIsReachedByTheMacsNames() {
        let entries = OtherDeviceEndpoints.entries(host: "0.0.0.0", port: 8000, names: names)
        XCTAssertEqual(entries.map(\.label), ["Jims-Mac.local", "192.168.1.20"])
        XCTAssertEqual(entries[0].openAI?.absoluteString, "http://Jims-Mac.local:8000/v1")
        XCTAssertEqual(entries[1].anthropic?.absoluteString, "http://192.168.1.20:8000")
    }

    func testAServerOnOneAddressNeedsNoOtherNames() {
        XCTAssertEqual(OtherDeviceEndpoints.entries(host: "127.0.0.1", port: 8000, names: names), [])
        XCTAssertEqual(OtherDeviceEndpoints.entries(host: "192.168.1.5", port: 8000, names: names), [])
    }

    func testMissingNamesAreLeftOut() {
        let entries = OtherDeviceEndpoints.entries(
            host: "0.0.0.0", port: 9, names: LocalNetworkNames(hostName: nil, ipv4: "10.0.0.2"))
        XCTAssertEqual(entries.map(\.label), ["10.0.0.2"])
    }

    func testTheRealNamesHaveTheExpectedShape() {
        let current = LocalNetworkNames.current()
        if let host = current.hostName { XCTAssertTrue(host.hasSuffix(".local"), host) }
        if let ip = current.ipv4 {
            var address = in_addr()
            XCTAssertEqual(inet_pton(AF_INET, ip, &address), 1, ip)
            XCTAssertFalse(ip.hasPrefix("127.") || ip.hasPrefix("169.254."))
        }
    }
}

final class PrivateIPv4Tests: XCTestCase {
    func testTheThreePrivateRangesAreAcceptedAtTheirEdges() {
        for address in ["10.0.0.0", "10.255.255.255", "172.16.0.0", "172.31.255.255", "192.168.0.0", "192.168.255.255"] {
            XCTAssertTrue(LocalNetworkNames.isPrivateIPv4(address), address)
        }
    }

    func testAddressesJustOutsideEachRangeAreNot() {
        for address in ["9.255.255.255", "11.0.0.0", "172.15.255.255", "172.32.0.0", "192.167.255.255", "192.169.0.0"] {
            XCTAssertFalse(LocalNetworkNames.isPrivateIPv4(address), address)
        }
    }

    func testPublicLinkLocalAndLoopbackAddressesAreNot() {
        for address in ["8.8.8.8", "203.0.113.7", "169.254.10.1", "127.0.0.1", "100.64.0.1", "0.0.0.0"] {
            XCTAssertFalse(LocalNetworkNames.isPrivateIPv4(address), address)
        }
    }

    func testTextThatIsNotAnAddressIsNot() {
        for text in ["", "10.0.0", "10.0.0.0.1", "10.0.0.256", "10.0.0.-1", "10..0.1", "a.b.c.d", "010.0.0.1x", "fe80::1"] {
            XCTAssertFalse(LocalNetworkNames.isPrivateIPv4(text), text)
        }
    }

    func testTheLowestNumberedInterfaceWithAPrivateAddressWins() {
        let found = [
            (name: "en10", address: "192.168.1.30"),
            (name: "en2", address: "10.0.0.2"),
            (name: "en0", address: "203.0.113.9"),
            (name: "en1", address: "169.254.3.4"),
        ]
        XCTAssertEqual(LocalNetworkNames.preferred(from: found), "10.0.0.2", "en0 is public and en1 link-local, and en2 sorts before en10")
        XCTAssertNil(LocalNetworkNames.preferred(from: [(name: "en0", address: "203.0.113.9")]))
        XCTAssertNil(LocalNetworkNames.preferred(from: []))
    }
}
