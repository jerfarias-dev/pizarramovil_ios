import SwiftUI
import Combine
import Domain
import CoreKit
import DesignSystem

/// Login + selector de rol (image_0 / "Acceso a la plataforma").
/// F0: usuarios demo desde fixtures (Ana=Alumno, Carlos=Maestro); admin se rechaza: es web.
@MainActor
public final class AuthViewModel: ObservableObject {
    @Published public var email = ""
    @Published public var password = ""
    @Published public var remember = true
    @Published public var state: UiState<User> = .idle
    @Published public var stateProbe = "idle"
    public let auth: AuthRepository
    let registration: RegistrationRepository?

    public let availableDemoAccounts: [(label: String, email: String, role: Role)]
    public let demoTitle: String
    private let demoPassword: String
    public init(auth: AuthRepository, registration: RegistrationRepository? = nil,
                demoAccounts: [(label: String, email: String, role: Role)] = AuthViewModel.demoAccounts,
                demoPassword: String = "demo1234", demoTitle: String = "Cuentas demo (mock)") {
        self.auth = auth
        self.registration = registration
        self.availableDemoAccounts = demoAccounts; self.demoPassword = demoPassword; self.demoTitle = demoTitle
    }

    public func login() async {
        state = .loading
        stateProbe = "loading"
        do {
            let user = try await auth.login(user: email, password: password, remember: remember)
            state = .data(user)
            stateProbe = "data(\(user.id))"
        } catch let e as AppError {
            state = .error(e)
            stateProbe = "error(\(e.kind.rawValue):\(e.message))"
        } catch {
            state = .error(AppError(.generic, message: "Error inesperado \(type(of: error))"))
            stateProbe = "error(raw \(type(of: error)))"
        }
    }

    /// Demo rápido con los mockups: ana (alumna) / carlos (maestro)
    public static let demoAccounts: [(label: String, email: String, role: Role)] = [
        ("Ana Aguilar · Alumna", "22003456@uveg.edu.mx", .student),
        ("Dr. Carlos Méndez · Maestro", "cmendez@uveg.edu.mx", .teacher),
    ]
    public func useDemo(_ e: String) { email = e; password = demoPassword }
}

public enum UiState<T: Equatable>: Equatable {
    case idle, loading, data(T), error(AppError)
}

public struct LoginView: View {
    @ObservedObject var vm: AuthViewModel
    @State private var showsRegistration = false
    @State private var showsPrivacy = false
    var onLogged: (User) -> Void

    public init(vm: AuthViewModel, onLogged: @escaping (User) -> Void) {
        self.vm = vm; self.onLogged = onLogged
    }

