// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import Foundation
import Metal

/// The memory macOS lets this Mac's GPU use, and the share of it Splash
/// budgets for a model.
enum GPUMemory {
    /// What a Splash started now would see as Metal's recommended working
    /// set, in GiB, or nil when that is not known. Splash caps its memory at
    /// this, less `splashMargin`.
    ///
    /// Metal fixes the figure when a process first asks for it: a later
    /// `sysctl iogpu.wired_limit_mb` reaches only processes started after it
    /// (measured on macOS 27.2). A limit set now is therefore read from the
    /// sysctl, which Metal then reports exactly. With none set, Metal's own
    /// figure stands only if none was set when the app launched or when the
    /// figure was read, since the app may have fixed it before either.
    static func recommendedWorkingSetGiB() -> Double? {
        workingSetGiB(currentWiredLimitMB: wiredLimitMB(), launchWiredLimitMB: launchWiredLimitMB,
                      metalRead: metalRead)
    }

    static func workingSetGiB(
        currentWiredLimitMB: Int?,
        launchWiredLimitMB: Int?,
        metalRead: (wiredLimitMB: Int?, metalBytes: UInt64?)
    ) -> Double? {
        if let current = currentWiredLimitMB, current > 0 { return Double(current) / 1024 }
        guard launchWiredLimitMB == 0, metalRead.wiredLimitMB == 0,
              let bytes = metalRead.metalBytes, bytes > 0 else { return nil }
        return Double(bytes) / Double(1 << 30)
    }

    /// The sysctl as the app launched. Read by `noteLaunch()` before any
    /// window, without touching Metal.
    static let launchWiredLimitMB = wiredLimitMB()

    /// Records the sysctl as the app launches; call first thing.
    static func noteLaunch() { _ = launchWiredLimitMB }

    /// The sysctl and Metal's figure, read together on first use.
    private static let metalRead: (wiredLimitMB: Int?, metalBytes: UInt64?) = (
        wiredLimitMB(), MTLCreateSystemDefaultDevice()?.recommendedMaxWorkingSetSize
    )

    /// `iogpu.wired_limit_mb`, readable without privileges; 0 is the default.
    private static func wiredLimitMB() -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("iogpu.wired_limit_mb", &value, &size, nil, 0) == 0 else { return nil }
        return Int(value)
    }

    /// What Splash keeps back from the working set: the larger of 1 GiB and
    /// 2% of it (`EngineMemoryPolicy` in Splash 1.8.2's
    /// `runtime/engine/MemoryPlan.hpp`).
    static func splashMargin(ofWorkingSet workingSetGiB: Double) -> Double {
        max(1, workingSetGiB * 0.02)
    }

    /// The most Splash 1.8.2 uses, as `EngineMemoryPolicy.hardBudgetBytes`
    /// plans it: the working set less the margin, and automatically also no
    /// more than the Mac's memory less 10%, which a raised
    /// `iogpu.wired_limit_mb` can reach. An explicit `--max-memory` is
    /// capped by the working set alone.
    static func splashBudget(ofWorkingSet workingSetGiB: Double, physicalGiB: Double,
                             maxMemoryGiB: Double? = nil) -> Double {
        let recommended = max(0, workingSetGiB - splashMargin(ofWorkingSet: workingSetGiB))
        if let maxMemoryGiB { return min(maxMemoryGiB, recommended) }
        return min(physicalGiB * 0.9, recommended)
    }

    /// This Mac's memory, in GiB.
    static var physicalGiB: Double { Double(ProcessInfo.processInfo.physicalMemory) / Double(1 << 30) }

    /// An explicit Memory limit (`--max-memory`) in GiB; nil for auto, empty,
    /// or text Splash would refuse.
    static func maxMemoryGiB(_ text: String) -> Double? {
        guard !SplashOptionValues.isAuto(text), let bytes = SplashOptionValues.byteCount(text), bytes > 0 else {
            return nil
        }
        return NSDecimalNumber(decimal: bytes).doubleValue / Double(1 << 30)
    }

    /// `107.5`: one decimal, ASCII digits, in every locale.
    static func text(_ gib: Double) -> String {
        String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), gib)
    }
}
