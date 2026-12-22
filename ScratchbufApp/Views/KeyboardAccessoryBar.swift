// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

#if canImport(UIKit)
import UIKit

/// Adaptive keyboard accessory bar with Dynamic Type scaling, 44pt+ HIG hit targets, and themed `.iconOnly` `UIPasteControl`.
///
/// Single outer iOS 26 `.regular` glass / Reduce Transparency matte surface with plain translucent inner pills.
/// - `UIPasteControl` uses `.iconOnly` matched to theme `pillBG` to reclaim horizontal room on iPhones without paste prompts.
/// - `=` hides cleanly when `ghostMathEnabled == false`.
/// - Checkbox pill (`- [ ]`) appears whenever `markdownEnabled || orgModeEnabled`.
/// - Indent pill indents whole lines (or smart-folds headings / stamps active math) and exposes Outdent & Fold via long-press.
/// - Org-Mode exposes `*` heading cycle and one-tap `TODO` (`none -> TODO -> DONE -> none`) cycle pills.
@MainActor
public final class KeyboardAccessoryBar: UIInputView {
    public struct Callbacks {
        public var onInsertEquals: @MainActor () -> Void
        public var onInsertTab: @MainActor () -> Void
        public var onOutdent: @MainActor () -> Void
        public var onInsertOrgHeading: @MainActor () -> Void
        public var onCycleOrgTodo: @MainActor () -> Void
        public var onInsertCheckbox: @MainActor () -> Void
        public var onCycleFold: @MainActor () -> Void
        public var onUndo: @MainActor () -> Void
        public var onRedo: @MainActor () -> Void
        public var onDismissKeyboard: @MainActor () -> Void

        public init(
            onInsertEquals: @escaping @MainActor () -> Void,
            onInsertTab: @escaping @MainActor () -> Void,
            onOutdent: @escaping @MainActor () -> Void = {},
            onInsertOrgHeading: @escaping @MainActor () -> Void,
            onCycleOrgTodo: @escaping @MainActor () -> Void = {},
            onInsertCheckbox: @escaping @MainActor () -> Void,
            onCycleFold: @escaping @MainActor () -> Void = {},
            onUndo: @escaping @MainActor () -> Void,
            onRedo: @escaping @MainActor () -> Void,
            onDismissKeyboard: @escaping @MainActor () -> Void
        ) {
            self.onInsertEquals = onInsertEquals
            self.onInsertTab = onInsertTab
            self.onOutdent = onOutdent
            self.onInsertOrgHeading = onInsertOrgHeading
            self.onCycleOrgTodo = onCycleOrgTodo
            self.onInsertCheckbox = onInsertCheckbox
            self.onCycleFold = onCycleFold
            self.onUndo = onUndo
            self.onRedo = onRedo
            self.onDismissKeyboard = onDismissKeyboard
        }
    }

    private struct StyleInputs {
        let palette: ScratchbufPalette
        let markdownEnabled: Bool
        let orgModeEnabled: Bool
        let headingFoldingEnabled: Bool
        let ghostMathEnabled: Bool
        let canUndo: Bool
        let canRedo: Bool
    }

    private struct StyleCache: Equatable {
        let isMatte: Bool
        let isDark: Bool
        let isHighContrast: Bool
        let markdownEnabled: Bool
        let orgModeEnabled: Bool
        let headingFoldingEnabled: Bool
        let ghostMathEnabled: Bool
        let canUndo: Bool
        let canRedo: Bool
        let isWideLayout: Bool
        let contentSizeCategory: UIContentSizeCategory
        let bgCanvasRGBA: UInt32
        let bgElevatedRGBA: UInt32
        let borderSubtleRGBA: UInt32
        let fgPrimaryRGBA: UInt32
        let ghostFGRGBA: UInt32
        let pillBGRGBA: UInt32
    }

    private let callbacks: Callbacks
    private let scrollView = UIScrollView()
    private let leftStack = UIStackView()
    private let rightStack = UIStackView()
    private let glassView = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    private let topHairline = UIView()

