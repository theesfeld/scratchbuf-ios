// SPDX-License-Identifier: GPL-3.0-or-later
// COPYLEFT 2027 william@theesfeld.net — scratchbuf for iOS & iPadOS

#if canImport(UIKit)
import UIKit

/// Slim 44pt adaptive keyboard accessory bar.
///
/// Single outer glass/matte surface with plain translucent inner pills (zero nested `.glassEffect`).
/// Org-Mode pills (`*`, checkbox, fold) appear strictly when `orgModeEnabled == true`.
@MainActor
public final class KeyboardAccessoryBar: UIInputView {
    public struct Callbacks {
        public var onPaste: () -> Void
        public var onInsertEquals: () -> Void
        public var onInsertTab: () -> Void
        public var onInsertOrgHeading: () -> Void
        public var onInsertCheckbox: () -> Void
        public var onCycleFold: () -> Void
        public var onUndo: () -> Void
        public var onRedo: () -> Void
        public var onDismissKeyboard: () -> Void
    }

    private let callbacks: Callbacks
    private let scrollView = UIScrollView()
    private let leftStack = UIStackView()
    private let rightStack = UIStackView()
    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let topHairline = UIView()

    private let pasteButton = UIButton(type: .system)
    private let equalsButton = UIButton(type: .system)
    private let tabButton = UIButton(type: .system)
    private let orgHeadingButton = UIButton(type: .system)
    private let checkboxButton = UIButton(type: .system)
    private let foldButton = UIButton(type: .system)
    private let undoButton = UIButton(type: .system)
    private let redoButton = UIButton(type: .system)
    private let dismissButton = UIButton(type: .system)

    public init(callbacks: Callbacks) {
        self.callbacks = callbacks
        super.init(frame: CGRect(x: 0, y: 0, width: 390, height: 46), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        setupHierarchy()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 46)
    }

    private func setupHierarchy() {
        blurView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(blurView)

        topHairline.translatesAutoresizingMaskIntoConstraints = false
        addSubview(topHairline)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = false
        addSubview(scrollView)

        leftStack.axis = .horizontal
        leftStack.spacing = 6
        leftStack.alignment = .center
        leftStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(leftStack)

        rightStack.axis = .horizontal
        rightStack.spacing = 4
        rightStack.alignment = .center
        rightStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rightStack)

        configurePill(pasteButton, title: "Paste", symbol: "doc.on.clipboard", accessibility: "Paste plain text") { [weak self] in
            self?.callbacks.onPaste()
        }
        configurePill(equalsButton, title: "=", symbol: nil, accessibility: "Insert equals for inline math") { [weak self] in
            self?.callbacks.onInsertEquals()
        }
        configurePill(tabButton, title: nil, symbol: "arrow.right.to.line", accessibility: "Indent") { [weak self] in
            self?.callbacks.onInsertTab()
        }
        configurePill(orgHeadingButton, title: "*", symbol: nil, accessibility: "Insert Org heading") { [weak self] in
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

        for btn in [pasteButton, equalsButton, tabButton, orgHeadingButton, checkboxButton, foldButton] {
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

            rightStack.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -8),
            rightStack.centerYAnchor.constraint(equalTo: centerYAnchor),

            scrollView.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 8),
            scrollView.trailingAnchor.constraint(equalTo: rightStack.leadingAnchor, constant: -8),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            leftStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            leftStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            leftStack.centerYAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerYAnchor),
        ])
    }

    private func configurePill(
        _ button: UIButton,
        title: String?,
        symbol: String?,
        accessibility: String,
        action: @escaping () -> Void
    ) {
        var config = UIButton.Configuration.plain()
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        config.imagePadding = 4
        if let title {
            config.title = title
        }
        if let symbol {
            config.image = UIImage(
                systemName: symbol,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
            )
        }
        button.configuration = config
        button.layer.cornerRadius = 10
        button.layer.cornerCurve = .continuous
        button.clipsToBounds = true
        button.accessibilityLabel = accessibility
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
    }

    private func configureIconButton(
        _ button: UIButton,
        symbol: String,
        accessibility: String,
        action: @escaping () -> Void
    ) {
        var config = UIButton.Configuration.plain()
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
        config.image = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        )
        button.configuration = config
        button.accessibilityLabel = accessibility
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 38).isActive = true
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
    }

    public func applyStyle(
        palette: ScratchbufPalette,
        finish: ScratchbufGlassFinish,
        orgModeEnabled: Bool,
        canUndo: Bool,
        canRedo: Bool
    ) {
        let isMatte = finish == .matte || UIAccessibility.isReduceTransparencyEnabled || palette.isHighContrast
        blurView.isHidden = isMatte
        if !isMatte {
            blurView.effect = UIBlurEffect(style: palette.isDark ? .systemChromeMaterialDark : .systemChromeMaterialLight)
        }
        backgroundColor = isMatte ? palette.uiBgElevated : palette.uiBgCanvas.withAlphaComponent(0.35)
        topHairline.backgroundColor = UIColor(palette.borderSubtle)

        orgHeadingButton.isHidden = !orgModeEnabled
        checkboxButton.isHidden = !orgModeEnabled
        foldButton.isHidden = !orgModeEnabled

        let pillBG = palette.uiBgElevated.withAlphaComponent(isMatte ? 1.0 : 0.78)
        for btn in [pasteButton, equalsButton, tabButton, orgHeadingButton, checkboxButton, foldButton] {
            btn.backgroundColor = pillBG
            btn.tintColor = (btn === equalsButton) ? palette.uiGhostFG : palette.uiFgPrimary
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
