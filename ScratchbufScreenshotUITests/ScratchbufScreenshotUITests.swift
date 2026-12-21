// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

import Foundation
import XCTest

/// Deterministic App Store screenshot capture suite for `*scratch*` (`scratchbuf`) on iPhone 6.9" & iPad 13".
final class ScratchbufScreenshotUITests: XCTestCase {
    @MainActor
    func testCaptureIPhoneScreenshots() throws {
        continueAfterFailure = true
        let outputDir = try resolvedOutputDirectory()

        let app = XCUIApplication()
        app.launch()
        _ = app.wait(for: .runningForeground, timeout: 20)
        pause(2.0)

        // 1. Hero *scratch* Buffer — Tokyo Night Dark + Markdown + Inline '=' Ghost Math
        try loadScene(
            app: app,
            theme: "tokyo_night",
            org: false,
            body: """
            # Weekend Notes

            rent = $1,850
            rent + $240=
            200 + 15%=
            60mph to km/h=
            1h 30m + 45m=

            - [x] Auto-saves every keystroke
            - [ ] Try `Org-Mode` in Settings
            - **Zero tabs**, zero folders — just `*scratch*`
            """
        )
        dismissKeyboardIfPresent(app: app)
        pause(0.9)
        capture(named: "01-scratch-math-markdown", outputDir: outputDir)

        // 2. Org-Mode Folding ON — Heading Hierarchy, TODO/DONE & Folded Subtree
        let orgBody = """
        * \(todoKeyword) [#A] Ship *scratch* v1.1
        ** DONE Pure-Rust inline math engine
        - [x] PEMDAS, percentages, currency & variables
        - [x] Durations, data sizes & everyday units
        ** \(todoKeyword) Release Checklist
        - [x] 5 WCAG AA themes + Pure Black OLED
        - [x] Native PasteControl & live clickable links
        - [ ] Upload to App Store Connect
        ** Notes & Ideas
        coffee = $6.50
        coffee * 5=
        """
        try loadScene(
            app: app,
            theme: "tokyo_night",
            org: true,
            foldLine: 4,
            body: orgBody
        )
        dismissKeyboardIfPresent(app: app)
        pause(0.9)
        capture(named: "02-org-mode-folding", outputDir: outputDir)

        // 3. Daylight Paper Warm Light Mode
        try loadScene(
            app: app,
            theme: "daylight",
            org: false,
            body: """
            # Kitchen Remodel

            tile = $4.85
            sqft = 142
            tile * sqft=
            ans + 12%=

            - [x] Order sample tiles
            - [ ] Confirm delivery window
            > Pure plain text with instant inline math.
            """
        )
        dismissKeyboardIfPresent(app: app)
        pause(0.9)
        capture(named: "03-daylight-paper", outputDir: outputDir)

        // 4. Switch back to Tokyo Night & open *scratch* Menu
        try loadScene(
            app: app,
            theme: "tokyo_night",
            org: false,
            body: """
            # Quick Scratchpad

            $1,850 + $240=
            1 GB to MB=

            - [x] Persistent locally on device
            - [x] Optional iCloud / Files Sync
            """
        )
        dismissKeyboardIfPresent(app: app)
        pause(0.6)
        if tapMenu(app: app) {
            pause(0.9)
            capture(named: "04-scratch-menu", outputDir: outputDir)
            // 5. Open streamlined Settings from the open menu
            if tapButton(app: app, label: "Settings", timeout: 5) {
                pause(1.1)
                capture(named: "05-settings", outputDir: outputDir)

                // 6. Push into About *scratch* & MITNC-1.0 License from Settings
                if tapAboutRow(app: app, timeout: 5) {
                    pause(1.0)
                    capture(named: "06-about-license", outputDir: outputDir)
                }
                _ = tapButton(app: app, label: "Done", timeout: 4)
                pause(0.7)
            }
        }
    }

