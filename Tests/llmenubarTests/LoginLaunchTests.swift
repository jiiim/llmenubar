// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import AppKit
import CoreServices.AE
import XCTest
@testable import llmenubar

final class LoginLaunchTests: XCTestCase {
    private func openApplication(propData: OSType?) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass),
            eventID: AEEventID(kAEOpenApplication),
            targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        if let propData {
            event.setParam(NSAppleEventDescriptor(enumCode: propData), forKeyword: AEKeyword(keyAEPropData))
        }
        return event
    }

    func testALoginItemLaunchIsToldFromOthers() {
        XCTAssertTrue(LoginLaunch.isLoginItem(openApplication(propData: OSType(keyAELaunchedAsLogInItem))))
        XCTAssertFalse(LoginLaunch.isLoginItem(openApplication(propData: nil)))
        XCTAssertFalse(LoginLaunch.isLoginItem(openApplication(propData: OSType(keyAELaunchedAsServiceItem))))
        XCTAssertFalse(LoginLaunch.isLoginItem(nil))
    }

    func testALoginLaunchWaitsLonger() {
        XCTAssertEqual(LoginLaunch.wait(atLogin: true), 30)
        XCTAssertEqual(LoginLaunch.wait(atLogin: false), 10)
    }

    func testAnUnmountedVolumeIsNamed() {
        let mounted: (String) -> Bool = { $0 == "/Volumes/aa" }
        XCTAssertNil(PathText.unmountedVolume(of: "/Volumes/aa/models", fileExists: mounted))
        XCTAssertEqual(PathText.unmountedVolume(of: "/Volumes/bb/models", fileExists: mounted), "/Volumes/bb")
        XCTAssertEqual(PathText.unmountedVolume(of: "/Volumes//bb/", fileExists: mounted), "/Volumes/bb")
        XCTAssertNil(PathText.unmountedVolume(of: "/Users/me/models", fileExists: mounted))
        XCTAssertNil(PathText.unmountedVolume(of: "/Volumes", fileExists: mounted))
        XCTAssertNil(PathText.unmountedVolume(of: "Volumes/bb/models", fileExists: mounted), "a relative path is on no volume")
    }
}
