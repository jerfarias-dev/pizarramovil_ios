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
    @State private var email = ""
    @State private var matricula = ""
    @State private var password = ""
    @State private var showsPassword = false
    @State private var role = Role.student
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
                    TextField("Matrícula (opcional)", text: $matricula)
                        .accessibilityIdentifier("registerMatricula")
                    HStack {
                        Group {
                            if showsPassword {
                                TextField("Contraseña (mínimo 6 caracteres)", text: $password)
                            } else {
                                #if os(iOS)
                                SecureField("Contraseña (mínimo 6 caracteres)", text: $password)
                                    .textContentType(.newPassword)
                                #else
                                SecureField("Contraseña (mínimo 6 caracteres)", text: $password)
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
                    Picker("Rol", selection: $role) {
                        Text("Alumno").tag(Role.student)
                        Text("Docente").tag(Role.teacher)
                    }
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
                .disabled(loading || name.trimmed.isEmpty || email.trimmed.isEmpty || password.count < 6)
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
                name: name.trimmed, email: email.trimmed,
                matricula: matricula.trimmed.isEmpty ? nil : matricula.trimmed,
                password: password, role: role, remember: remember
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
