import AppKit
import SwiftUI

// The look of the remote (layout, colours and app tiles) is adapted from Itsytv, © 2026 Nick Ustinov, MIT licence.
// See THIRD-PARTY-NOTICES.md.

enum Style {
    static let panel = NSSize(width: 200, height: 560)
    static let pad: CGFloat = 164
    static let key: CGFloat = 62
    static let gap: CGFloat = 12

    static let background = dynamic(light: 1, dark: 0.145)
    static let keyFill = dynamic(light: 0.205, dark: 0.27)
    static let keySymbol = Color(white: 0.985)
    static let track = dynamic(light: 0.85, dark: 0.269)
    static let selection = dynamic(light: 0.205, dark: 0.985)
    static let selectedText = dynamic(light: 0.985, dark: 0.205)

    private static func dynamic(light: CGFloat, dark: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { NSColor(white: $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light, alpha: 1) })
    }
}

/// Two or more choices in a capsule.
struct CapsulePicker<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(Value, String)]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, label in
                let isSelected = selection == value
                Button { withAnimation(.easeInOut(duration: 0.2)) { selection = value } } label: {
                    Text(label)
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .foregroundStyle(isSelected ? AnyShapeStyle(Style.selectedText) : AnyShapeStyle(.secondary))
                        .background(isSelected ? Style.selection : .clear, in: .capsule)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Style.track, in: .capsule)
    }
}

/// A small round button in the panel's own controls.
struct SmallButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 24, height: 24)
            .background(.quaternary.opacity(configuration.isPressed ? 1 : 0.6), in: .circle)
            .contentShape(.circle)
            .opacity(isEnabled ? 1 : 0.4)
    }
}
