import SwiftUI

struct LoginView: View {
    @EnvironmentObject var model: AppModel
    @State private var email = ""
    @State private var password = ""
    @State private var key = ""
    @State private var useKey = false
    @State private var busy = false
    @State private var error = ""

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.16, green: 0.08, blue: 0.2), Theme.bg], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            VStack(spacing: 22) {
                Image(systemName: "sparkles.tv")
                    .font(.system(size: 64, weight: .light))
                    .foregroundStyle(LinearGradient(colors: [.orange, .pink, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                Text("Sofá").font(.system(size: 44, weight: .bold, design: .rounded))
                Text("Entre com a sua conta do Stremio. Seus addons, a biblioteca e o Continuar assistindo vêm de lá.")
                    .font(.callout).foregroundColor(Theme.dim).multilineTextAlignment(.center)

                VStack(spacing: 12) {
                    if useKey {
                        SecureField("Chave de autenticação (authKey)", text: $key)
                            .textContentType(.password)
                    } else {
                        TextField("E-mail", text: $email)
                            .textContentType(.username).keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        SecureField("Senha", text: $password).textContentType(.password)
                    }
                }
                .textFieldStyle(.plain)
                .padding(14)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                .frame(maxWidth: 420)

                if !error.isEmpty { Text(error).font(.footnote).foregroundColor(.red.opacity(0.9)) }

                Button(action: submit) {
                    HStack {
                        if busy { ProgressView().tint(.black) }
                        Text("Entrar").bold()
                    }
                        .frame(maxWidth: 420).padding(.vertical, 14)
                        .background(.white, in: Capsule()).foregroundColor(.black)
                }
                .disabled(busy || (useKey ? key.isEmpty : email.isEmpty || password.isEmpty))

                Button(useKey ? "Usar e-mail e senha" : "Tenho uma chave de autenticação") { useKey.toggle(); error = "" }
                    .font(.footnote).foregroundColor(Theme.dim)
                Text("A senha vai só para o Stremio. O Sofá guarda a chave de acesso no Keychain deste iPad.")
                    .font(.caption2).foregroundColor(Theme.faint).multilineTextAlignment(.center).frame(maxWidth: 420)
            }
            .padding(32)
        }
    }

    private func submit() {
        busy = true; error = ""
        Task {
            do {
                if useKey {
                    let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
                    try await Stremio.check(key: k)
                    model.didSignIn(key: k)
                } else {
                    let k = try await Stremio.login(email: email.trimmingCharacters(in: .whitespaces), password: password)
                    model.didSignIn(key: k)
                }
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}
