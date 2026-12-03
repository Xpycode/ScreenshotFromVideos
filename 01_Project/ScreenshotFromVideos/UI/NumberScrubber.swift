import AppKit
import SwiftUI

/// A native numeric editor with one hit area for the drag cue and the value.
struct NumberScrubber<Value: Equatable>: NSViewRepresentable {
    private let title: String
    @Binding private var value: Value
    private let format: (Value) -> String
    private let parse: (String) -> Value?
    private let adjust: (Value, Int) -> Value
    private let updatesWhileTyping: Bool

    init(_ title: String, value: Binding<Int>, isBoundary: Bool = false) where Value == Int {
        self.title = title
        _value = value
        format = { isBoundary ? String($0) : $0.formatted() }
        parse = { text in
            if isBoundary { return Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return try? IntegerFormatStyle<Int>.number.parseStrategy.parse(text)
        }
        adjust = { scrubbedFrameNumber($0, by: $1, minimum: isBoundary ? 0 : 1) }
        updatesWhileTyping = !isBoundary
    }

    init(_ title: String, seconds: Binding<Double>) where Value == Double {
        self.title = title
        _value = seconds
        format = { $0.formatted(.number) }
        parse = { try? FloatingPointFormatStyle<Double>.number.parseStrategy.parse($0) }
        adjust = { max(0.1, $0 + Double($1) / 10) }
        updatesWhileTyping = true
    }

    /// The range interval publishes raw edits so an empty or invalid value disables export.
    init(_ title: String, intervalText: Binding<String>) where Value == String {
        self.title = title
        _value = intervalText
        format = { $0 }
        parse = { $0 }
        adjust = { text, steps in
            let start = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1
            return String(scrubbedFrameNumber(max(1, start), by: steps, minimum: 1))
        }
        updatesWhileTyping = true
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = ScrubberTextField(frame: .zero)
        field.bezelStyle = .roundedBezel
        field.alignment = .right
        field.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        field.lineBreakMode = .byClipping
        field.setAccessibilityLabel(title)
        field.toolTip = "Drag left or right to adjust, or click the number to type"
        field.delegate = context.coordinator
        let pan = NSPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.drag(_:)))
        pan.delaysPrimaryMouseButtonEvents = true
        field.addGestureRecognizer(pan)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if field.currentEditor() == nil || coordinator.lastValue != value {
            field.stringValue = format(value)
            coordinator.lastValue = value
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        CGSize(width: 84, height: 22)
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: NumberScrubber
        var lastValue: Value
        private var dragStart: Value?

        init(_ parent: NumberScrubber) {
            self.parent = parent
            lastValue = parent.value
        }

        func controlTextDidChange(_ notification: Notification) {
            guard parent.updatesWhileTyping, let field = notification.object as? NSTextField,
                  let parsed = parent.parse(field.stringValue) else { return }
            parent.value = parsed
            lastValue = parent.value
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            if let parsed = parent.parse(field.stringValue) { parent.value = parsed }
            field.stringValue = parent.format(parent.value)
        }

        @objc func drag(_ pan: NSPanGestureRecognizer) {
            switch pan.state {
            case .began:
                pan.view?.window?.makeFirstResponder(nil)
                dragStart = parent.value
                fallthrough
            case .changed, .ended:
                if let dragStart {
                    let steps = Int(pan.translation(in: pan.view).x / 2)
                    parent.value = parent.adjust(dragStart, steps)
                }
                if pan.state == .ended { dragStart = nil }
            default:
                dragStart = nil
            }
        }
    }
}

private final class ScrubberTextField: NSTextField {
    override class var cellClass: AnyClass? {
        get { ScrubberCell.self }
        set { }
    }

    private let cue = NSImage(systemSymbolName: "arrow.left.and.right", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
        .flatMap { $0.withSymbolConfiguration(.init(hierarchicalColor: .secondaryLabelColor)) }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if let cue {
            let rect = NSRect(x: 6, y: (bounds.height - cue.size.height) / 2,
                              width: cue.size.width, height: cue.size.height)
            cue.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1,
                     respectFlipped: true, hints: nil)
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }
}

private final class ScrubberCell: NSTextFieldCell {
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        let interior = super.drawingRect(forBounds: rect)
        return interior.divided(atDistance: 19, from: .minXEdge).remainder
    }
}

private func scrubbedFrameNumber(_ start: Int, by steps: Int, minimum: Int) -> Int {
    let (next, overflow) = start.addingReportingOverflow(steps)
    return overflow ? (steps > 0 ? .max : minimum) : max(minimum, next)
}
