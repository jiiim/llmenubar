// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import AppKit
import CoreServices.AE

/// How long a start at launch waits for the files it needs, by how the app
/// was opened. At login, drives can take a while to mount.
enum LoginLaunch {
    static let loginWait: TimeInterval = 30
    static let otherWait: TimeInterval = 10

    /// Whether macOS opened the app as a login item: its open-application
    /// event then carries `keyAELaunchedAsLogInItem`. Read while that event
    /// is current, in `applicationDidFinishLaunching`.
    static func isLoginItem(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let event,
              event.eventClass == AEEventClass(kCoreEventClass),
              event.eventID == AEEventID(kAEOpenApplication)
        else { return false }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            == OSType(keyAELaunchedAsLogInItem)
    }

    static func wait(atLogin: Bool) -> TimeInterval { atLogin ? loginWait : otherWait }
}
