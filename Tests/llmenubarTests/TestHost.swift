// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import Darwin
import Foundation

@testable import llmenubar

/// What a test must not take from the machine it runs on: a port that happens
/// to be free, and a Splash that happens to be installed.
enum TestHost {
    /// A Splash path for a test that only needs some path. Nothing is there, so
    /// no test can come to depend on the Splash installed on this machine.
    static let splashPath = "/nonexistent/llmenubar-tests/splash"

    /// An inspector that reports a Splash 1.7.8 with no option list, without
    /// running anything, for tests of what `SplashDerivedState.compute` reads
    /// besides Splash.
    static let stubInspection: SplashDerivedState.SplashInspector = { _ in
        (SplashBuild(identity: .splash(version: "1.7.8"), serveFlags: []), nil)
    }

    /// A TCP port the OS handed out and then released: bound to 0 on loopback,
    /// read back, closed. The app's default, 8000, is where a real Splash
    /// server may be listening, so tests that start a server use this.
    static func freePort() -> Int {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        precondition(descriptor >= 0, "socket() failed")
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        precondition(bound == 0, "bind() failed")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(descriptor, $0, &length)
            }
        }
        precondition(named == 0, "getsockname() failed")
        return Int(UInt16(bigEndian: address.sin_port))
    }
}
