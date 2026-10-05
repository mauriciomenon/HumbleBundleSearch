import SwiftUI
import LibraryCore

struct SettingsView: View {
    @AppStorage("appearance") var appearance = 0
    @State private var cookie = ""
    @State private var saved = false

    var body: some View {
        Form {
            Picker("Aparência", selection: $appearance) {
                Text("Sistema").tag(0)
                Text("Claro").tag(1)
                Text("Escuro").tag(2)
            }
            Section("Humble Bundle") {
                SecureField("cookie _simpleauth_sess", text: $cookie)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Button("Salvar no Keychain") {
                        Keychain.set(cookie, account: "humble_session")
                        saved = true
                    }
                    .disabled(cookie.isEmpty)
                    if saved { Text("salvo").foregroundStyle(.secondary) }
                }
                Text("Safari → Develop → Web Inspector → Storage → Cookies → "
                     + "humblebundle.com → _simpleauth_sess")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding()
        .frame(width: 460)
        .onAppear { cookie = Keychain.get(account: "humble_session") ?? "" }
    }
}
