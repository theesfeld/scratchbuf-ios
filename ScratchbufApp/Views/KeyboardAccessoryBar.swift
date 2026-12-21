// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

#if canImport(UIKit)
import UIKit

/// Slim 48pt adaptive keyboard accessory bar with 44pt+ HIG hit targets and compact `.iconOnly` `UIPasteControl`.
///
/// Single outer iOS 26 `.regular` glass / Reduce Transparency matte surface with plain translucent inner pills.
/// - `UIPasteControl` uses `.iconOnly` to reclaim ~45pt on 390pt iPhones while avoiding iOS "Allow Paste" prompts.
/// - `=` hides cleanly when `ghostMathEnabled == false`.
/// - Checkbox pill (`- [ ]`) appears whenever `markdownEnabled || orgModeEnabled`.
/// - Indent pill indents whole lines (or smart-folds Org headings) and exposes Outdent via long-press menu on iPhone
///   plus a dedicated Outdent pill on wide/iPad screens.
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

    private struct StyleCache: Equatable {
        let isMatte: Bool
        let isDark: Bool
        let isHighContrast: Bool
        let markdownEnabled: Bool
        let orgModeEnabled: Bool
        let ghostMathEnabled: Bool
        let canUndo: Bool
        let canRedo: Bool
        let isWideLayout: Bool
        let bgCanvasRGBA: UInt32
        let bgElevatedRGBA: UInt32
        let fgPrimaryRGBA: UInt32
        let ghostFGRGBA: UInt32
    }

    private let callbacks: Callbacks
    private let scrollView = UIScrollView()
    private let leftStack = UIStackView()
    private let rightStack = UIStackView()
    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let topHairline = UIView()

    private var pasteControl: UIPasteControl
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
    private var lastOrgModeEnabled: Bool = false

    public weak var pasteTarget: (any UIPasteConfigurationSupporting)? {
        didSet {
            pasteControl.target = pasteTarget
        }
    }

    public init(callbacks: Callbacks, pasteTarget: (any UIPasteConfigurationSupporting)? = nil) {
        self.callbacks = callbacks
        self.pasteTarget = pasteTarget
        let pasteConfig = UIPasteControl.Configuration()
        pasteConfig.displayMode = .iconOnly
        pasteConfig.cornerStyle = .medium
        pasteConfig.baseBackgroundColor = .secondarySystemFill
        pasteConfig.baseForegroundColor = .label
        self.pasteControl = UIPasteControl(configuration: pasteConfig)
        self.pasteControl.target = pasteTarget
        super.init(frame: CGRect(x: 0, y: 0, width: 390, height: 48), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        setupHierarchy()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 48)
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

    private func setupHierarchy() {
        blurView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(blurView)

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

        pasteControl.translatesAutoresizingMaskIntoConstraints = false
        pasteControl.accessibilityLabel = "Paste plain text"
        pasteControl.heightAnchor.constraint(equalToConstant: 40).isActive = true
        pasteControl.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

        configurePill(equalsButton, title: "=", symbol: nil, accessibility: "Insert equals for inline math") { [weak self] in
            self?.callbacks.onInsertEquals()
        }
        configurePill(tabButton, title: nil, symbol: "arrow.right.to.line", accessibility: "Indent line") { [weak self] in
            self?.callbacks.onInsertTab()
        }
        tabButton.showsMenuAsPrimaryAction = false
        tabButton.accessibilityHint = "Long press for outdent"
        rebuildTabContextMenu(orgModeEnabled: false)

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
            blurView.topAnchor.constraint(equalTo: topAnchor),
            blurView.leadingAnchor.constraint(equalTo: leadingAnchor),
            blurView.trailingAnchor.constraint(equalTo: trailingAnchor),
            blurView.bottomAnchor.constraint(equalTo: bottomAnchor),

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

    private func rebuildTabContextMenu(orgModeEnabled: Bool) {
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
        if orgModeEnabled {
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
        tabButton.accessibilityLabel = orgModeEnabled ? "Indent line or fold Org heading" : "Indent line"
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
                maximumPointSize: fontSize + 5
            )
            var attr = AttributedString(title)
            attr.uiKit.font = scaledFont
            config.attributedTitle = attr
        }
        if let symbol {
            config.image = UIImage(
                systemName: symbol,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)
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
        config.image = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        )
        button.configuration = config
        button.accessibilityLabel = accessibility
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    }

    private static func rgbaFingerprint(_ color: UIColor) -> UInt32 {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        let ri = UInt32(max(0, min(255, Int(round(r * 255)))))
        let gi = UInt32(max(0, min(255, Int(round(g * 255)))))
        let bi = UInt32(max(0, min(255, Int(round(b * 255)))))
        let ai = UInt32(max(0, min(255, Int(round(a * 255)))))
        return (ri << 24) | (gi << 16) | (bi << 8) | ai
    }

    public func applyStyle(
        palette: ScratchbufPalette,
        markdownEnabled: Bool,
        orgModeEnabled: Bool,
        ghostMathEnabled: Bool,
        canUndo: Bool,
        canRedo: Bool
    ) {
        let isMatte = UIAccessibility.isReduceTransparencyEnabled || palette.isHighContrast
        let wide = isWideLayout
        let nextCache = StyleCache(
            isMatte: isMatte,
            isDark: palette.isDark,
            isHighContrast: palette.isHighContrast,
            markdownEnabled: markdownEnabled,
            orgModeEnabled: orgModeEnabled,
            ghostMathEnabled: ghostMathEnabled,
            canUndo: canUndo,
            canRedo: canRedo,
            isWideLayout: wide,
            bgCanvasRGBA: Self.rgbaFingerprint(palette.uiBgCanvas),
            bgElevatedRGBA: Self.rgbaFingerprint(palette.uiBgElevated),
            fgPrimaryRGBA: Self.rgbaFingerprint(palette.uiFgPrimary),
            ghostFGRGBA: Self.rgbaFingerprint(palette.uiGhostFG)
        )
        guard nextCache != lastStyleCache else { return }
        lastStyleCache = nextCache

        blurView.isHidden = isMatte
        if !isMatte {
            let style: UIBlurEffect.Style = palette.isDark ? .systemChromeMaterialDark : .systemChromeMaterialLight
            blurView.effect = UIBlurEffect(style: style)
        }
        backgroundColor = isMatte ? palette.uiBgElevated : palette.uiBgCanvas.withAlphaComponent(0.35)
        topHairline.backgroundColor = UIColor(palette.borderSubtle)

        equalsButton.isHidden = !ghostMathEnabled
        outdentButton.isHidden = !wide
        orgHeadingButton.isHidden = !orgModeEnabled
        orgTodoButton.isHidden = !orgModeEnabled
        checkboxButton.isHidden = !(markdownEnabled || orgModeEnabled)

        if orgModeEnabled != lastOrgModeEnabled {
            lastOrgModeEnabled = orgModeEnabled
            rebuildTabContextMenu(orgModeEnabled: orgModeEnabled)
        }

        let pillBG = palette.uiBgElevated.withAlphaComponent(isMatte ? 1.0 : 0.82)
        for btn in [equalsButton, tabButton, outdentButton, orgHeadingButton, orgTodoButton, checkboxButton] {
            var cfg = btn.configuration ?? UIButton.Configuration.plain()
            cfg.background.backgroundColor = pillBG
            if btn === equalsButton {
                cfg.baseForegroundColor = palette.uiGhostFG
            } else if btn === orgTodoButton {
                cfg.baseForegroundColor = palette.uiOrgTodoFG
            } else {
                cfg.baseForegroundColor = palette.uiFgPrimary
            }
            btn.configuration = cfg
        }

        // Match UIPasteControl to light/dark palette via system semantic colors (zero white-on-white contrast loss)
        overrideUserInterfaceStyle = palette.isDark ? .dark : .light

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
