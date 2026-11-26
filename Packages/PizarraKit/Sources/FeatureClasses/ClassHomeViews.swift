import SwiftUI
import Combine
import Domain
import CoreKit
import DesignSystem

/// Home alumno ("¡Hola, Alumno!" + Mis clases con progreso) y maestro (sesiones + iniciar).
@MainActor
public final class ClassesViewModel: ObservableObject {
    @Published public var state: AuthUiState<[ClassCourse]> = .idle
    @Published public var teacherId: String?
    public let user: User
    public let repo: ClassRepository
    public let onStart: (ClassCourse) -> Void
    public let onFinish: (ClassCourse) -> Void

    public init(user: User, repo: ClassRepository,
                onStart: @escaping (ClassCourse) -> Void,
                onFinish: @escaping (ClassCourse) -> Void) {
        self.user = user; self.repo = repo; self.onStart = onStart; self.onFinish = onFinish
    }

    public enum AuthUiState<T> { case idle, loading, data(T), error(AppError) }

    public func load() async {
        state = .loading
        do { state = .data(try await repo.classes(for: user)) }
        catch { state = .error((error as? AppError) ?? AppError(.generic, message: "Error")) }
    }

    public var titleGreeting: String {
        user.role == .teacher ? "Mis sesiones" : "¡Hola, \(user.name.split(separator: " ").first.map(String.init) ?? user.name)!"
    }
    public func progress(for c: ClassCourse) -> Double? { c.progressByStudent[user.id] }
    public func teacherName(_ c: ClassCourse, users: [User]) -> String {
        users.first { $0.id == c.teacherId }?.name ?? c.teacherId
    }
}

public struct StudentHomeView: View {
    @ObservedObject var vm: ClassesViewModel
    @State private var users: [User] = []

    public init(vm: ClassesViewModel) { self.vm = vm }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AVSpacing.m) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(vm.titleGreeting).font(AVFont.title(26)).foregroundStyle(AVColor.ink)
                    Text("Continúa con tus clases").foregroundStyle(AVColor.inkMuted)
                }
                AppCard {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Mis clases").font(.title2.bold())
                            Text("Accede a tus materias, actividades y materiales.")
                                .font(AVFont.caption).opacity(0.9)
                        }.foregroundStyle(.white)
                        Spacer()
                        Image(systemName: "laptopgoods.and.cap.fill")
                            .font(.system(size: 44)).foregroundStyle(.white.opacity(0.85))
                    }
                    .padding(AVSpacing.m)
                    .background(LinearGradient(colors: [AVColor.brandNavy, AVColor.brandPrimary],
                                               startPoint: .leading, endPoint: .trailing),
                                in: RoundedRectangle(cornerRadius: AVRadius.card))
                }
                Text("Mis clases activas").font(.headline)
                switch vm.state {
                case .loading, .idle:
                    ProgressView().task { await vm.load() }
                case .error(let e):
                    VStack { Text(e.message).foregroundStyle(AVColor.leaveRed)
                        Button("Reintentar") { Task { await vm.load() } } }
                case .data(let list) where list.isEmpty:
                    Text("Aún no tienes clases asignadas.").foregroundStyle(AVColor.inkMuted)
                case .data(let list):
                    LazyVStack(spacing: AVSpacing.s) {
                        ForEach(list) { c in
                            AppCard {
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(c.title).font(.headline)
                                        if let p = vm.progress(for: c) {
                                            ProgressView(value: p)
                                            Text("\(Int(p * 100))%").font(AVFont.caption)
                                                .foregroundStyle(AVColor.inkMuted)
                                        }
                                    }
                                    Spacer()
                                    if c.isLive {
                                        Button { vm.onStart(c) } label: {
                                            Text("Unirse")
                                                .fontWeight(.semibold).foregroundStyle(.white)
                                                .padding(.horizontal, 14).padding(.vertical, 8)
                                                .background(AVColor.liveGreen, in: Capsule())
                                        }.buttonStyle(.plain).accessibilityIdentifier("join-\(c.id)")
                                    }
                                }
                            }.onTapGesture { if c.isLive { vm.onStart(c) } }
                        }
                    }
                }
            }.padding(AVSpacing.m)
        }
        .background(AVColor.background)
        .task {
            users = (try? await vm.repo.users()) ?? []
            if case .idle = vm.state { await vm.load() }
        }
    }
}

public struct TeacherHomeView: View {
    @ObservedObject var vm: ClassesViewModel
    public init(vm: ClassesViewModel) { self.vm = vm }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AVSpacing.m) {
                Text("Mis sesiones").font(AVFont.title(26))
                switch vm.state {
                case .loading, .idle: ProgressView().task { await vm.load() }
                case .error(let e): Text(e.message).foregroundStyle(AVColor.leaveRed)
                case .data(let list) where list.isEmpty:
                    Text("Aún no tienes sesiones asignadas.").foregroundStyle(AVColor.inkMuted)
                case .data(let list):
                    LazyVStack(spacing: AVSpacing.s) {
                        ForEach(list) { c in
                            AppCard {
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(c.id).font(AVFont.caption).foregroundStyle(AVColor.inkMuted)
                                        Text(c.title).font(.headline)
                                    }
                                    Spacer()
                                    if c.isLive {
                                        HStack {
                                            Button("Finalizar") { vm.onFinish(c) }
                                                .buttonStyle(.bordered).tint(AVColor.leaveRed)
                                            Button { vm.onStart(c) } label: {
                                                Text("Abrir pizarra").fontWeight(.semibold)
                                                    .foregroundStyle(.white)
                                                    .padding(.horizontal, 12).padding(.vertical, 8)
                                                    .background(AVColor.brandPrimary, in: Capsule())
                                            }.buttonStyle(.plain).accessibilityIdentifier("join-\(c.id)")
                                        }
                                    } else {
                                        Button("Iniciar clase") { vm.onStart(c) }
                                            .buttonStyle(.borderedProminent).tint(AVColor.brandPrimary)
                                    }
                                }
                            }
                        }
                    }
                }
            }.padding(AVSpacing.m)
        }
        .background(AVColor.background)
        .task { if case .idle = vm.state { await vm.load() } }
    }
}
