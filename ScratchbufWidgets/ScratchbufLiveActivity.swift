// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// Dynamic Island & Lock Screen Quick-Pin Live Activity for `*scratch*`.
/// Pinned explicitly by the user via `Pin Current Line` in `*scratch* ▾`.
struct ScratchbufLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ScratchbufPinAttributes.self) { context in
            ScratchbufLockScreenPinView(state: context.state)
                .widgetURL(URL(string: "scratchbuf://open"))
        } dynamicIsland: { context in
            let state = context.state
            let accent = Color(red: 0.510, green: 0.667, blue: 1.0)
            let ghost = Color(red: 0.984, green: 0.749, blue: 0.141)

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text("*scratch*")
                        .font(.custom("IntelOneMono-Bold", size: 12, relativeTo: .caption))
                        .foregroundStyle(accent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .dynamicTypeSize(.xSmall ... .xLarge)
                        .padding(.leading, 4)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    HStack(spacing: 4) {
                        Text("L\(state.lineNumber)")
                            .font(.custom("IntelOneMono-Medium", size: 10.5, relativeTo: .caption2))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        Button(intent: DismissPinnedSnippetIntent()) {
                            ZStack {
                                Circle()
                                    .fill(Color.white.opacity(0.14))
                                    .frame(width: 26, height: 26)
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(minWidth: 36, minHeight: 36)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss pinned line")
                    }
                    .dynamicTypeSize(.xSmall ... .xLarge)
                    .padding(.trailing, 2)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(state.pinnedText)
                            .font(.custom("IntelOneMono-Medium", size: 14, relativeTo: .subheadline))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .minimumScaleFactor(0.85)
                            .truncationMode(.tail)

                        HStack(spacing: 8) {
                            Button(intent: CopyPinnedSnippetIntent()) {
                                Label(
                                    state.didCopy ? "Copied" : "Copy",
                                    systemImage: state.didCopy ? "checkmark" : "doc.on.doc"
                                )
                                .font(.custom("IntelOneMono-Medium", size: 11, relativeTo: .caption))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    (state.didCopy ? ghost.opacity(0.28) : accent.opacity(0.20)),
                                    in: Capsule()
                                )
                                .foregroundStyle(state.didCopy ? ghost : accent)
                                .frame(minWidth: 44, minHeight: 36, alignment: .leading)
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)

                            Spacer(minLength: 0)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .dynamicTypeSize(.xSmall ... .xLarge)
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
                }
            } compactLeading: {
                Text("*")
                    .font(.custom("IntelOneMono-Bold", size: 15, relativeTo: .subheadline))
                    .foregroundStyle(accent)
                    .dynamicTypeSize(.xSmall ... .large)
                    .padding(.leading, 3)
            } compactTrailing: {
                Text(state.pinnedText.trimmingCharacters(in: .whitespacesAndNewlines))
                    .font(.custom("IntelOneMono-Medium", size: 11.5, relativeTo: .caption2))
                    .monospacedDigit()
                    .foregroundStyle(ghost)
                    .lineLimit(1)
                    .minimumScaleFactor(0.80)
                    .truncationMode(.tail)
                    .frame(maxWidth: 56, alignment: .trailing)
                    .dynamicTypeSize(.xSmall ... .large)
                    .padding(.trailing, 3)
            } minimal: {
                Text("*")
                    .font(.custom("IntelOneMono-Bold", size: 13, relativeTo: .caption))
                    .foregroundStyle(accent)
                    .dynamicTypeSize(.xSmall ... .large)
            }
            .widgetURL(URL(string: "scratchbuf://open"))
            .keylineTint(accent.opacity(0.85))
        }
        .supplementalActivityFamilies([.small])
    }
}

private struct ScratchbufLockScreenPinView: View {
    let state: ScratchbufPinAttributes.ContentState
    @Environment(\.activityFamily) private var activityFamily
    @Environment(\.colorScheme) private var colorScheme

    private var accent: Color {
        colorScheme == .dark
            ? Color(red: 0.510, green: 0.667, blue: 1.0)
            : Color(red: 0.114, green: 0.306, blue: 0.847)
    }

    private var ghost: Color {
        colorScheme == .dark
            ? Color(red: 0.984, green: 0.749, blue: 0.141)
            : Color(red: 0.541, green: 0.263, blue: 0.0)
    }

    var body: some View {
        Group {
            if activityFamily == .small {
                VStack(alignment: .leading, spacing: 2) {
                    Text("*scratch*")
                        .font(.custom("IntelOneMono-Bold", size: 10.5, relativeTo: .caption2))
                        .foregroundStyle(accent)
                        .lineLimit(1)
                    Text(state.pinnedText)
                        .font(.custom("IntelOneMono-Medium", size: 13, relativeTo: .footnote))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text("*scratch*")
                            .font(.custom("IntelOneMono-Bold", size: 12.5, relativeTo: .caption))
                            .foregroundStyle(accent)
                        Text("Line \(state.lineNumber)")
                            .font(.custom("IntelOneMono-Regular", size: 11, relativeTo: .caption2))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Button(intent: DismissPinnedSnippetIntent()) {
                            ZStack {
                                Circle()
                                    .fill(Color.primary.opacity(0.10))
                                    .frame(width: 26, height: 26)
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss pinned line")
                    }

                    Text(state.pinnedText)
                        .font(.custom("IntelOneMono-Medium", size: 15, relativeTo: .body))
                        .lineLimit(2)

                    HStack {
                        Button(intent: CopyPinnedSnippetIntent()) {
                            Label(
                                state.didCopy ? "Copied" : "Copy",
                                systemImage: state.didCopy ? "checkmark" : "doc.on.doc"
                            )
                            .font(.custom("IntelOneMono-Medium", size: 11.5, relativeTo: .caption))
                            .foregroundStyle(state.didCopy ? ghost : accent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                (state.didCopy ? ghost.opacity(0.20) : accent.opacity(0.14)),
                                in: Capsule()
                            )
                            .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Spacer(minLength: 0)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
        .activitySystemActionForegroundColor(accent)
    }
}
