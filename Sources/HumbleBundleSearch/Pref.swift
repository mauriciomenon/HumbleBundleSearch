import SwiftUI
import LibraryCore

/// No lugar do @AppStorage: mesma ergonomia (`$x` vira Binding), mas o
/// valor mora em app_prefs no banco (PrefStore). A view que le o valor no
/// body re-renderiza quando ele muda (PrefStore e @Observable).
@propertyWrapper
struct Pref<Value: Codable & Sendable>: DynamicProperty, Sendable {
    let key: String
    let initial: Value

    init(wrappedValue: Value, _ key: String) {
        self.key = key
        initial = wrappedValue
    }

    var wrappedValue: Value {
        get { PrefStore.shared.get(key, as: Value.self) ?? initial }
        nonmutating set { PrefStore.shared.set(key, newValue) }
    }

    var projectedValue: Binding<Value> {
        Binding(get: { wrappedValue }, set: { wrappedValue = $0 })
    }
}
