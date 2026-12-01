import SwiftUI
import Domain
import CoreKit
import DesignSystem

/// URL canónica de la política publicada por el portal web (misma que Play Console / App Store Connect).
/// URL canónica publicada en App Store Connect (política de privacidad).
public let privacyPolicyURL = URL(string: "https://aulavirtual.uveg.mx/privacidad")!
public let supportURL = URL(string: "https://aulavirtual.uveg.mx/soporte")!

/// Política resumida dentro de la app. Apple exige que la política sea alcanzable sin salir de la app;
/// el texto completo vive en el portal y se abre con el botón inferior.
public struct PrivacyPolicyView: View {
    @Environment(\.dismiss) private var dismiss
    public init() {}

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: AVSpacing.m) {
                    Text("Privacidad y datos").font(AVFont.title(26))
                    Text("Aula Virtual · UVEG").font(AVFont.caption).foregroundStyle(AVColor.inkMuted)

                    policySection("Qué datos usamos",
                        "Nombre, correo institucional, matrícula y el contenido que dibujas o escribes en el pizarrón. También guardamos la sesión y la preferencia de tema en el dispositivo.")
                    policySection("Para qué",
                        "Autenticarte, mostrarte tus clases, sincronizar el pizarrón en tiempo real y conservar tu progreso académico. No usamos tus datos para publicidad ni los vendemos.")
                    policySection("Con quién",
                        "Solo con el personal docente y administrativo de tu institución y con el proveedor de infraestructura que aloja el servicio. No hay rastreadores ni SDK publicitarios.")
                    policySection("Cuánto tiempo",
                        "Mientras tu cuenta esté activa y el tiempo que exija la normativa académica. Al eliminar tu cuenta borramos tus datos personales y dejamos las trazas académicas sin identificarte.")
                    policySection("Tus derechos",
                        "Puedes acceder, corregir o eliminar tus datos desde Mi perfil. Para ejercer los derechos ARCO escribe a privacidad@uveg.edu.mx.")

                    Link(destination: privacyPolicyURL) {
                        Label("Ver la política completa", systemImage: "safari")
                    }
                    .font(AVFont.body)

                    Link(destination: supportURL) {
                        Label("Soporte institucional", systemImage: "questionmark.circle")
                    }
                    .font(AVFont.body)
                }
                .padding(AVSpacing.l)
                .frame(maxWidth: 560, alignment: .leading)
            }
            .background(AVColor.background)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Cerrar") { dismiss() } }
            }
        }
    }

    private func policySection(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline).foregroundStyle(AVColor.ink)
            Text(body).font(AVFont.body).foregroundStyle(AVColor.inkMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Hoja "Cuenta y privacidad": política + eliminación definitiva de la cuenta.
/// La eliminación solo aparece cuando el backend real implementa `AccountDeletionRepository`.
public struct AccountSafetyView: View {
    @Environment(\.dismiss) private var dismiss
    let user: User
    let deletion: (any AccountDeletionRepository)?
    let onDeleted: () -> Void

    @State private var confirming = false
    @State private var deleting = false
    @State private var error: String?
    @State private var showsPolicy = false

    public init(user: User, deletion: (any AccountDeletionRepository)?, onDeleted: @escaping () -> Void) {
        self.user = user; self.deletion = deletion; self.onDeleted = onDeleted
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: AVSpacing.l) {
                    AppCard {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(user.name).font(.headline).foregroundStyle(AVColor.ink)
                            Text(user.email).font(AVFont.caption).foregroundStyle(AVColor.inkMuted)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Button {
                        showsPolicy = true
                    } label: {
                        Label("Privacidad y datos", systemImage: "hand.raised.fill")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .font(AVFont.body)
                    .padding(AVSpacing.m)
                    .background(AVColor.surface, in: RoundedRectangle(cornerRadius: AVRadius.card))
                    .accessibilityIdentifier("accountPrivacy")

                    if deletion != nil {
                        VStack(alignment: .leading, spacing: AVSpacing.s) {
                            Text("Eliminar mi cuenta").font(.headline).foregroundStyle(AVColor.ink)
                            Text("Borra tu nombre, correo, matrícula, preferencias y participación. Esta acción no se puede deshacer.")
                                .font(AVFont.caption).foregroundStyle(AVColor.inkMuted)
                            if let error {
                                Text(error).font(AVFont.caption).foregroundStyle(AVColor.leaveRed)
                                    .accessibilityIdentifier("accountDeleteError")
                            }
                            PrimaryButton(deleting ? "Eliminando…" : "Eliminar mi cuenta",
                                          system: "trash", style: .danger) {
                                confirming = true
                            }
                            .disabled(deleting)
                            .accessibilityIdentifier("accountDelete")
                        }
                        .padding(AVSpacing.m)
                        .background(AVColor.surface, in: RoundedRectangle(cornerRadius: AVRadius.card))
                        .overlay(RoundedRectangle(cornerRadius: AVRadius.card).stroke(AVColor.leaveRed.opacity(0.35)))
                    }
                }
                .padding(AVSpacing.l)
                .frame(maxWidth: 560, alignment: .leading)
            }
            .background(AVColor.background)
            .navigationTitle("Cuenta")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cerrar") { dismiss() } }
            }
            .sheet(isPresented: $showsPolicy) { PrivacyPolicyView() }
            .confirmationDialog("¿Eliminar tu cuenta definitivamente?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Eliminar definitivamente", role: .destructive) { Task { await performDelete() } }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("Se borrarán tus datos personales y cerrarás sesión. No se puede deshacer.")
            }
        }
    }

    private func performDelete() async {
        guard let deletion else { return }
        deleting = true; error = nil
        do {
            try await deletion.deleteAccount()
            deleting = false
            dismiss()
            onDeleted()
        } catch {
            deleting = false
            self.error = (error as? AppError)?.message ?? "No se pudo eliminar la cuenta. Inténtalo de nuevo."
        }
    }
}