    private var pasteControl: UIPasteControl
    private var pasteHeightConstraint: NSLayoutConstraint?
    private let equalsButton = UIButton(type: .system)
    private let tabButton = UIButton(type: .system)
    private let outdentButton = UIButton(type: .system)
    private let orgHeadingButton = UIButton(type: .system)
    private let orgTodoButton = UIButton(type: .system)
    private let checkboxButton = UIButton(type: .system)
    private let undoButton = UIButton(type: .system)
    private let redoButton = UIButton(type: .system)
    private let dismissButton = UIButton(type: .system)

    private var lastStyleCache: StyleCache?
    private var lastStyleInputs: StyleInputs?

    public weak var pasteTarget: (any UIPasteConfigurationSupporting)? {
        didSet {
            pasteControl.target = pasteTarget
        }
    }

    public init(callbacks: Callbacks, pasteTarget: (any UIPasteConfigurationSupporting)? = nil) {
        self.callbacks = callbacks
        self.pasteTarget = pasteTarget
        self.pasteControl = Self.makePasteControl(
            backgroundColor: .secondarySystemFill,
            foregroundColor: .label,
            target: pasteTarget
        )
        super.init(frame: CGRect(x: 0, y: 0, width: 390, height: 48), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        setupHierarchy()
        registerObservers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private var computedBarHeight: CGFloat {
        let scaledTitle = UIFontMetrics(forTextStyle: .subheadline).scaledValue(for: 14)
        let cappedTitle = min(scaledTitle, 24)
        let pillHeight = max(44, ceil(cappedTitle) + 28)
        return max(48, pillHeight + 4)
    }

    public override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: computedBarHeight)
    }

    private var isWideLayout: Bool {
        traitCollection.horizontalSizeClass == .regular || bounds.width >= 600
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let wide = isWideLayout
        if outdentButton.isHidden == wide {
            outdentButton.isHidden = !wide
        }
    }

