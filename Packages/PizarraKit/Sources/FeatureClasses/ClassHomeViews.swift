import SwiftUI
import Combine
import Domain
import CoreKit
import DesignSystem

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
        if case .loading = state { return }
        state = .loading
        do { state = .data(try await repo.classes(for: user)) }
        catch { state = .error((error as? AppError) ?? AppError(.generic, message: "No pudimos cargar tus materias.")) }
    }

    public var titleGreeting: String {
        "¡Hola, \(user.name.split(separator: " ").first.map(String.init) ?? user.name)!"
    }
    public func progress(for c: ClassCourse) -> Double? { c.progressByStudent[user.id] }
    public func teacherName(_ c: ClassCourse, users: [User]) -> String {
        users.first { $0.id == c.teacherId }?.name ?? c.teacherId
    }
}

/// Misma jerarquía y estados para alumno/docente, una columna en teléfono y dos en tablet.
public struct ClassesHomeView: View {
    @ObservedObject var vm: ClassesViewModel
    let onAccount: (() -> Void)?
    let onLogout: () -> Void
    private var teacher: Bool { vm.user.role == .teacher }
    private var list: [ClassCourse] {
        if case .data(let classes) = vm.state { return classes }
        return []
    }

    public init(vm: ClassesViewModel, onAccount: (() -> Void)? = nil,
                onLogout: @escaping () -> Void = {}) {
        self.vm = vm; self.onAccount = onAccount; self.onLogout = onLogout
    }

    public var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    header
                    VStack(alignment: .leading, spacing: 6) {
                        Text(vm.titleGreeting).font(AVFont.title(28)).foregroundStyle(AVColor.ink)
                        Text("Tu aula, siempre a mano.").font(AVFont.body).foregroundStyle(AVColor.inkMuted)
                    }
                    hero
                    HStack {
                        Text("Tus materias").font(.title2.weight(.bold)).foregroundStyle(AVColor.ink)
                        Spacer()
                        if case .data = vm.state {
                            Text("\(list.count) \(list.count == 1 ? "materia" : "materias")")
                                .font(AVFont.caption).foregroundStyle(AVColor.inkMuted)
                                .accessibilityIdentifier("homeClassCount")
                        }
                    }
                    switch vm.state {
                    case .idle, .loading:
                        ProgressView("Cargando materias…").frame(maxWidth: .infinity).padding(24)
                    case .error(let error):
                        AppCard {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("No pudimos cargar tus materias.").font(.headline).foregroundStyle(AVColor.ink)
                                Text(error.message).foregroundStyle(AVColor.inkMuted)
                                PrimaryButton("Reintentar") { Task { await vm.load() } }
                            }
                        }
                    case .data(let classes) where classes.isEmpty:
                        AppCard {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Aún no tienes materias asignadas").font(.headline).foregroundStyle(AVColor.ink)
                                Text(teacher ? "Aquí aparecerán las materias que impartes." : "Aquí aparecerán las materias en las que estás inscrito.")
                                    .foregroundStyle(AVColor.inkMuted)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    case .data(let classes):
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top),
                                                 count: geometry.size.width >= 700 ? 2 : 1),
                                  alignment: .leading, spacing: 16) {
                            ForEach(classes) { course in courseCard(course) }
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: 960, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(AVColor.background)
            .refreshable { await vm.load() }
            .task { if case .idle = vm.state { await vm.load() } }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "graduationcap.fill").font(.title2).foregroundStyle(AVColor.brandInk)
            Text("Aula Virtual").font(.title3.weight(.bold)).foregroundStyle(AVColor.ink)
            Spacer(minLength: 8)
            if let onAccount {
                Button(action: onAccount) {
                    Image(systemName: "person.crop.circle")
                }
                .font(.title3)
                .foregroundStyle(AVColor.inkMuted)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("Cuenta y privacidad")
                .accessibilityIdentifier("homeAccount")
            }
            Button("Salir", action: onLogout)
                .font(.subheadline.weight(.semibold)).foregroundStyle(AVColor.inkMuted)
                .padding(.horizontal, 16).frame(minHeight: 44)
                .background(AVColor.surface, in: Capsule())
                .overlay(Capsule().stroke(AVColor.cardStroke))
                .accessibilityIdentifier("homeLogout")
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(teacher ? "Docente" : "Estudiante")
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(.white.opacity(0.15), in: Capsule())
                .accessibilityIdentifier("homeRole")
            Text("Mis materias").font(.title.weight(.bold))
            Text(teacher ? "Las materias que impartes y sus sesiones en vivo." : "Tus materias inscritas y sus sesiones en vivo.")
                .font(AVFont.body).foregroundStyle(.white.opacity(0.85))
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading).padding(24)
        .background(LinearGradient(colors: [AVColor.brandNavy, AVColor.brandPrimary],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 16))
    }

    private func courseCard(_ course: ClassCourse) -> some View {
        AppCard {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top) {
                    Text(course.id).font(.footnote.weight(.semibold)).foregroundStyle(AVColor.brandInk)
                    Spacer(minLength: 8)
                    Text(course.isLive ? "● En vivo" : "Sin sesión en vivo")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(course.isLive ? AVColor.liveInk : AVColor.inkMuted)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background((course.isLive ? AVColor.liveGreen : AVColor.inkMuted).opacity(0.1), in: Capsule())
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(course.title).font(.title3.weight(.semibold)).foregroundStyle(AVColor.ink)
                    Text("Periodo \(course.semester)").font(AVFont.caption).foregroundStyle(AVColor.inkMuted)
                }
                if !teacher, let value = vm.progress(for: course) {
                    let progress = min(1, max(0, value))
                    VStack(spacing: 8) {
                        HStack {
                            Text("Tu progreso")
                            Spacer()
                            Text("\(Int(progress * 100))%")
                        }.font(AVFont.caption).foregroundStyle(AVColor.inkMuted)
                        ProgressView(value: progress).tint(AVColor.brandPrimary)
                    }
                }
                if course.isLive {
                    PrimaryButton(teacher ? "Abrir pizarra" : "Unirse") { vm.onStart(course) }
                        .accessibilityIdentifier("join-\(course.id)")
                } else {
                    Text("La pizarra estará disponible cuando haya una sesión en vivo.")
                        .font(AVFont.caption).foregroundStyle(AVColor.inkMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("course-card-\(course.id)")
    }
}

public struct StudentHomeView: View {
    let vm: ClassesViewModel
    public init(vm: ClassesViewModel) { self.vm = vm }
    public var body: some View { ClassesHomeView(vm: vm) }
}

public struct TeacherHomeView: View {
    let vm: ClassesViewModel
    public init(vm: ClassesViewModel) { self.vm = vm }
    public var body: some View { ClassesHomeView(vm: vm) }
}
