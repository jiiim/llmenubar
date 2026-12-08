// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import XCTest

@testable import llmenubar

/// A listing that is too big is no verdict, as a missing size is none.
final class HubListingCapTests: XCTestCase {
    /// Answers every request with a body of `HubListingCapTests.size` bytes.
    final class BodyProtocol: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var size = 0
        nonisolated(unsafe) static var declaresLength = true
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            var headers: [String: String] = [:]
            if Self.declaresLength { headers["Content-Length"] = String(Self.size) }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(repeating: 0x20, count: Self.size))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private func read(size: Int, declaresLength: Bool) async -> Data? {
        BodyProtocol.size = size
        BodyProtocol.declaresLength = declaresLength
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BodyProtocol.self]
        let session = URLSession(configuration: configuration)
        let request = URLRequest(url: URL(string: "https://huggingface.co/api/models/a/b/revision/main?blobs=true")!)
        return await HubModelFiles.boundedData(for: request, using: session)?.0
    }

    func testTheCapIsAFewMegabytes() {
        XCTAssertEqual(HubModelFiles.maximumListingBytes, 4_194_304)
        XCTAssertTrue(HubModelFiles.isWithinListingCap(declaredLength: 20_000))
        XCTAssertTrue(HubModelFiles.isWithinListingCap(declaredLength: -1), "no declared length is counted as it arrives")
        XCTAssertTrue(HubModelFiles.isWithinListingCap(declaredLength: Int64(HubModelFiles.maximumListingBytes)))
        XCTAssertFalse(HubModelFiles.isWithinListingCap(declaredLength: Int64(HubModelFiles.maximumListingBytes) + 1))
    }

    func testAListingUnderTheCapIsRead() async {
        let data = await read(size: 50_000, declaresLength: true)
        XCTAssertEqual(data?.count, 50_000)
    }

    func testAResponseThatDeclaresMoreThanTheCapIsRefused() async {
        let data = await read(size: HubModelFiles.maximumListingBytes + 1, declaresLength: true)
        XCTAssertNil(data)
    }

    func testAResponseThatDoesNotDeclareItsLengthIsStoppedAtTheCap() async {
        let data = await read(size: HubModelFiles.maximumListingBytes + 1, declaresLength: false)
        XCTAssertNil(data)
    }

    /// Sends a listing that is over the cap, as it declares or without saying,
    /// and never finishes, so only a cancelled request ever stops it.
    final class StalledProtocol: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var declaresLength = true
        nonisolated(unsafe) static var stopped: XCTestExpectation?
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let size = HubModelFiles.maximumListingBytes + 1
            let headers = Self.declaresLength ? ["Content-Length": String(size)] : [:]
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            // A declared length is refused before the body; an undeclared one
            // only once more than the cap has arrived.
            client?.urlProtocol(self, didLoad: Data(repeating: 0x20, count: Self.declaresLength ? 1_024 : size))
        }
        override func stopLoading() { Self.stopped?.fulfill() }
    }

    private func assertRefusedAndCancelled(declaresLength: Bool) async {
        let stopped = expectation(description: "the request is stopped")
        stopped.assertForOverFulfill = false
        StalledProtocol.declaresLength = declaresLength
        StalledProtocol.stopped = stopped
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StalledProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            StalledProtocol.stopped = nil
            session.invalidateAndCancel()
        }
        let request = URLRequest(url: URL(string: "https://huggingface.co/api/models/a/b/revision/main?blobs=true")!)
        let result = await HubModelFiles.boundedData(for: request, using: session)
        XCTAssertNil(result)
        await fulfillment(of: [stopped], timeout: 5)
    }

    func testAResponseRefusedByItsDeclaredLengthIsCancelled() async {
        await assertRefusedAndCancelled(declaresLength: true)
    }

    func testAResponseStoppedAtTheCapIsCancelled() async {
        await assertRefusedAndCancelled(declaresLength: false)
    }
}
