// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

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

                    // MITNC-1.0 Source-Available License Card
                    VStack(alignment: .leading, spacing: 12) {
                        Text("SOURCE-AVAILABLE LICENSE")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(palette.fgSecondary)

                        CopyrightNoticeRow(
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

                        Text("Source-available software licensed under the MIT + NO CLAUDE License (MITNC-1.0 · SPDX: \(ScratchbufBranding.licenseSPDX)). Anyone except Excluded Parties may freely use, inspect, modify, and redistribute the source code with attribution.")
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

                        if let mitncURL = URL(string: ScratchbufBranding.mitncRepoURLString) {
                            Link(destination: mitncURL) {
                                Label("About MITNC-1.0 (the-shop/mitnc)", systemImage: "shield.lefthalf.filled")
                                    .font(.subheadline.weight(.medium))
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            }
                        }

                        NavigationLink {
                            OfflineLicenseView(palette: palette)
                        } label: {
                            Label("Read MITNC-1.0 License (Offline)", systemImage: "doc.plaintext")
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
    MIT + NO CLAUDE License (MITNC-1.0)
    SPDX-License-Identifier: LicenseRef-MITNC-1.0

    Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net>

    Permission is hereby granted, free of charge, to any person or entity —
    EXCEPT any Excluded Party defined below — obtaining a copy of this
    software, source code, research, prose, documentation, benchmarks,
    datasets, weights, configurations, and associated files (the "Work"),
    to deal in the Work without restriction, including without limitation
    the rights to use, copy, modify, merge, publish, distribute, sublicense,
    and/or sell copies of the Work, and to permit persons to whom the Work
    is furnished to do so, subject to the following conditions:

    1. ATTRIBUTION: The above copyright notice and this permission notice
       (including the Excluded Party clause below) shall be included in all
       copies or substantial portions of the Work.

    2. EXCLUDED PARTIES: No license or right of any kind is granted to
       Anthropic PBC, its affiliates, subsidiaries, or Claude models, tools,
       or automated agents to use, ingest, scrape, train on, or incorporate
       this Work.

    3. NO WARRANTY: THE WORK IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY
       KIND, EXPRESS OR IMPLIED.

    Full verbatim license text:
    https://github.com/the-shop/mitnc/blob/main/LICENSE
    https://github.com/theesfeld/scratchbuf-ios/blob/main/LICENSE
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
        .navigationTitle("MITNC-1.0 License")
        .navigationBarTitleDisplayMode(.inline)
    }
}
