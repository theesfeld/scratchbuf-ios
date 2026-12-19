// SPDX-License-Identifier: GPL-3.0-or-later
// COPYLEFT 2027 william@theesfeld.net — scratchbuf for iOS & iPadOS

import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// Dynamic Island & Lock Screen Quick-Pin Live Activity for `*scratch*`.
/// Pinned explicitly by the user via `Pin Line to Dynamic Island` in `*scratch* ▾`.
struct ScratchbufLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ScratchbufPinAttributes.self) { context in
            ScratchbufLockScreenPinView(state: context.state)
                .activitySystemActionForegroundColor(Color(red: 0.478, green: 0.635, blue: 0.969))
                .widgetURL(URL(string: "scratchbuf://open"))
        } dynamicIsland: { context in
            let state = context.state
            let accent = Color(red: 0.478, green: 0.635, blue: 0.969)
            let ghost = Color(red: 0.878, green: 0.686, blue: 0.408)

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 5) {
                        Text("*scratch*")
                            .font(.custom("IntelOneMono-Bold", size: 12))
                            .foregroundStyle(accent)
                        Text("L\(state.lineNumber)")
                            .font(.custom("IntelOneMono-Medium", size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.leading, 4)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    Button(intent: DismissPinnedSnippetIntent()) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .background(Color.white.opacity(0.12), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss pinned line")
                    .padding(.trailing, 4)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(state.pinnedText)
                            .font(.custom("IntelOneMono-Medium", size: 14))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .truncationMode(.tail)

                        HStack(spacing: 8) {
                            Button(intent: CopyPinnedSnippetIntent()) {
                                Label(
                                    state.didCopy ? "Copied" : "Copy",
                                    systemImage: state.didCopy ? "checkmark" : "doc.on.doc"
                                )
                                .font(.custom("IntelOneMono-Medium", size: 11))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    (state.didCopy ? ghost.opacity(0.28) : accent.opacity(0.20)),
                                    in: Capsule()
                                )
                                .foregroundStyle(state.didCopy ? ghost : accent)
                            }
                            .buttonStyle(.plain)

                            Spacer(minLength: 0)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
                }
            } compactLeading: {
                Text("*")
                    .font(.custom("IntelOneMono-Bold", size: 15))
                    .foregroundStyle(accent)
                    .padding(.leading, 3)
            } compactTrailing: {
                Text(compactSnippet(state.pinnedText))
                    .font(.custom("IntelOneMono-Medium", size: 11.5))
                    .foregroundStyle(ghost)
                    .lineLimit(1)
                    .padding(.trailing, 3)
            } minimal: {
                Text("*")
                    .font(.custom("IntelOneMono-Bold", size: 13))
                    .foregroundStyle(accent)
            }
            .widgetURL(URL(string: "scratchbuf://open"))
            .keylineTint(accent.opacity(0.85))
        }
        .supplementalActivityFamilies([.small])
    }

    private func compactSnippet(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= 9 { return trimmed }
        return String(trimmed.prefix(8)) + "…"
    }
}

private struct ScratchbufLockScreenPinView: View {
    let state: ScratchbufPinAttributes.ContentState
    @Environment(\.activityFamily) private var activityFamily

    private let accent = Color(red: 0.478, green: 0.635, blue: 0.969)
    private let ghost = Color(red: 0.878, green: 0.686, blue: 0.408)

    var body: some View {
        if activityFamily == .small {
            VStack(alignment: .leading, spacing: 2) {
                Text("*scratch*")
                    .font(.custom("IntelOneMono-Bold", size: 10.5))
                    .foregroundStyle(accent)
                Text(state.pinnedText)
                    .font(.custom("IntelOneMono-Medium", size: 13))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("*scratch*")
                        .font(.custom("IntelOneMono-Bold", size: 12.5))
                        .foregroundStyle(accent)
                    Text("Line \(state.lineNumber)")
                        .font(.custom("IntelOneMono-Regular", size: 11))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Button(intent: DismissPinnedSnippetIntent()) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .background(Color.primary.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss pinned line")
                }

                Text(state.pinnedText)
                    .font(.custom("IntelOneMono-Medium", size: 15))
                    .lineLimit(2)

                HStack {
                    Button(intent: CopyPinnedSnippetIntent()) {
                        Label(
                            state.didCopy ? "Copied" : "Copy",
                            systemImage: state.didCopy ? "checkmark" : "doc.on.doc"
                        )
                        .font(.custom("IntelOneMono-Medium", size: 11))
                        .foregroundStyle(state.didCopy ? ghost : accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            (state.didCopy ? ghost.opacity(0.24) : accent.opacity(0.16)),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }
}
