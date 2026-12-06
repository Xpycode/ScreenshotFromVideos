import SwiftUI

struct RangeCellHighlight: View {
    var body: some View {
        Theme.accent.opacity(0.16)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Theme.accent).frame(height: 3)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension View {
    func rangeMarkKeys(_ vm: ExtractionViewModel) -> some View {
        onKeyPress(keys: ["i", "I", "o", "O"]) { press in
            guard vm.tab == .ranges,
                  press.modifiers.intersection([.command, .option, .control]).isEmpty else {
                return .ignored
            }
            vm.markEndpoint(press.characters.lowercased() == "i" ? .first : .last)
            return .handled
        }
    }
}
