import SwiftUI

/// Each strip owns its transient drag state. Neither a URL nor an identifier
/// goes on the pasteboard, and a canceled gesture never mutates the session.
struct TabDrag {
    let source: UUID
    let distance: CGFloat

    func destination(in ids: [UUID], stride: CGFloat) -> UUID? {
        guard stride > 0, distance.isFinite, let from = ids.firstIndex(of: source) else { return nil }
        let step = (distance / stride).rounded()
        let to = max(0, min(CGFloat(ids.count - 1), CGFloat(from) + step))
        return ids[Int(to)]
    }
}

extension View {
    @MainActor func reorderableTab(_ tab: BrowserTab, in store: BrowserStore, axis: Axis,
                                  stride: CGFloat, drag: GestureState<TabDrag?>,
                                  visible: [BrowserTab]? = nil) -> some View {
        modifier(TabReordering(tab: tab, store: store, axis: axis, stride: stride,
                              drag: drag, visible: visible))
    }
}

private struct TabReordering: ViewModifier {
    let tab: BrowserTab
    let store: BrowserStore
    let axis: Axis
    let stride: CGFloat
    let drag: GestureState<TabDrag?>
    let visible: [BrowserTab]?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Tabs in one pin group share the same size. The sidebar can be filtered.
    private var group: [UUID] {
        (visible ?? store.tabs).filter { $0.isPinned == tab.isPinned }.map(\.id)
    }
    private func motion(_ value: DragGesture.Value) -> TabDrag {
        let distance = axis == .horizontal ? value.translation.width : value.translation.height
        return TabDrag(source: tab.id, distance: distance)
    }
    private func offset(_ gesture: TabDrag?) -> CGFloat {
        guard let gesture else { return 0 }
        let ids = group
        guard let from = ids.firstIndex(of: gesture.source), let here = ids.firstIndex(of: tab.id) else { return 0 }
        if here == from {
            return min(CGFloat(ids.count - 1 - from) * stride, max(-CGFloat(from) * stride, gesture.distance))
        }
        guard let target = gesture.destination(in: ids, stride: stride),
              let to = ids.firstIndex(of: target) else { return 0 }
        if from < here && here <= to { return -stride }
        if from > here && here >= to { return stride }
        return 0
    }
    private func commit(_ movement: TabDrag) {
        guard let target = movement.destination(in: group, stride: stride) else { return }
        store.moveTab(tab.id, to: target, after: movement.distance > 0)
    }
    func body(content: Content) -> some View {
        let lifted = drag.wrappedValue?.source == tab.id
        let shift = offset(drag.wrappedValue)
        content
            .background(lifted ? AtlasTheme.canvas : .clear, in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
            .shadow(color: .black.opacity(lifted ? 0.13 : 0), radius: 6, y: 2)
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 5, coordinateSpace: .global)
                    .updating(drag) { value, state, _ in state = motion(value) }
                    .onEnded { commit(motion($0)) }
            )
            .accessibilityAction(named: Text(axis == .horizontal ? "Move left" : "Move up")) {
                commit(TabDrag(source: tab.id, distance: -stride))
            }
            .accessibilityAction(named: Text(axis == .horizontal ? "Move right" : "Move down")) {
                commit(TabDrag(source: tab.id, distance: stride))
            }
            .offset(x: axis == .horizontal ? shift : 0, y: axis == .vertical ? shift : 0)
            .animation(lifted || reduceMotion ? nil : .easeOut(duration: 0.14), value: shift)
            .zIndex(lifted ? 1 : 0)
    }
}
