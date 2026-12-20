// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import Foundation
#if canImport(ActivityKit)
import ActivityKit
#endif

/// Manages the Dynamic Island Quick-Pin Live Activity lifecycle.
@MainActor
public final class LiveActivityManager {
    #if canImport(ActivityKit)
    private var activeActivity: Activity<ScratchbufPinAttributes>?
    #endif

    public var isPinned: Bool {
        #if canImport(ActivityKit)
        return Activity<ScratchbufPinAttributes>.activities.contains {
            $0.activityState == .active || $0.activityState == .stale
        }
        #else
        return false
        #endif
    }

    public init() {}

    @discardableResult
    public func pin(
        text: String,
        lineNumber: Int,
        themeID: ScratchbufThemeID,
        oledBlack: Bool
    ) -> Bool {
        #if canImport(ActivityKit)
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return false }
        let state = ScratchbufPinAttributes.ContentState(
            pinnedText: text,
            lineNumber: lineNumber,
            themeID: themeID,
            oledBlack: oledBlack,
            didCopy: false
        )
        let content = ActivityContent(state: state, staleDate: nil)
        let existing = Activity<ScratchbufPinAttributes>.activities.first {
            $0.activityState == .active || $0.activityState == .stale
        }
        if let existing {
            activeActivity = existing
            let targetID = existing.id
            Task.detached {
                if let live = Activity<ScratchbufPinAttributes>.activities.first(where: { $0.id == targetID }) {
                    await live.update(content)
                }
            }
            return true
        }
        do {
            activeActivity = try Activity.request(
                attributes: ScratchbufPinAttributes(),
                content: content,
                pushType: nil
            )
            return true
        } catch {
            return false
        }
        #else
        return false
        #endif
    }

    public func dismiss() {
        #if canImport(ActivityKit)
        activeActivity = nil
        Task.detached {
            for act in Activity<ScratchbufPinAttributes>.activities {
                await act.end(nil, dismissalPolicy: .immediate)
            }
        }
        #endif
    }
}
