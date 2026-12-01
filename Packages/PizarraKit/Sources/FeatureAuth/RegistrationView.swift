import SwiftUI
import Domain
import CoreKit

struct RegistrationView: View {
    let repository: RegistrationRepository
    let remember: Bool
    let onRegistered: (User) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var passwordFocused: Bool
    @State private var name = ""
    @State private var username = ""
    @State private var email = ""
    @State private var password = ""
    @State private var showsPassword = false
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Nombre", text: $name).accessibilityIdentifier("registerName")
                    #if os(iOS)
                    TextField("Correo electrónico", text: $email)
                        .textInputAutocapitalization(.never).keyboardType(.emailAddress)
                        .accessibilityIdentifier("registerEmail")
                    #else
                    TextField("Correo electrónico", text: $email)
                    #endif
                    TextField("Usuario (minúsculas, sin espacios)", text: $username)
                        #if os(iOS)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        #endif
                        .accessibilityIdentifier("registerUsername")
                    HStack {
                        Group {
                            if showsPassword {
                                TextField("Contraseña (mín. 8, con letra y número)", text: $password)
                            } else {
                                #if os(iOS)
                                SecureField("Contraseña (mín. 8, con letra y número)", text: $password)
                                    .textContentType(.newPassword)
                                #else
                                SecureField("Contraseña (mín. 8, con letra y número)", text: $password)
                                #endif
                            }
                        }
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("registerPassword")
                        .focused($passwordFocused)
                        .submitLabel(.done)
                        .onSubmit { passwordFocused = false }

                        Button(showsPassword ? "Ocultar" : "Mostrar") { showsPassword.toggle() }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(showsPassword ? "Ocultar contraseña" : "Mostrar contraseña")
                            .accessibilityIdentifier("toggleRegisterPassword")
                    }
                    Text("El alta pública crea cuentas de alumno. Los docentes los asigna la institución.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .disabled(loading)
                if let error {
                    Text(error).foregroundStyle(.red)
                        .accessibilityIdentifier("registerError")
                }
                Button(loading ? "Creando cuenta…" : "Crear cuenta") {
                    loading = true
                    Task { await submit() }
                }
                .accessibilityIdentifier("submitRegistration")
                .disabled(loading || name.trimmed.isEmpty || username.trimmed.count < 3
                          || email.trimmed.isEmpty || password.count < 8)
            }
            .navigationTitle("Registro")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }.disabled(loading)
                }
            }
        }
        .interactiveDismissDisabled(loading)
    }

    @MainActor
    private func submit() async {
        error = nil
        defer { loading = false }
        do {
            let user = try await repository.register(
                name: name.trimmed, username: username.trimmed.lowercased(),
                email: email.trimmed, password: password, remember: remember
            )
            onRegistered(user)
        } catch let failure as AppError {
            error = failure.message
        } catch {
            self.error = "No se pudo completar el registro. Inténtalo de nuevo."
        }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