    public var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                hero.frame(maxWidth: geo.size.width > 700 ? geo.size.width * 0.45 : 0)
                    .opacity(geo.size.width > 700 ? 1 : 0)
                form
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AVColor.background)
        }
        .sheet(isPresented: $showsRegistration) {
            if let registration = vm.registration {
                RegistrationView(repository: registration, remember: vm.remember) { user in
                    showsRegistration = false
                    onLogged(user)
                }
            }
        }
        .sheet(isPresented: $showsPrivacy) { PrivacyPolicyView() }
        .onChange(of: vm.state) { newValue in
            if case .data(let u) = newValue { onLogged(u) }
        }
    }

    private var hero: some View {
        ZStack(alignment: .leading) {
            LinearGradient(colors: [AVColor.brandNavy, AVColor.brandNavySoft, AVColor.brandPrimary],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(alignment: .leading, spacing: AVSpacing.m) {
                Image(systemName: "graduationcap.fill").font(.largeTitle).foregroundStyle(.white)
                Text("Aula Virtual").font(.largeTitle.weight(.heavy)).foregroundStyle(.white)
                Text("Clases en tiempo real,\ninteractivas y colaborativas")
                    .font(.title3).foregroundStyle(.white.opacity(0.9))
                VStack(alignment: .leading, spacing: 12) {
                    heroRow("pencil.and.outline", "Pizarrón interactivo")
                    heroRow("person.3.fill", "Hasta 60 participantes")
                    heroRow("chart.bar.fill", "Seguimiento y reportes")
                    heroRow("clock.arrow.circlepath", "Sincronización ≤ 150 ms")
                }.padding(.top, AVSpacing.s)
            }
            .padding(AVSpacing.xl)
        }
    }
    private func heroRow(_ s: String, _ t: String) -> some View {
        Label(t, systemImage: s).foregroundStyle(.white).font(.body)
    }

    private var form: some View {
        ScrollView {
            VStack(spacing: AVSpacing.l) {
                VStack(spacing: 6) {
                    Image(systemName: "graduationcap.fill")
                        .font(.largeTitle).foregroundStyle(AVColor.brandInk)
                    Text("Inicia sesión en tu cuenta")
                        .font(AVFont.title(22)).foregroundStyle(AVColor.ink)
                }.padding(.top, AVSpacing.xl)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Usuario o correo institucional").font(AVFont.caption).foregroundStyle(AVColor.ink)
                    HStack {
                        Image(systemName: "person").foregroundStyle(AVColor.inkMuted)
                        #if os(iOS)
                        TextField("Ingresa tu usuario o correo", text: $vm.email)
                            .textInputAutocapitalization(.never).keyboardType(.emailAddress)
                        #else
                        TextField("Ingresa tu usuario o correo", text: $vm.email)
                        #endif
                    }.padding(12).background(AVColor.surface, in: RoundedRectangle(cornerRadius: AVRadius.control))
                        .overlay(RoundedRectangle(cornerRadius: AVRadius.control).stroke(AVColor.cardStroke))
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Contraseña").font(AVFont.caption)
                    HStack {
                        Image(systemName: "lock").foregroundStyle(AVColor.inkMuted)
                        SecureField("Ingresa tu contraseña", text: $vm.password)
                        Image(systemName: "eye.slash").foregroundStyle(AVColor.inkMuted)
                    }.padding(12).background(AVColor.surface, in: RoundedRectangle(cornerRadius: AVRadius.control))
                        .overlay(RoundedRectangle(cornerRadius: AVRadius.control).stroke(AVColor.cardStroke))
                }
                HStack {
                    Toggle("Recordar mi sesión", isOn: $vm.remember)
                        .toggleStyle(SwitchToggleStyle(tint: AVColor.brandPrimary))
                        .font(AVFont.caption)
                    Spacer()
                    Button("¿Olvidaste tu contraseña?") {}.font(AVFont.caption)
                        .foregroundStyle(AVColor.brandInk)
                }

                Text(vm.stateProbe).font(AVFont.caption)
                    .accessibilityIdentifier("stateProbe")
                switch vm.state {
                case .loading: ProgressView()
                case .error(let e):
                    Text(e.message).font(AVFont.caption).foregroundStyle(AVColor.leaveRed)
                        .padding(.horizontal).frame(maxWidth: .infinity)
                default:
                    PrimaryButton("Iniciar sesión") { Task { await vm.login() } }
                        .accessibilityIdentifier("loginButton")
                }

                if vm.registration != nil {
                    Button("Crear cuenta") { showsRegistration = true }
                        .accessibilityIdentifier("openRegistration")
                        .disabled(vm.state == .loading)
                }

                HStack { Rectangle().fill(AVColor.cardStroke).frame(height: 1)
                    Text("o continúa con").font(AVFont.caption).foregroundStyle(AVColor.inkMuted)
                    Rectangle().fill(AVColor.cardStroke).frame(height: 1) }

                PrimaryButton("Iniciar sesión con cuenta institucional", system: "building.columns",
                              style: .outline) { Task { await vm.login() } } // F0: mismo mock

                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text(vm.demoTitle).font(AVFont.caption).foregroundStyle(AVColor.inkMuted)
                    ForEach(vm.availableDemoAccounts, id: \.email) { acc in
                        Button { vm.useDemo(acc.email) } label: {
                            HStack {
                                Image(systemName: acc.role == .teacher ? "person.and.video.fill" : "book.closed.fill")
                                Text(acc.label).font(AVFont.caption)
                            }
                        }
                        .buttonStyle(.plain).foregroundStyle(AVColor.ink)
                        .accessibilityIdentifier(acc.role == .teacher ? "demoTeacher" : "demoStudent")
                    }
                }

                Button("Privacidad y datos") { showsPrivacy = true }
                    .font(AVFont.caption)
                    .foregroundStyle(AVColor.brandInk)
                    .accessibilityIdentifier("openPrivacy")
            }
            .padding(AVSpacing.l)
            .frame(maxWidth: 420)
            .frame(maxWidth: .infinity)
        }
    }
}
