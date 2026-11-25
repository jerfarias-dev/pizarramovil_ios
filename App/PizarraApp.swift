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

    let auth: AuthRepository = MockAuthRepository(store: UserDefaultsStore())
    let classes: ClassRepository = MockClassRepository()
    lazy var authVM = AuthViewModel(auth: auth)
    var users: [User] = []

    init() { users = (try? Fixtures.users()) ?? [] }

    func bootResume() async {
        if CommandLine.arguments.contains("--uitest") { await auth.logout(); return }
        if let u = await auth.resumeSession() { proceedHome(u) }
    }
    func proceedHome(_ user: User) { currentUser = user; route = .home(user: user) }
    func goHome() {
        Orientator.lock(.portrait)
        if let u = currentUser { route = .home(user: u) } else { route = .login }
    }

    func join(classId: String, user: User) async {
        do {
            let session = try await classes.session(for: classId)
            let scene = try Fixtures.loadScene()
            let allUsers = users + ClassRoomViewModel.botUsers
            let core = ServerCore(session: session, users: allUsers, scene: scene)
            let queue = try JsonlOfflineQueue()
            let channel = MockRealtimeChannel(me: user, sessionId: session.id, core: core,
                                              queue: queue, grace: session.grace,
                                              autoRestoreAfterMs: nil)
            let store = SceneStore(scene: scene)
            route = .room(ClassRoomViewModel(channel: channel, core: core, store: store,
                                             users: allUsers, session: session), user: user)
            Orientator.lock(.landscape)
        } catch {
            currentUser = user
            route = .home(user: user)
        }
    }
}

// MARK: - Root

struct RootView: View {
    @ObservedObject var app: AppModel
    var body: some View {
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
        ZStack(alignment: .topTrailing) {
            Group {
                if user.role == .teacher { TeacherHomeView(vm: vm) }
                else { StudentHomeView(vm: vm) }
            }
            Button { Task { await app.auth.logout(); app.route = .login } } label: {
                Text("Salir")
                    .font(.caption).padding(8)
                    .background(AVColor.surface, in: Capsule())
            }.buttonStyle(.plain).padding(12)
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
                .preferredColorScheme(.light)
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
