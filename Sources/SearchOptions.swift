import AppKit

/// Segment order is shared by Find, Find in Files and the keyboard commands.
@MainActor enum SearchOption: Int, CaseIterable {
    case matchCase, words, regex, selection

    private var label: String {
        switch self {
        case .matchCase: return String(localized: .searchCaseAbbreviation)
        case .words: return String(localized: .searchWordAbbreviation)
        case .regex: return String(localized: .searchRegexAbbreviation)
        case .selection: return String(localized: .searchSelectionAbbreviation)
        }
    }

    static func control(includesSelection: Bool) -> OptionToggles {
        OptionToggles(labels: allCases.filter { includesSelection || $0 != .selection }.map(\.label))
    }

    func toggle(in control: OptionToggles) {
        guard rawValue < control.segmentCount else { return }
        control.setSelected(!control.isSelected(forSegment: rawValue), forSegment: rawValue)
    }

    static func query(_ text: String, from control: OptionToggles) -> SearchQuery {
        SearchQuery(text: text, matchCase: control.isSelected(forSegment: matchCase.rawValue),
                    words: control.isSelected(forSegment: words.rawValue), regex: control.isSelected(forSegment: regex.rawValue))
    }
}

/// The options of a search — Cc, W, .* — each a small plate of its own, any of them on at once. Not the system's
/// segmented control: that one fills every chosen segment with the accent colour, and three of them on make one
/// heavy blue bar. Here an option that is on is a pale tint of the accent with its letters in it, as IDEA marks them.
/// It answers the segmented control's questions (`isSelected(forSegment:)`), so the code that asks them reads the same.
@MainActor final class OptionToggles: NSControl {
    private var buttons = [NSButton]()
    private var on = [Bool]()
    private static let plate = NSSize(width: 28, height: 22), gap: CGFloat = 4

    init(labels: [String]) {
        super.init(frame: .zero)
        on = [Bool](repeating: false, count: labels.count)
        for (i, label) in labels.enumerated() {
            let button = NSButton(title: label, target: self, action: #selector(pressed(_:)))
            button.tag = i
            button.isBordered = false
            button.wantsLayer = true
            button.layer?.cornerRadius = 5
            button.frame = NSRect(x: CGFloat(i) * (OptionToggles.plate.width + OptionToggles.gap), y: 0, width: OptionToggles.plate.width, height: OptionToggles.plate.height)
            button.setAccessibilityRole(.checkBox)
            addSubview(button)
            buttons.append(button)
        }
        frame.size = intrinsicContentSize
        restyle()
    }
    required init?(coder: NSCoder) { fatalError() }

    var caseOnly = false {
        didSet {
            guard caseOnly != oldValue else { return }
            for button in buttons.dropFirst() { button.isHidden = caseOnly }
            invalidateIntrinsicContentSize()
        }
    }
    var segmentCount: Int { caseOnly ? 1 : buttons.count }
    func isSelected(forSegment i: Int) -> Bool { i < segmentCount && on.indices.contains(i) && on[i] }
    func setSelected(_ selected: Bool, forSegment i: Int) {
        guard on.indices.contains(i), on[i] != selected else { return }
        on[i] = selected
        restyle()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: CGFloat(segmentCount) * OptionToggles.plate.width + CGFloat(max(0, segmentCount - 1)) * OptionToggles.gap, height: OptionToggles.plate.height)
    }
    override func sizeToFit() { setFrameSize(intrinsicContentSize) }
    override var toolTip: String? { didSet { for button in buttons { button.toolTip = toolTip } } }
    override var isEnabled: Bool { didSet { for button in buttons { button.isEnabled = isEnabled } } }

    @objc private func pressed(_ sender: NSButton) {
        on[sender.tag].toggle()
        restyle()
        sendAction(action, to: target)
    }

    /// Layers keep the colour they were given: set again when the window goes light or dark.
    override func viewDidChangeEffectiveAppearance() { restyle() }

    private func restyle() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for (i, button) in buttons.enumerated() {
                button.layer?.backgroundColor = (on[i] ? NSColor.controlAccentColor.withAlphaComponent(0.18) : NSColor.labelColor.withAlphaComponent(0.06)).cgColor
                button.attributedTitle = NSAttributedString(string: button.title, attributes: [
                    .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: on[i] ? .semibold : .regular),
                    .foregroundColor: on[i] ? NSColor.controlAccentColor : NSColor.secondaryLabelColor])
                button.setAccessibilityValue(on[i])
            }
        }
    }
}
