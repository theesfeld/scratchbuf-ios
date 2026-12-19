// SPDX-License-Identifier: GPL-3.0-or-later
// COPYLEFT 2027 william@theesfeld.net — scratchbuf for iOS & iPadOS

import SwiftUI

public struct AboutSheet: View {
    let palette: ScratchbufPalette

    @Environment(\.dismiss) private var dismiss

    private var versionString: String {
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "Version \(ver) (Build \(build))"
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    // Header Hero
                    VStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 19, style: .continuous)
                                .fill(palette.bgElevated)
                                .frame(width: 84, height: 84)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 19, style: .continuous)
                                        .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
                                )
                            HStack(spacing: 4) {
                                Text("*")
                                    .font(.system(size: 40, weight: .bold, design: .monospaced))
                                    .foregroundStyle(palette.accent)
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(palette.ghostFG)
                                    .frame(width: 5, height: 34)
                            }
                        }
                        .accessibilityHidden(true)

                        Text(ScratchbufBranding.appDisplayName)
                            .font(.system(.title2, design: .monospaced, weight: .bold))
                            .foregroundStyle(palette.fgPrimary)

                        Text(versionString)
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(palette.fgSecondary)
                    }
                    .padding(.top, 8)

                    // Copyleft & Open Source License Card (Native Vector CopyleftSymbol)
                    VStack(alignment: .leading, spacing: 12) {
                        Text("COPYLEFT & OPEN SOURCE LICENSE")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(palette.fgSecondary)

                        CopyleftNoticeRow(
                            font: .system(.subheadline, design: .monospaced, weight: .bold),
                            color: palette.fgPrimary
                        )

                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.caption)
                                .foregroundStyle(palette.accent)
                            Text(ScratchbufBranding.licenseName)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(palette.accent)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(palette.accent.opacity(0.14)))

                        Text("Free, copyleft open-source software with an explicit GPLv3 Section 7 Apple App Store permission. All redistributions, forks, and derivative works must credit william@theesfeld.net and remain under GNU GPLv3-or-later.")
                            .font(.footnote)
                            .foregroundStyle(palette.fgSecondary)

                        Divider().overlay(palette.borderSubtle)

                        if let repoURL = URL(string: ScratchbufBranding.githubRepoURLString) {
                            Link(destination: repoURL) {
                                Label("View Source on GitHub", systemImage: "arrow.up.right.square")
                                    .font(.subheadline.weight(.medium))
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            }
                        }

                        if let issuesURL = URL(string: ScratchbufBranding.githubIssuesURLString) {
                            Link(destination: issuesURL) {
                                Label("Report an Issue / Feature Request", systemImage: "ladybug")
                                    .font(.subheadline.weight(.medium))
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            }
                        }

                        NavigationLink {
                            OfflineLicenseView(palette: palette)
                        } label: {
                            Label("Read GNU GPLv3 License (Offline)", systemImage: "doc.plaintext")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                    }
                    .padding(16)
                    .background(cardBackground)

                    // Privacy Card
                    VStack(alignment: .leading, spacing: 10) {
                        Text("PRIVACY & ARCHITECTURE")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(palette.fgSecondary)

                        Text("100% offline. Zero network requests, zero tracking, zero ads, zero accounts, and zero third-party analytics SDKs. Your *scratch* buffer, snapshots, and preferences stay strictly on your device (and sync only if you explicitly link a Files / iCloud Drive plain-text file).")
                            .font(.footnote)
                            .foregroundStyle(palette.fgSecondary)

                        Text("Typography includes Intel One Mono (SIL Open Font License 1.1).")
                            .font(.caption)
                            .foregroundStyle(palette.fgSecondary)
                    }
                    .padding(16)
                    .background(cardBackground)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .background(palette.bgCanvas)
            .navigationTitle("About")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(palette.bgElevated)
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
            )
    }
}

private struct OfflineLicenseView: View {
    let palette: ScratchbufPalette

    private static let licenseSummary = """
    scratchbuf (*scratch*) for iOS & iPadOS
    COPYLEFT 2027 william@theesfeld.net

    GNU General Public License v3.0 or later (GPL-3.0-or-later)

    ATTRIBUTION REQUIREMENT (GPLv3 Section 7(b)):
    All source distributions, forks, documentation, and derivative works of this software must preserve reasonable attribution crediting william@theesfeld.net as the original author of scratchbuf.

    APPLE APP STORE ADDITIONAL PERMISSION (GPLv3 Section 7):
    As an additional permission under Section 7 of the GNU General Public License version 3, the original author (william@theesfeld.net) grants permission to distribute binaries of this program through the Apple App Store and TestFlight under Apple's standard distribution terms, while all source code and derivative works remain governed by the strong copyleft terms of GNU GPLv3-or-later.

    NO WARRANTY:
    This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the full LICENSE file in the public repository at https://github.com/theesfeld/scratchbuf-ios for complete terms.
    """

    var body: some View {
        ScrollView {
            Text(Self.licenseSummary)
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(palette.fgPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding(16)
        }
        .background(palette.bgCanvas)
        .navigationTitle("GNU GPLv3 License")
        .navigationBarTitleDisplayMode(.inline)
    }
}