    private func registerObservers() {
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: KeyboardAccessoryBar, _) in
            self.handleDynamicTypeChanged()
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleReduceTransparencyStatusDidChange),
            name: UIAccessibility.reduceTransparencyStatusDidChangeNotification,
            object: nil
        )
    }

    private func handleDynamicTypeChanged() {
        updateDynamicTypeFonts()
        pasteHeightConstraint?.constant = max(44, computedBarHeight - 4)
        invalidateIntrinsicContentSize()
        setNeedsLayout()
        reapplyLastStyleIfAvailable()
    }

    @objc private func handleReduceTransparencyStatusDidChange() {
        reapplyLastStyleIfAvailable()
    }

    private func reapplyLastStyleIfAvailable() {
        guard let inputs = lastStyleInputs else { return }
        applyStyle(
            palette: inputs.palette,
            markdownEnabled: inputs.markdownEnabled,
            orgModeEnabled: inputs.orgModeEnabled,
            headingFoldingEnabled: inputs.headingFoldingEnabled,
            ghostMathEnabled: inputs.ghostMathEnabled,
            canUndo: inputs.canUndo,
            canRedo: inputs.canRedo
        )
    }

    private static func makePasteControl(
        backgroundColor: UIColor,
        foregroundColor: UIColor,
        target: (any UIPasteConfigurationSupporting)?
    ) -> UIPasteControl {
        let pasteConfig = UIPasteControl.Configuration()
        pasteConfig.displayMode = .iconOnly
        pasteConfig.cornerStyle = .medium
        pasteConfig.baseBackgroundColor = backgroundColor
        pasteConfig.baseForegroundColor = foregroundColor
        let control = UIPasteControl(configuration: pasteConfig)
        control.translatesAutoresizingMaskIntoConstraints = false
        control.accessibilityLabel = "Paste text, photo, or file"
        control.target = target
        return control
    }

    private func rebuildPasteControl(backgroundColor: UIColor, foregroundColor: UIColor) {
        let replacement = Self.makePasteControl(
            backgroundColor: backgroundColor,
            foregroundColor: foregroundColor,
            target: pasteTarget
        )
        let old = pasteControl
        leftStack.removeArrangedSubview(old)
        old.removeFromSuperview()
        pasteControl = replacement
        leftStack.insertArrangedSubview(replacement, at: 0)
        let heightConstraint = replacement.heightAnchor.constraint(equalToConstant: max(44, computedBarHeight - 4))
        heightConstraint.isActive = true
        replacement.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        pasteHeightConstraint = heightConstraint
    }

    private func setupHierarchy() {
        glassView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glassView)

        topHairline.translatesAutoresizingMaskIntoConstraints = false
        addSubview(topHairline)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = true
        addSubview(scrollView)

        leftStack.axis = .horizontal
        leftStack.spacing = 4
        leftStack.alignment = .center
        leftStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(leftStack)

        rightStack.axis = .horizontal
        rightStack.spacing = 0
        rightStack.alignment = .center
        rightStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rightStack)

        let pasteHeight = pasteControl.heightAnchor.constraint(equalToConstant: max(44, computedBarHeight - 4))
        pasteHeight.isActive = true
        pasteHeightConstraint = pasteHeight
        pasteControl.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

        configurePill(equalsButton, title: "=", symbol: nil, accessibility: "Insert equals for inline math") { [weak self] in
            self?.callbacks.onInsertEquals()
        }
        configurePill(tabButton, title: nil, symbol: "arrow.right.to.line", accessibility: "Indent line") { [weak self] in
            self?.callbacks.onInsertTab()
        }
        tabButton.showsMenuAsPrimaryAction = false
        tabButton.accessibilityHint = "Long press for outdent"
        rebuildTabContextMenu(foldingEnabled: false)

        configurePill(outdentButton, title: nil, symbol: "arrow.left.to.line", accessibility: "Outdent line") { [weak self] in
            self?.callbacks.onOutdent()
        }
        outdentButton.isHidden = !isWideLayout

        configurePill(orgHeadingButton, title: "*", symbol: nil, accessibility: "Cycle Org heading level") { [weak self] in
            self?.callbacks.onInsertOrgHeading()
        }
        configurePill(
            orgTodoButton,
            title: "TO" + "DO",
            symbol: nil,
            fontSize: 12.5,
            horizontalInset: 8,
            accessibility: "Cycle Org task state"
        ) { [weak self] in
            self?.callbacks.onCycleOrgTodo()
        }
        configurePill(checkboxButton, title: nil, symbol: "checkmark.square", accessibility: "Insert or toggle checkbox") { [weak self] in
            self?.callbacks.onInsertCheckbox()
        }

        configureIconButton(undoButton, symbol: "arrow.uturn.backward", accessibility: "Undo") { [weak self] in
            self?.callbacks.onUndo()
        }
        configureIconButton(redoButton, symbol: "arrow.uturn.forward", accessibility: "Redo") { [weak self] in
            self?.callbacks.onRedo()
        }
        configureIconButton(dismissButton, symbol: "keyboard.chevron.compact.down", accessibility: "Hide keyboard") { [weak self] in
            self?.callbacks.onDismissKeyboard()
        }

        leftStack.addArrangedSubview(pasteControl)
        for btn in [equalsButton, tabButton, outdentButton, orgHeadingButton, orgTodoButton, checkboxButton] {
            leftStack.addArrangedSubview(btn)
        }
        for btn in [undoButton, redoButton, dismissButton] {
            rightStack.addArrangedSubview(btn)
        }

        NSLayoutConstraint.activate([
            glassView.topAnchor.constraint(equalTo: topAnchor),
            glassView.leadingAnchor.constraint(equalTo: leadingAnchor),
            glassView.trailingAnchor.constraint(equalTo: trailingAnchor),
            glassView.bottomAnchor.constraint(equalTo: bottomAnchor),

            topHairline.topAnchor.constraint(equalTo: topAnchor),
            topHairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            topHairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            topHairline.heightAnchor.constraint(equalToConstant: 0.5),

            rightStack.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -4),
            rightStack.centerYAnchor.constraint(equalTo: centerYAnchor),

            scrollView.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 8),
            scrollView.trailingAnchor.constraint(equalTo: rightStack.leadingAnchor, constant: -4),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            leftStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            leftStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            leftStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            leftStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            scrollView.contentLayoutGuide.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
        ])
    }

    private func updateDynamicTypeFonts() {
        applyScaledPillTitle(to: equalsButton, title: "=", baseSize: 14)
        applyScaledPillTitle(to: orgHeadingButton, title: "*", baseSize: 14)
        applyScaledPillTitle(to: orgTodoButton, title: "TO" + "DO", baseSize: 12.5)

        let symbolSize = min(20, UIFontMetrics(forTextStyle: .subheadline).scaledValue(for: 13.5))
        let pillSymbolCfg = UIImage.SymbolConfiguration(pointSize: symbolSize, weight: .semibold)
        for (btn, name) in [
            (tabButton, "arrow.right.to.line"),
            (outdentButton, "arrow.left.to.line"),
            (checkboxButton, "checkmark.square"),
        ] {
            if var cfg = btn.configuration {
                cfg.image = UIImage(systemName: name, withConfiguration: pillSymbolCfg)
                btn.configuration = cfg
            }
        }

        let iconSize = min(21, UIFontMetrics(forTextStyle: .subheadline).scaledValue(for: 15))
        let iconSymbolCfg = UIImage.SymbolConfiguration(pointSize: iconSize, weight: .medium)
        for (btn, name) in [
            (undoButton, "arrow.uturn.backward"),
            (redoButton, "arrow.uturn.forward"),
            (dismissButton, "keyboard.chevron.compact.down"),
        ] {
            if var cfg = btn.configuration {
                cfg.image = UIImage(systemName: name, withConfiguration: iconSymbolCfg)
                btn.configuration = cfg
            }
        }
    }

    private func applyScaledPillTitle(to button: UIButton, title: String, baseSize: CGFloat) {
        guard var cfg = button.configuration else { return }
        let scaledFont = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
            for: .monospacedSystemFont(ofSize: baseSize, weight: .semibold),
            maximumPointSize: baseSize + 8
        )
        var attr = AttributedString(title)
        attr.uiKit.font = scaledFont
        cfg.attributedTitle = attr
        button.configuration = cfg
    }

    private func rebuildTabContextMenu(foldingEnabled: Bool) {
        var actions: [UIAction] = [
            UIAction(
                title: "Indent Line",
                image: UIImage(systemName: "arrow.right.to.line")
            ) { [weak self] _ in
                self?.callbacks.onInsertTab()
            },
            UIAction(
                title: "Outdent Line",
                image: UIImage(systemName: "arrow.left.to.line")
            ) { [weak self] _ in
                self?.callbacks.onOutdent()
            },
        ]
        if foldingEnabled {
            actions.append(
                UIAction(
                    title: "Cycle Heading Fold",
                    image: UIImage(systemName: "chevron.right.2")
                ) { [weak self] _ in
                    self?.callbacks.onCycleFold()
                }
            )
        }
        tabButton.menu = UIMenu(children: actions)
        tabButton.accessibilityLabel = foldingEnabled ? "Indent line or fold heading" : "Indent line"
        tabButton.accessibilityHint = foldingEnabled ? "Long press for outdent or fold heading" : "Long press for outdent"
    }

    private func configurePill(
        _ button: UIButton,
        title: String?,
        symbol: String?,
        fontSize: CGFloat = 14,
        horizontalInset: CGFloat = 10,
        accessibility: String,
        action: @escaping @MainActor () -> Void
    ) {
        var config = UIButton.Configuration.plain()
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: horizontalInset, bottom: 6, trailing: horizontalInset)
        config.background.cornerRadius = 10
        config.background.backgroundInsets = NSDirectionalEdgeInsets(top: 5, leading: 1, bottom: 5, trailing: 1)
        config.imagePadding = 4
        if let title {
            let scaledFont = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
                for: .monospacedSystemFont(ofSize: fontSize, weight: .semibold),
                maximumPointSize: fontSize + 8
            )
            var attr = AttributedString(title)
            attr.uiKit.font = scaledFont
            config.attributedTitle = attr
        }
        if let symbol {
            let symbolSize = min(20, UIFontMetrics(forTextStyle: .subheadline).scaledValue(for: 13.5))
            config.image = UIImage(
                systemName: symbol,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: symbolSize, weight: .semibold)
            )
        }
        button.configuration = config
        button.accessibilityLabel = accessibility
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    }

    private func configureIconButton(
        _ button: UIButton,
        symbol: String,
        accessibility: String,
        action: @escaping @MainActor () -> Void
    ) {
        var config = UIButton.Configuration.plain()
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
        let iconSize = min(21, UIFontMetrics(forTextStyle: .subheadline).scaledValue(for: 15))
        config.image = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: iconSize, weight: .medium)
        )
        button.configuration = config
        button.accessibilityLabel = accessibility
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    }

    private static func packRGBA(r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) -> UInt32 {
        let ri = UInt32(max(0, min(255, Int(round(r * 255)))))
        let gi = UInt32(max(0, min(255, Int(round(g * 255)))))
        let bi = UInt32(max(0, min(255, Int(round(b * 255)))))
        let ai = UInt32(max(0, min(255, Int(round(a * 255)))))
        return (ri << 24) | (gi << 16) | (bi << 8) | ai
    }

    private func rgbaFingerprint(_ color: UIColor) -> UInt32 {
        let resolved = color.resolvedColor(with: traitCollection)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        if resolved.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return Self.packRGBA(r: r, g: g, b: b, a: a)
        }
        var white: CGFloat = 0
        if resolved.getWhite(&white, alpha: &a) {
            return Self.packRGBA(r: white, g: white, b: white, a: a)
        }
        if let srgb = CGColorSpace(name: CGColorSpace.sRGB),
           let converted = resolved.cgColor.converted(to: srgb, intent: .defaultIntent, options: nil),
           let comps = converted.components, comps.count >= 3 {
            let alpha = comps.count >= 4 ? comps[3] : converted.alpha
            return Self.packRGBA(r: comps[0], g: comps[1], b: comps[2], a: alpha)
        }
        return 0
    }

    public func applyStyle(
        palette: ScratchbufPalette,
        markdownEnabled: Bool,
        orgModeEnabled: Bool,
        headingFoldingEnabled: Bool = true,
        ghostMathEnabled: Bool,
        canUndo: Bool,
        canRedo: Bool
    ) {
        lastStyleInputs = StyleInputs(
            palette: palette,
            markdownEnabled: markdownEnabled,
            orgModeEnabled: orgModeEnabled,
            headingFoldingEnabled: headingFoldingEnabled,
            ghostMathEnabled: ghostMathEnabled,
            canUndo: canUndo,
            canRedo: canRedo
        )

        let isMatte = UIAccessibility.isReduceTransparencyEnabled || palette.isHighContrast
        let wide = isWideLayout
        let pillBG = palette.uiBgElevated.withAlphaComponent(isMatte ? 1.0 : 0.82)
        let pillBGRGBA = rgbaFingerprint(pillBG)
        let fgPrimaryRGBA = rgbaFingerprint(palette.uiFgPrimary)

        let nextCache = StyleCache(
            isMatte: isMatte,
            isDark: palette.isDark,
            isHighContrast: palette.isHighContrast,
            markdownEnabled: markdownEnabled,
            orgModeEnabled: orgModeEnabled,
            headingFoldingEnabled: headingFoldingEnabled,
            ghostMathEnabled: ghostMathEnabled,
            canUndo: canUndo,
            canRedo: canRedo,
            isWideLayout: wide,
            contentSizeCategory: traitCollection.preferredContentSizeCategory,
            bgCanvasRGBA: rgbaFingerprint(palette.uiBgCanvas),
            bgElevatedRGBA: rgbaFingerprint(palette.uiBgElevated),
            borderSubtleRGBA: rgbaFingerprint(palette.uiBorderSubtle),
            fgPrimaryRGBA: fgPrimaryRGBA,
            ghostFGRGBA: rgbaFingerprint(palette.uiGhostFG),
            pillBGRGBA: pillBGRGBA
        )
        guard nextCache != lastStyleCache else { return }
        let previousCache = lastStyleCache
        lastStyleCache = nextCache

        overrideUserInterfaceStyle = palette.isDark ? .dark : .light

        glassView.isHidden = isMatte
        if isMatte {
            glassView.effect = nil
        } else if !(glassView.effect is UIGlassEffect) {
            glassView.effect = UIGlassEffect(style: .regular)
        }
        backgroundColor = isMatte ? palette.uiBgCanvas : .clear
        topHairline.backgroundColor = palette.uiBorderSubtle

        equalsButton.isHidden = !ghostMathEnabled
        outdentButton.isHidden = !wide
        orgHeadingButton.isHidden = !orgModeEnabled
        orgTodoButton.isHidden = !orgModeEnabled
        checkboxButton.isHidden = !(markdownEnabled || orgModeEnabled)

        let prevFolding = ((previousCache?.orgModeEnabled ?? false) || (previousCache?.markdownEnabled ?? false))
            && (previousCache?.headingFoldingEnabled ?? false)
        let nextFolding = (orgModeEnabled || markdownEnabled) && headingFoldingEnabled
        if previousCache == nil || prevFolding != nextFolding {
            rebuildTabContextMenu(foldingEnabled: nextFolding)
        }

        if previousCache == nil
            || previousCache?.pillBGRGBA != pillBGRGBA
            || previousCache?.fgPrimaryRGBA != fgPrimaryRGBA
            || previousCache?.isDark != palette.isDark {
            rebuildPasteControl(backgroundColor: pillBG, foregroundColor: palette.uiFgPrimary)
        }

        let pillStrokeWidth: CGFloat = isMatte ? (palette.isHighContrast ? 1.0 : 0.75) : 0
        let pillStrokeColor: UIColor? = isMatte ? palette.uiBorderSubtle : nil

        pasteControl.layer.cornerCurve = .continuous
        pasteControl.layer.cornerRadius = 10
        pasteControl.layer.borderWidth = pillStrokeWidth
        pasteControl.layer.borderColor = pillStrokeColor?.cgColor

        for btn in [equalsButton, tabButton, outdentButton, orgHeadingButton, orgTodoButton, checkboxButton] {
            var cfg = btn.configuration ?? UIButton.Configuration.plain()
            cfg.background.backgroundColor = pillBG
            cfg.background.strokeColor = pillStrokeColor
            cfg.background.strokeWidth = pillStrokeWidth
            if btn === equalsButton {
                cfg.baseForegroundColor = palette.uiGhostFG
            } else if btn === orgTodoButton {
                cfg.baseForegroundColor = palette.uiOrgTodoFG
            } else {
                cfg.baseForegroundColor = palette.uiFgPrimary
            }
            btn.configuration = cfg
        }

        undoButton.tintColor = palette.uiFgPrimary
        redoButton.tintColor = palette.uiFgPrimary
        dismissButton.tintColor = palette.uiFgSecondary
        undoButton.isEnabled = canUndo
        redoButton.isEnabled = canRedo
        undoButton.alpha = canUndo ? 1.0 : 0.35
        redoButton.alpha = canRedo ? 1.0 : 0.35
    }
}
#endif
