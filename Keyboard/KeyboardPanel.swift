import UIKit

final class KeyboardPanel: UIView {
    let headline = UILabel()
    let detail = UILabel()
    let microphone = UIButton(type: .system)
    let cancel = UIButton(type: .system)
    let disconnect = UIButton(type: .system)
    let globe = UIButton(type: .system)
    let backspace = UIButton(type: .system)
    private let mark = UIImageView(image: UIImage(systemName: "waveform"))
    private let brand = UILabel()
    private let modes = UISegmentedControl(items: [UIImage(systemName: "waveform")!, "123", "符"])
    private let comma = UIButton(type: .system)
    private let period = UIButton(type: .system)
    private let space = UIButton(type: .system)
    private let previewCard = UIView()
    private let previewWindow = UIView()
    private let preview = UILabel()
    private var palette: [UIButton] = []
    private let insert: (String) -> Void
    private var secondaryKey: UIColor { .label.withAlphaComponent(0.09) }

    init(insert: @escaping (String) -> Void) {
        self.insert = insert
        super.init(frame: .zero)
        for item in [mark, brand, modes, cancel, disconnect, headline, microphone, detail, globe, backspace, comma, space, period] {
            addSubview(item)
        }
        mark.tintColor = .label
        mark.preferredSymbolConfiguration = .init(pointSize: 20, weight: .bold)
        mark.contentMode = .center
        brand.text = "轻声"
        brand.font = .systemFont(ofSize: 18, weight: .semibold)
        brand.textColor = .label
        modes.selectedSegmentIndex = 0
        modes.setTitleTextAttributes([.font: UIFont.systemFont(ofSize: 14, weight: .medium)], for: .normal)
        modes.accessibilityLabel = "听写、数字或符号"
        modes.addTarget(self, action: #selector(modeChanged), for: .valueChanged)

        for label in [headline, detail] {
            label.textAlignment = .center
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.8
            label.textColor = .secondaryLabel
        }
        headline.font = .systemFont(ofSize: 15, weight: .medium)
        detail.font = .systemFont(ofSize: 13)
        detail.textColor = .label.withAlphaComponent(0.68)
        detail.numberOfLines = 2
        microphone.accessibilityIdentifier = "Hush.Microphone"
        microphone.layer.cornerCurve = .continuous
        configure(cancel, symbol: "xmark", label: "取消听写")
        configure(disconnect, symbol: "power", label: "关闭连续听写")
        disconnect.isHidden = true
        configure(globe, symbol: "globe", label: "切换键盘")
        configure(backspace, symbol: "delete.left", label: "删除")
        configure(comma, title: "，", label: "逗号", input: "，")
        configure(period, title: "。", label: "句号", input: "。")
        configure(space, title: "空格", label: "空格", input: " ")
        space.backgroundColor = .label.withAlphaComponent(0.16)
        cancel.isHidden = true
        globe.isHidden = true
        previewCard.isHidden = true
        previewCard.backgroundColor = .secondarySystemGroupedBackground
        previewCard.layer.cornerCurve = .continuous
        previewCard.layer.cornerRadius = 18
        previewWindow.clipsToBounds = true
        preview.accessibilityIdentifier = "Hush.Preview"
        preview.numberOfLines = 0
        preview.font = .systemFont(ofSize: 18)
        previewWindow.addSubview(preview)
        previewCard.addSubview(previewWindow)
        addSubview(previewCard)
        bringSubviewToFront(headline)
    }

    required init?(coder: NSCoder) { fatalError("Use init(insert:)") }

    private func configure(
        _ button: UIButton, title: String? = nil, symbol: String? = nil, label: String, input: String? = nil
    ) {
        button.backgroundColor = secondaryKey
        button.tintColor = .label.withAlphaComponent(0.85)
        button.accessibilityLabel = label
        if let symbol {
            button.setImage(UIImage(systemName: symbol, withConfiguration:
                UIImage.SymbolConfiguration(pointSize: 19, weight: .medium)), for: .normal)
        }
        if let title {
            button.setTitle(title, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: title == "空格" ? 16 : 20, weight: .medium)
        }
        if let input {
            button.addAction(UIAction { [weak self] _ in self?.insert(input) }, for: .touchUpInside)
        }
    }

    @objc private func modeChanged() {
        palette.forEach { $0.removeFromSuperview() }
        palette.removeAll()
        let mode = modes.selectedSegmentIndex
        for item in [headline, microphone, detail] { item.isHidden = mode != 0 }
        if mode != 0 {
            for symbol in mode == 1 ? "1234567890" : "？！、：；@#（）…" {
                let button = UIButton(type: .system)
                configure(button, title: String(symbol), label: String(symbol), input: String(symbol))
                addSubview(button)
                palette.append(button)
            }
        }
        setNeedsLayout()
    }

    func showVoice() {
        if modes.selectedSegmentIndex != 0 {
            modes.selectedSegmentIndex = 0
            modeChanged()
        }
    }

    func setCancellable(_ enabled: Bool) {
        cancel.isHidden = !enabled
        modes.isHidden = enabled || !previewCard.isHidden
        if enabled { showVoice() }
    }

    func setListening(_ listening: Bool, showCaption: Bool) {
        previewCard.isHidden = !showCaption
        for key in [comma, period, space, backspace] { key.isHidden = showCaption }
        mark.tintColor = listening ? .systemGreen : .label
        headline.textColor = showCaption ? .label : .secondaryLabel
        if !showCaption { setPreview(nil) }
        setNeedsLayout()
    }

    func setPreview(_ text: String?, final: Bool = false) {
        preview.accessibilityIdentifier = final ? "Hush.FinalCaption" : "Hush.Preview"
        preview.text = text
        preview.isHidden = text == nil
        preview.textColor = final ? UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(red: 0.67, green: 0.87, blue: 0.78, alpha: 1)
                : UIColor(red: 0.12, green: 0.34, blue: 0.28, alpha: 1)
        } : .label
        if final && !UIAccessibility.isReduceMotionEnabled {
            preview.alpha = 0.65
            UIView.animate(withDuration: 0.16) { self.preview.alpha = 1 }
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let safe = bounds.inset(by: safeAreaInsets)
        let mid = safe.midX
        let compact = safe.height < 220
        let side: CGFloat = compact ? 44 : 48
        let inset: CGFloat = safe.width < 360 ? 12 : 18
        let left = safe.minX + inset
        let right = safe.maxX - inset
        let top = safe.minY + (compact ? 1 : 12)
        let bottom = safe.maxY - (compact ? 0 : 3)
        let base = bottom - side
        let row = base - side - (compact ? 3 : 12)
        let micHeight: CGFloat = compact ? 48 : 60
        let micY = safe.minY + safe.height * (compact ? 0.45 : 0.515)
        let width = min(148, safe.width * 0.44)
        func place(_ button: UIButton, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
            button.frame = CGRect(x: x, y: y, width: w, height: h).integral
            button.layer.cornerRadius = h / 2
        }
        mark.frame = CGRect(x: left, y: top, width: 22, height: 36)
        brand.frame = CGRect(x: left + 28, y: top, width: 60, height: 36)
        modes.frame = CGRect(x: right - 144, y: top, width: 144, height: 36)
        place(cancel, right - 44, top, 44, 44)
        place(disconnect, previewCard.isHidden ? left + 72 : right - 44, top - 3, 44, 44)
        place(microphone, mid - width / 2, micY - micHeight / 2, width, micHeight)
        let maxLabelWidth = compact ? right - left - 290 : right - left
        headline.frame = CGRect(x: mid - maxLabelWidth / 2, y: microphone.frame.minY - (compact ? 25 : 36),
                                width: maxLabelWidth, height: 23)
        let hintWidth = right - left - 2 * (side + 6)
        detail.frame = CGRect(x: mid - hintWidth / 2, y: microphone.frame.maxY + 2,
                              width: hintWidth, height: max(0, base - microphone.frame.maxY - 4))
        place(globe, left, row, side, side)
        place(backspace, right - side, row, side, side)
        place(comma, left, base, side, side)
        place(space, mid - 59, base, 118, side)
        place(period, right - side, base, side, side)
        if !previewCard.isHidden {
            let gap: CGFloat = compact ? 6 : 12
            let y = top + 44 + gap
            let checkY = bottom - micHeight - (compact ? 21 : 30)
            place(microphone, mid - width / 2, checkY, width, micHeight)
            place(globe, left, microphone.frame.midY - side / 2, side, side)
            detail.frame = CGRect(x: left, y: microphone.frame.maxY, width: right - left,
                                  height: bottom - microphone.frame.maxY)
            previewCard.frame = CGRect(x: left, y: y, width: right - left, height: max(0, checkY - gap - y))
            // Keep the last lines together. Multiline head truncation would
            // keep the first lines and elide the middle of a correction.
            let line = preview.font.lineHeight
            let maxHeight = max(1, floor((previewCard.bounds.height - 12) / line)) * line
            let textWidth = max(1, previewCard.bounds.width - 28)
            let height = preview.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height
            let shown = min(height, ceil(maxHeight))
            previewWindow.frame = CGRect(x: 14, y: (previewCard.bounds.height - shown) / 2,
                                         width: textWidth, height: shown)
            preview.frame = CGRect(x: 0, y: shown - height, width: textWidth, height: height)
            headline.frame = preview.isHidden ? previewCard.frame :
                CGRect(x: left + 72, y: top, width: right - left - 144, height: 36)
        }
        if !palette.isEmpty {
            let gap: CGFloat = 5
            let keyWidth = min(80, (hintWidth - 4 * gap) / 5)
            let keyHeight = min(54, (base - top - 44 - 2 * gap) / 2)
            for (i, button) in palette.enumerated() {
                let x = mid + CGFloat(i % 5 - 2) * (keyWidth + gap) - keyWidth / 2
                let y = (top + 38 + base) / 2 + (i < 5 ? -keyHeight - gap / 2 : gap / 2)
                place(button, x, y, keyWidth, keyHeight)
                button.layer.cornerRadius = min(12, keyHeight / 2)
            }
        }
    }
}
