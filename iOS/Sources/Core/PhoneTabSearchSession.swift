import Observation
import SwiftUI

/// Native search controllers can deliver their last composition after editing
/// ends. Bindings belong to one privacy scope/editing generation, so that late
/// text cannot become the next space's query.
@MainActor @Observable final class PhoneTabSearchSession {
    private(set) var text = ""
    private(set) var isPresented = false
    private(set) var privateMode: Bool
    private var generation = UUID()
    init(privateMode: Bool) { self.privateMode = privateMode }

    func switchMode(_ value: Bool) {
        guard privateMode != value else { return }
        endEditing(); privateMode = value
    }
    func endEditing() { generation = UUID(); isPresented = false; text = "" }

    func textBinding(for mode: Bool) -> Binding<String> {
        let token = generation
        return Binding(get: {
            self.privateMode == mode && self.generation == token ? self.text : ""
        }, set: { value in
            guard self.privateMode == mode, self.generation == token,
                  self.isPresented || value.isEmpty else { return }
            self.text = value
        })
    }
    func presentationBinding(for mode: Bool) -> Binding<Bool> {
        let token = generation
        return Binding(get: {
            self.privateMode == mode && self.generation == token && self.isPresented
        }, set: { value in
            guard self.privateMode == mode, self.generation == token else { return }
            self.isPresented = value
        })
    }
}
