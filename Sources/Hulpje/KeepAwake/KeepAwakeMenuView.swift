import AppKit

/// Keep Awake's block at the top of Hulpje's menu, in the style of Control Center: a
/// round badge that is coloured while it works, a switch, and under the title what the
/// Mac is doing right now. A checkmark only said whether the setting was ticked; this
/// says whether the Mac is actually held awake.
///
/// Flipping the switch, or clicking anywhere on the block, toggles Keep Awake and closes
/// the menu, so the icon in the menu bar shows the result straight away.
final class KeepAwakeMenuView: NSView {
    struct Line {
        let text: String
        var isWarning = false
    }

    private let onToggle: () -> Void
    private let toggle = NSSwitch()

    init(isOn: Bool, symbol: String, badge: NSColor, glyph: NSColor, lines: [Line], onToggle: @escaping () -> Void) {
        self.onToggle = onToggle
        super.init(frame: .zero)

        let title = NSTextField(labelWithString: "Keep Awake")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = .labelColor

        let text = NSStackView(views: [title] + lines.map(Self.label))
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        text.setContentHuggingPriority(.defaultLow, for: .horizontal)

        toggle.state = isOn ? .on : .off
        toggle.controlSize = .small
        toggle.target = self
        toggle.action = #selector(switched)

        let row = NSStackView(views: [Badge(symbol: symbol, fill: badge, glyph: glyph), text, toggle])
        row.orientation = .horizontal
        // The text takes the slack, so the switch sits against the right edge.
        row.distribution = .fill
        row.alignment = .centerY
        row.spacing = 10
        row.edgeInsets = NSEdgeInsets(top: 6, left: 14, bottom: 6, right: 14)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        let size = row.fittingSize
        frame = NSRect(x: 0, y: 0, width: max(size.width, 300), height: size.height)
        autoresizingMask = [.width]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private static func label(_ line: Line) -> NSTextField {
        let label = NSTextField(labelWithString: line.text)
        label.font = .systemFont(ofSize: 11)
        label.textColor = line.isWarning ? .systemOrange : .secondaryLabelColor
        return label
    }

    override func mouseUp(with event: NSEvent) {
        // The switch handles its own clicks; this is the rest of the block.
        toggle.state = toggle.state == .on ? .off : .on
        switched()
    }

    @objc private func switched() {
        onToggle()
        // Long enough to see the switch move.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.enclosingMenuItem?.menu?.cancelTracking()
        }
    }
}

/// The round icon on the left. Its colour resolves at draw time, so it follows the
/// menu's light or dark appearance.
private final class Badge: NSView {
    private static let diameter: CGFloat = 26
    private let fill: NSColor

    init(symbol: String, fill: NSColor, glyph: NSColor) {
        self.fill = fill
        super.init(frame: .zero)
        wantsLayer = true

        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        let image = NSImageView()
        image.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        image.contentTintColor = glyph
        image.translatesAutoresizingMaskIntoConstraints = false
        addSubview(image)

        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.diameter),
            heightAnchor.constraint(equalToConstant: Self.diameter),
            image.centerXAnchor.constraint(equalTo: centerXAnchor),
            image.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = Self.diameter / 2
        layer?.backgroundColor = fill.cgColor
    }
}
