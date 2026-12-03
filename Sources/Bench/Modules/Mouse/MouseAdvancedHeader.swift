import AppKit
import SwiftUI

/// One normal native button spans the entire form column. Its chevron is only
/// artwork; expanding the row never steals events from the controls below it.
struct MouseAdvancedHeader: NSViewRepresentable {
    @Binding var expanded: Bool

    @MainActor final class Coordinator: NSObject {
        var expanded: Binding<Bool>
        init(_ expanded: Binding<Bool>) { self.expanded = expanded }
        @objc func toggle(_ sender: NSButton) { expanded.wrappedValue.toggle() }
    }

    func makeCoordinator() -> Coordinator { Coordinator($expanded) }
    func makeNSView(context: Context) -> NSButton {
        let b = NSButton(title: "高级设置", target: context.coordinator, action: #selector(Coordinator.toggle(_:)))
        b.setButtonType(.momentaryPushIn)
        b.isBordered = false; b.alignment = .left; b.imagePosition = .imageLeading; b.imageHugsTitle = true
        b.font = .systemFont(ofSize: 13, weight: .medium)
        b.focusRingType = .default
        b.setContentHuggingPriority(.defaultLow, for: .horizontal)
        b.setAccessibilityIdentifier("bench.mouse.advanced"); b.setAccessibilityLabel("高级设置")
        b.toolTip = "点击整行展开或收起高级设置"
        return b
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.expanded = $expanded
        button.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        button.setAccessibilityExpanded(expanded)
        button.setAccessibilityValueDescription(expanded ? "已展开" : "已收起")
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSButton, context: Context) -> CGSize? {
        CGSize(width: proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? nsView.intrinsicContentSize.width, height: 30)
    }
}
