import SwiftUI
import UIKit

/// A row you drag sideways: right to pin or unpin, left to delete.
/// Our own, not the list's: the list kept a pinned row stuck in its old place until its swipe closed.
struct SwipeRow<Content: View>: View {
    let id: Int
    @Binding var open: Int?
    let pinned: Bool
    /// Sliding to a new place after a pin: solid, so the rows it passes don't show through.
    var lifted = false
    let onTap: () -> Void
    let onPin: () -> Void
    let onDelete: () -> Void
    @ViewBuilder let content: Content

    @State private var drag: CGFloat = 0
    /// Which side is open: 1 shows the pin button, -1 the delete button.
    @State private var side: CGFloat = 0
    @State private var width: CGFloat = 375
    @State private var pastFull = false

    private let button: CGFloat = 76
    private var rest: CGFloat { open == id ? side * button : 0 }
    private var offset: CGFloat { rest + drag }
    /// Drag right this far and let go to pin at once.
    private var full: CGFloat { width * 0.5 }

    var body: some View {
        content
            .background(lifted ? Color.white : Color.clear)
            .shadow(color: .black.opacity(lifted ? 0.12 : 0), radius: 8, y: 2)
            .offset(x: offset)
            .background(alignment: .leading) {
                action(pinned ? "Unpin" : "Pin", pinned ? "pin.slash.fill" : "pin.fill", Theme.ink, max(offset, 0)) { pin() }
            }
            .background(alignment: .trailing) {
                action("Delete", "trash.fill", .red, max(-offset, 0)) {
                    open = nil
                    onDelete()
                }
            }
            .mask(Rectangle().padding(.vertical, -12))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .onTapGesture {
                if open != nil { withAnimation(.snappy) { open = nil } } else { onTap() }
            }
            .gesture(SidewaysPan(changed: changed, ended: ended))
    }

    private func action(_ title: String, _ icon: String, _ color: Color, _ w: CGFloat,
                        _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            // A pill that stretches with the drag, its name under it, like the phone's own lists.
            VStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: max(w - 12, 0), height: 40)
                    .background(color, in: Capsule())
                Text(title).font(Theme.text(11)).foregroundStyle(Theme.grey).fixedSize()
            }
            .frame(width: w)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .buttonStyle(.plain)
        .opacity(w > 1 && !lifted ? 1 : 0)
    }

    private func changed(_ x: CGFloat) {
        if open != id && open != nil { withAnimation(.snappy) { open = nil } }
        // Past the delete button the row only follows the finger a little.
        let beyond = rest + x + button
        drag = beyond < 0 ? x - beyond * 0.7 : x
        let past = offset > full
        if past != pastFull {
            pastFull = past
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
    }

    private func ended(_ x: CGFloat, _ velocity: CGFloat) {
        let end = offset + velocity * 0.1
        if offset > full {
            pin()
        } else if end > button * 0.5 {
            settle(1)
        } else if end < -button * 0.5 {
            settle(-1)
        } else {
            settle(0)
        }
        pastFull = false
    }

    private func settle(_ to: CGFloat) {
        withAnimation(.snappy) {
            drag = 0
            if to == 0 {
                if open == id { open = nil }
            } else {
                side = to
                open = id
            }
        }
    }

    private func pin() {
        onPin()
        withAnimation(.snappy(duration: 0.35)) { drag = 0 }
    }
}

/// A sideways drag that leaves up-and-down drags to the scroll view.
private struct SidewaysPan: UIGestureRecognizerRepresentable {
    let changed: (CGFloat) -> Void
    let ended: (CGFloat, CGFloat) -> Void

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let x = pan.translation(in: pan.view).x
        switch pan.state {
        case .changed: changed(x)
        case .ended, .cancelled: ended(x, pan.velocity(in: pan.view).x)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer else { return false }
            let v = pan.velocity(in: pan.view)
            return abs(v.x) > abs(v.y)
        }
    }
}
