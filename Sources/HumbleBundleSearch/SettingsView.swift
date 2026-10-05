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
                if SafariCookies.humbleSession() != nil {
                    Label("Sessão detectada no Safari — Sincronizar funciona direto",
                          systemImage: "checkmark.circle.fill")
                        .font(.caption).foregroundStyle(.green)
                }
                SecureField("cookie _simpleauth_sess (só se não usa Safari)",
                            text: $cookie)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Button("Salvar no Keychain") {
                        Keychain.set(cookie, account: "humble_session")
                        saved = true
                    }
                    .disabled(cookie.isEmpty)
                    if saved { Text("salvo").foregroundStyle(.secondary) }
                }
                Text("Com login no Safari o cookie é lido sozinho. "
                     + "Outro browser: copie _simpleauth_sess manualmente.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding()
        .frame(width: 460)
        .onAppear { cookie = Keychain.get(account: "humble_session") ?? "" }
    }
}
