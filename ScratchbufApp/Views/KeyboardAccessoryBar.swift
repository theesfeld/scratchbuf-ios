// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 TJ Theesfeld <william@theesfeld.net> — scratchbuf for iOS & iPadOS

#if canImport(UIKit)
import UIKit

/// Slim 48pt adaptive keyboard accessory bar with 44pt+ HIG hit targets and native `UIPasteControl`.
///
/// Single outer glass/matte surface with plain translucent inner pills (zero nested `.glassEffect`).
/// Uses `UIPasteControl` so 1-tap plain-text pasting never triggers repeated iOS "Allow Paste" prompts.
/// Org-Mode pills (`*`, checkbox, fold) appear strictly when `orgModeEnabled == true`.
@MainActor
public final class KeyboardAccessoryBar: UIInputView {
    public struct Callbacks {
        public var onInsertEquals: @MainActor () -> Void
        public var onInsertTab: @MainActor () -> Void
        public var onInsertOrgHeading: @MainActor () -> Void
        public var onInsertCheckbox: @MainActor () -> Void
        public var onCycleFold: @MainActor () -> Void
        public var onUndo: @MainActor () -> Void
        public var onRedo: @MainActor () -> Void
        public var onDismissKeyboard: @MainActor () -> Void

        public init(
            onInsertEquals: @escaping @MainActor () -> Void,
            onInsertTab: @escaping @MainActor () -> Void,
            onInsertOrgHeading: @escaping @MainActor () -> Void,
            onInsertCheckbox: @escaping @MainActor () -> Void,
            onCycleFold: @escaping @MainActor () -> Void,
            onUndo: @escaping @MainActor () -> Void,
            onRedo: @escaping @MainActor () -> Void,
            onDismissKeyboard: @escaping @MainActor () -> Void
        ) {
            self.onInsertEquals = onInsertEquals
            self.onInsertTab = onInsertTab
            self.onInsertOrgHeading = onInsertOrgHeading
            self.onInsertCheckbox = onInsertCheckbox
            self.onCycleFold = onCycleFold
            self.onUndo = onUndo
            self.onRedo = onRedo
            self.onDismissKeyboard = onDismissKeyboard
        }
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
    private let orgHeadingButton = UIButton(type: .system)
    private let checkboxButton = UIButton(type: .system)
    private let foldButton = UIButton(type: .system)
    private let undoButton = UIButton(type: .system)
    private let redoButton = UIButton(type: .system)
    private let dismissButton = UIButton(type: .system)

    public weak var pasteTarget: (any UIPasteConfigurationSupporting)? {
        didSet {
            pasteControl.target = pasteTarget
        }
    }

    public init(callbacks: Callbacks, pasteTarget: (any UIPasteConfigurationSupporting)? = nil) {
        self.callbacks = callbacks
        self.pasteTarget = pasteTarget
        let pasteConfig = UIPasteControl.Configuration()
        pasteConfig.displayMode = .iconAndLabel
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

        configurePill(equalsButton, title: "=", symbol: nil, accessibility: "Insert equals for inline math") { [weak self] in
            self?.callbacks.onInsertEquals()
        }
        configurePill(tabButton, title: nil, symbol: "arrow.right.to.line", accessibility: "Indent") { [weak self] in
            self?.callbacks.onInsertTab()
        }
        configurePill(orgHeadingButton, title: "*", symbol: nil, accessibility: "Insert or promote Org heading") { [weak self] in
            self?.callbacks.onInsertOrgHeading()
        }
        configurePill(checkboxButton, title: nil, symbol: "checkmark.square", accessibility: "Insert or toggle checkbox") { [weak self] in
            self?.callbacks.onInsertCheckbox()
        }
        configurePill(foldButton, title: nil, symbol: "chevron.right.2", accessibility: "Cycle Org heading fold") { [weak self] in
            self?.callbacks.onCycleFold()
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
        for btn in [equalsButton, tabButton, orgHeadingButton, checkboxButton, foldButton] {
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

    private func configurePill(
        _ button: UIButton,
        title: String?,
        symbol: String?,
        accessibility: String,
        action: @escaping @MainActor () -> Void
    ) {
        var config = UIButton.Configuration.plain()
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        config.background.cornerRadius = 10
        config.background.backgroundInsets = NSDirectionalEdgeInsets(top: 5, leading: 1, bottom: 5, trailing: 1)
        config.imagePadding = 4
        if let title {
            let scaledFont = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
                for: .monospacedSystemFont(ofSize: 14, weight: .semibold),
                maximumPointSize: 19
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

    public func applyStyle(
        palette: ScratchbufPalette,
        finish: ScratchbufGlassFinish,
        orgModeEnabled: Bool,
        ghostMathEnabled: Bool,
        canUndo: Bool,
        canRedo: Bool
    ) {
        let isMatte = finish == .matte || UIAccessibility.isReduceTransparencyEnabled || palette.isHighContrast
        blurView.isHidden = isMatte
        if !isMatte {
            let style: UIBlurEffect.Style
            if finish == .clear {
                style = palette.isDark ? .systemUltraThinMaterialDark : .systemUltraThinMaterialLight
            } else {
                style = palette.isDark ? .systemChromeMaterialDark : .systemChromeMaterialLight
            }
            blurView.effect = UIBlurEffect(style: style)
        }
        backgroundColor = isMatte ? palette.uiBgElevated : palette.uiBgCanvas.withAlphaComponent(finish == .clear ? 0.16 : 0.35)
        topHairline.backgroundColor = UIColor(palette.borderSubtle)

        orgHeadingButton.isHidden = !orgModeEnabled
        checkboxButton.isHidden = !orgModeEnabled
        foldButton.isHidden = !orgModeEnabled

        let pillBG = palette.uiBgElevated.withAlphaComponent(isMatte ? 1.0 : 0.80)
        for btn in [equalsButton, tabButton, orgHeadingButton, checkboxButton, foldButton] {
            var cfg = btn.configuration ?? UIButton.Configuration.plain()
            cfg.background.backgroundColor = pillBG
            cfg.baseForegroundColor = (btn === equalsButton && ghostMathEnabled)
                ? palette.uiGhostFG
                : palette.uiFgPrimary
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