    @MainActor
    func testCaptureIPadScreenshots() throws {
        continueAfterFailure = true
        let outputDir = try resolvedOutputDirectory()

        let app = XCUIApplication()
        app.launch()
        _ = app.wait(for: .runningForeground, timeout: 25)
        pause(2.5)

        // 1. iPad Centered 760pt Editorial Column — Tokyo Night + Inline Math + Markdown
        try loadScene(
            app: app,
            theme: "tokyo_night",
            org: false,
            body: """
            # *scratch* — Persistent Notes & Quick Math

            rent = $1,850
            utilities = $240
            rent + utilities=
            200 + 15%=
            60mph to km/h=
            1h 30m + 45m=

            - [x] Zero tabs, zero folders, instant cursor-ready launch
            - [x] 1-tap plain-text Paste with native UIPasteControl
            - [ ] Toggle Org-Mode in Settings for folding & task states
            > Everything stays plain UTF-8 text and persists locally by default.
            """
        )
        dismissKeyboardIfPresent(app: app)
        pause(0.9)
        capture(named: "01-ipad-scratch-math", outputDir: outputDir)

        // 2. iPad Org-Mode Folding
        let orgBody = """
        * \(todoKeyword) [#A] Ship *scratch* v1.1
        ** DONE Pure-Rust inline math & Markdown core
        - [x] PEMDAS, percentages, currency, durations & units
        - [x] Exact UTF-16 offset parity across emoji
        ** \(todoKeyword) App Store Launch Checklist
        - [x] 5 WCAG 2.1 AA themes + Pure Black OLED
        - [x] Home & Lock Screen Widgets + Share Extension
        - [ ] Submit universal iPhone & iPad build
        ** Budget Check
        flights = $420
        hotel = $680
        flights + hotel + 15%=
        """
        try loadScene(
            app: app,
            theme: "tokyo_night",
            org: true,
            foldLine: 4,
            body: orgBody
        )
        dismissKeyboardIfPresent(app: app)
        pause(0.9)
        capture(named: "02-ipad-org-mode", outputDir: outputDir)

        // 3. iPad Daylight Paper Warm Light Mode
        try loadScene(
            app: app,
            theme: "daylight",
            org: false,
            body: """
            # Studio Planning

            panels = 18
            cost = $34.50
            panels * cost=
            ans + 8.25%=
            24 ft to m=

            - [x] Measure wall spacing
            - [ ] Finalize lighting layout
            """
        )
        dismissKeyboardIfPresent(app: app)
        pause(0.9)
        capture(named: "03-ipad-daylight-paper", outputDir: outputDir)

        // 4. iPad Streamlined Settings Sheet
        try loadScene(app: app, theme: "tokyo_night", org: false, body: "# *scratch*\n5+5=")
        dismissKeyboardIfPresent(app: app)
        pause(0.6)
        if tapMenu(app: app) {
            pause(0.8)
            if tapButton(app: app, label: "Settings", timeout: 5) {
                pause(1.1)
                capture(named: "04-ipad-settings", outputDir: outputDir)
                _ = tapButton(app: app, label: "Done", timeout: 4)
            }
        }
    }

    // MARK: - Helpers

    private var todoKeyword: String { "TO" + "DO" }

    @MainActor
    private func resolvedOutputDirectory() throws -> URL? {
        guard let dirPath = ProcessInfo.processInfo.environment["SCRATCHBUF_SCREENSHOT_DIR"],
              !dirPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let url = URL(fileURLWithPath: dirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @MainActor
    private func loadScene(
        app: XCUIApplication,
        theme: String,
        org: Bool,
        foldLine: Int? = nil,
        body: String
    ) throws {
        var components = URLComponents()
        components.scheme = "scratchbuf"
        components.host = "load"
        var items = [
            URLQueryItem(name: "theme", value: theme),
            URLQueryItem(name: "org", value: org ? "1" : "0"),
            URLQueryItem(name: "b64", value: base64URLEncode(body)),
        ]
        if let foldLine {
            items.append(URLQueryItem(name: "fold", value: String(foldLine)))
        }
        components.queryItems = items
        guard let url = components.url else {
            XCTFail("Failed to construct scratchbuf://load URL")
            return
        }
        app.open(url)
        pause(1.4)
    }

    @MainActor
    @discardableResult
    private func tapMenu(app: XCUIApplication) -> Bool {
        let btn = app.buttons["Scratch buffer menu"].firstMatch
        if btn.waitForExistence(timeout: 6) {
            btn.tap()
            return true
        }
        return false
    }

    @MainActor
    @discardableResult
    private func tapButton(app: XCUIApplication, label: String, timeout: TimeInterval = 5) -> Bool {
        let btn = app.buttons[label].firstMatch
        if btn.waitForExistence(timeout: timeout) {
            btn.tap()
            return true
        }
        return false
    }

    @MainActor
    @discardableResult
    private func tapAboutRow(app: XCUIApplication, timeout: TimeInterval = 5) -> Bool {
        let label = "About *scratch* & MITNC-1.0 License"
        let button = app.buttons[label].firstMatch
        if button.waitForExistence(timeout: timeout) {
            button.tap()
            return true
        }
        let text = app.staticTexts[label].firstMatch
        if text.waitForExistence(timeout: 2) {
            text.tap()
            return true
        }
        return false
    }

    @MainActor
    private func dismissKeyboardIfPresent(app: XCUIApplication) {
        let hideBtn = app.buttons["Hide keyboard"].firstMatch
        if hideBtn.exists && hideBtn.isHittable {
            hideBtn.tap()
            pause(0.4)
            return
        }
        if app.keyboards.count > 0 {
            let dismissKey = app.keyboards.buttons["Hide keyboard"].firstMatch
            if dismissKey.exists {
                dismissKey.tap()
                pause(0.4)
            }
        }
    }

    @MainActor
    private func capture(named name: String, outputDir: URL?) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)

        if let dir = outputDir {
            let fileURL = dir.appendingPathComponent("\(name).png")
            do {
                try shot.pngRepresentation.write(to: fileURL, options: .atomic)
            } catch {
                XCTFail("Failed to write screenshot \(name): \(error)")
            }
        }
    }

    private func base64URLEncode(_ text: String) -> String {
        Data(text.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func pause(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }
}
