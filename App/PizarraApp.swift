import SwiftUI
import UIKit
import Domain
import CoreKit
import Data
import FeatureAuth
import FeatureClasses
import FeatureClassRoom
import DesignSystem
import BoardKit

// MARK: - Composition root (ensamblado MOCK; en F7 cambia SOLO este archivo)

@MainActor
final class AppModel: ObservableObject {
    enum Route {
        case login
        case home(user: User)
        case room(ClassRoomViewModel, user: User)
    }
    @Published var route: Route = .login
    @Published var currentUser: User?

    static func apiURL() -> URL? {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--api"), i + 1 < a.count else { return nil }
        return URL(string: a[i + 1])
    }
    static var innovacionMode: Bool { CommandLine.arguments.contains("--backend-innovacion") }
    static func option(_ name: String) -> String? {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: name), i + 1 < a.count else { return nil }
        return a[i + 1]
    }
    let innovacionAPI: InnovacionAPI?
    let auth: AuthRepository
    let classes: ClassRepository
    lazy var authVM = AuthViewModel(auth: auth,
        registration: Self.innovacionMode ? auth as? RegistrationRepository : nil,
        demoAccounts: Self.innovacionMode ? [
            ("Alumno demo · Innovación", "alumno.demo", .student),
            ("Profesor demo · Innovación", "profesor.demo", .teacher)
        ] : AuthViewModel.demoAccounts,
        demoPassword: Self.innovacionMode ? "Demo1234!" : "demo1234",
        demoTitle: Self.innovacionMode ? "Cuentas demo (Innovación)" : "Cuentas demo (mock)")
    var users: [User] = []

    init() {
        let kv = UserDefaultsStore()
        if Self.innovacionMode, let api = Self.apiURL() {
            let remote = InnovacionAPI(base: api, store: InnovacionKeychainStore())
            innovacionAPI = remote
            auth = InnovacionAuthRepository(api: remote)
            classes = InnovacionClassRepository(api: remote, classroomIDs:
                (Self.option("--innovacion-classrooms") ?? "").split(separator: ",").map(String.init))
        } else {
            innovacionAPI = nil
            auth = MockAuthRepository(store: kv)
            classes = MockClassRepository()
        }
        users = Self.innovacionMode ? [] : (try? Fixtures.users()) ?? []
    }

    func bootResume() async {
        if CommandLine.arguments.contains("--uitest") { await auth.logout(); return }
        if let u = await auth.resumeSession() {
            proceedHome(u)
            #if DEBUG
            let args = CommandLine.arguments
            if let index = args.firstIndex(of: "--qa-open-class"), index + 1 < args.count {
                await join(classId: args[index + 1], user: u)
            }
            #endif
        }
    }
    func proceedHome(_ user: User) { currentUser = user; route = .home(user: user) }
    func goHome() {
        Orientator.lock(.portrait)
        if let u = currentUser { route = .home(user: u) } else { route = .login }
    }

    func join(classId: String, user: User) async {
        do {
            let session = try await classes.session(for: classId)
            let scene = Self.innovacionMode
                ? BoardScene(sceneBaseSeq: 0, current: 1, pages: [ScenePage(index: 1, objects: [])])
                : try Fixtures.loadScene()
            let allUsers = Self.innovacionMode ? (try await classes.users())
                : (users.isEmpty ? (try? Fixtures.users()) ?? [] : users)
            let queue = try JsonlOfflineQueue()
            let store = SceneStore(scene: scene)
            let channel: any RealtimeChannel
            let core: ServerCore?
            if let api = innovacionAPI {
                let observer = InnovacionChannel(me: user, sessionId: session.id,
                    classroomID: classId, api: api, origin: Self.option("--innovacion-origin"))
                channel = observer; core = nil
                Task { await observer.open() }
            } else if let wsURL = Self.backendWSURL() {    // ws crudo (ref-server u otro)
                let ws = WebSocketChannel(me: user, sessionId: session.id, baseURL: wsURL,
                                          queue: queue, grace: session.grace)
                channel = ws; core = nil
                Task { await ws.open(resuming: false) }
            } else {                                       // modo mock (default)
                let c = ServerCore(session: session, users: allUsers, scene: scene)
                let m = MockRealtimeChannel(me: user, sessionId: session.id, core: c,
                                            queue: queue, grace: session.grace,
                                            autoRestoreAfterMs: nil)
                channel = m; core = c
            }
            route = .room(ClassRoomViewModel(channel: channel, core: core, store: store,
                                             users: allUsers, session: session), user: user)
            Orientator.lock(.landscape)
        } catch {
            currentUser = user
            route = .home(user: user)
        }
    }

    /// --backend-ws ws://host:puerto  (solo QA con ref-server; el backend real es Innovación)
    static func backendWSURL() -> URL? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--backend-ws"), i + 1 < args.count else { return nil }
        return URL(string: args[i + 1])
    }
}

// MARK: - Root

struct RootView: View {
    @ObservedObject var app: AppModel
    @State private var showsAccount = false
    var body: some View {
        content
            .sheet(isPresented: $showsAccount) {
                if let user = app.currentUser {
                    AccountSafetyView(user: user,
                                      deletion: app.auth as? AccountDeletionRepository) {
                        app.currentUser = nil
                        app.route = .login
                    }
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch app.route {
        case .login:
            LoginView(vm: app.authVM) { user in
                Task { @MainActor in app.proceedHome(user) }
            }
        case .home(let user):
            homeView(user)
        case .room(let vm, _):
            ClassRoomView(vm: vm, onExit: { app.goHome() })
        }
    }

    @ViewBuilder
    private func homeView(_ user: User) -> some View {
        let vm = ClassesViewModel(user: user, repo: app.classes,
                                  onStart: { c in Task { await app.join(classId: c.id, user: user) } },
                                  onFinish: { _ in })
        ClassesHomeView(vm: vm, onAccount: { showsAccount = true }) {
            Task { await app.auth.logout(); app.currentUser = nil; app.route = .login }
        }
    }
}

// MARK: - App entry

@main
struct PizarraApp: App {
    @StateObject private var app = AppModel()
    var body: some Scene {
        WindowGroup {
            RootView(app: app)
                .preferredColorScheme({
                    #if DEBUG
                    if CommandLine.arguments.contains("--qa-dark") { return ColorScheme.dark }
                    if CommandLine.arguments.contains("--qa-light") { return ColorScheme.light }
                    #endif
                    return nil
                }())
                .task { await app.bootResume() }
        }
    }
}

// MARK: - Orientación (sala = landscape bloqueado; resto = portrait — plan §5.2)

enum Orientator {
    static func lock(_ mask: UIInterfaceOrientationMask) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else { return }
        if #available(iOS 16.0, *) {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
        }
    }
}
