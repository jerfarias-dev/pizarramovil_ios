import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import Domain
import DesignSystem
import BoardKit

public struct ClassRoomView: View {
    @ObservedObject var vm: ClassRoomViewModel
    let onExit: () -> Void
    @State private var showExitConfirm = false
    @State private var elapsed: TimeInterval = 0
    @State private var chromeVisible = true
    @State private var chromePinned = false
    @State private var idleTick = 0

    public init(vm: ClassRoomViewModel, onExit: @escaping () -> Void) {
        self.vm = vm; self.onExit = onExit
    }

    public var body: some View {
        ZStack {
            Color.white.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                    .opacity(chromeVisible ? 1 : 0).frame(height: chromeVisible ? nil : 0)
                if vm.isInnovacion {
                    Text("Pizarrón compartido · \(vm.activeWebPage) · Turnos con vencimiento")
                        .font(.caption).foregroundStyle(Color.black).padding(6).frame(maxWidth: .infinity).background(Color.yellow.opacity(0.2))
                }
                boardArea
                callStrip
                    .hiddenIfIntegration(vm.isInnovacion)
                    .opacity(chromeVisible ? 1 : 0).frame(height: chromeVisible ? nil : 0)
                bottomBar
                    .opacity(chromeVisible ? 1 : 0).frame(height: chromeVisible ? nil : 0)
            }
            .overlay(alignment: .bottomTrailing) {
                Button { chromeVisible.toggle(); chromePinned = true; idleTick += 1 } label: {
                    Image(systemName: chromeVisible ? "eye.slash" : "eye")
                        .font(.caption).foregroundStyle(.white)
                        .padding(8).background(AVColor.brandNavy.opacity(0.7), in: Circle())
                        .accessibilityIdentifier("chromeEye")
                }.buttonStyle(.plain).padding(10)
            }
            if vm.showParticipants { participantsSheet }
            overlayPhase
            sessionEndedOverlay
            toastLayer
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in elapsed += 1 }
        .onAppear { if !vm.isInnovacion { vm.startCall() } }
        .onDisappear { vm.closeObserver() }
        .confirmationDialog("¿Salir de la clase?", isPresented: $showExitConfirm) {
            Button("Salir de la clase", role: .destructive) { onExit() }
            Button("Quedarme", role: .cancel) {}
        }
        // F5 inmersivo: el chrome se oculta tras 4 s sin interacción (se revela con el ojo)
        .task(id: idleTick) {
            if CommandLine.arguments.contains("--qa-chrome-always") { return }
            guard !vm.isInnovacion, !chromePinned else { return }
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            #if canImport(UIKit)
            let reduceMotion = UIAccessibility.isReduceMotionEnabled
            #else
            let reduceMotion = false
            #endif
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { chromeVisible = false }
        }
    }

    // MARK: chrome superior (mockup: navy bar con materia + "En vivo" + cronómetro)

    private var topBar: some View {
        HStack(spacing: AVSpacing.m) {
            Image(systemName: "graduationcap.fill").foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 0) {
                Text("Aula Virtual").font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
                Text(vm.isInnovacion ? (vm.iHold ? "Pizarrón — dibujando" : "Pizarrón compartido") : (vm.isTeacher ? "Pizarrón — docente" : "Pizarrón (solo vista)")).font(.headline).foregroundStyle(.white)
            }
            Spacer()
            HStack(spacing: 6) {
                Text("● En vivo").font(AVFont.monoTimer).foregroundStyle(AVColor.liveGreen)
                Text(String(format: "%02d:%02d", Int(elapsed) / 60, Int(elapsed) % 60))
                    .font(AVFont.monoTimer).foregroundStyle(.white)
                    .accessibilityIdentifier("liveTimer")
                Text(vm.phaseChip.label).font(AVFont.caption).foregroundStyle(.white)
                    .accessibilityIdentifier("statusChip")
            }
            Button { vm.showParticipants.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "person.2.fill")
                    Text("\(vm.participants.count)").bold()
                }.foregroundStyle(.white)
            }.buttonStyle(.plain)
            Text("\(Int(elapsed))").frame(width: 0)
            Button { showExitConfirm = true } label: {
                Image(systemName: "person.fill.xmark").foregroundStyle(.white)
            }.buttonStyle(.plain)
            Button("Salir") { showExitConfirm = true }
                .buttonStyle(.bordered).tint(AVColor.leaveRed)
        }
        .padding(.horizontal, AVSpacing.m).padding(.vertical, 10)
        .background(AVColor.brandNavy)
    }

    // MARK: tablero (F2: 3 capas + sampler coalesced UIKit + grabador)

    @State private var showQA = false
    @State private var botCount = 0
    @State private var showTextSheet = false
    @State private var textDraft = ""
    @State private var exportURL: URL?
    @State private var showExport = false

    private var observerBoard: some View {
        GeometryReader { geo in
            LayeredBoardView(store: vm.store, camera: vm.camera, canDraw: false, pencilOnly: false,
                onBegin: { _ in }, onChange: { _, _ in }, onEnd: { _ in },
                lastColor: vm.color, lastWidth: vm.width, cursorLabels: [:], latencyUserId: nil)
                .onAppear { vm.viewSize = geo.size }
                .onChange(of: geo.size) { vm.viewSize = $0 }
        }
    }

    private var boardArea: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                LayeredBoardView(store: vm.store, camera: vm.camera,
                                 canDraw: vm.canDraw,
                                 pencilOnly: false,
                                 onBegin: { p in
                                     idleTick += 1; chromeVisible = true
                                     if vm.tool == .eraser { vm.eraseAt(p) }
                                     else if vm.tool == .text { showTextSheet = true }
                                     else { vm.samplerBegin(p) }
                                 },
                                 onChange: { co, pr in
                                     if vm.tool != .eraser && vm.tool != .text {
                                         vm.samplerChange(coalesced: co, predicted: pr)
                                     }
                                 },
                                 onEnd: { p in
                                     if vm.tool != .eraser && vm.tool != .text { vm.samplerEnd(p) }
                                 },
                                 lastColor: vm.color, lastWidth: vm.width,
                                 cursorLabels: Dictionary(uniqueKeysWithValues:
                                    vm.cursorsVisible.map { ($0, vm.nameFor($0)) }),
                                 latencyUserId: BoardLatency.enabled ? vm.meId : nil)
                    .onAppear { vm.viewSize = geo.size }
                    .onChange(of: geo.size) { vm.viewSize = $0 }

                // sidebar flotante delgada (plan §5.3)
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: AVSpacing.xs) {
                        toolButton("scribble", "pen")
                        toolButton("eraser", "eraser")
                        if !vm.isInnovacion { toolButton("textformat", "text") }
                        toolButton("rectangle", "rect")
                        toolButton("circle", "circle")
                        toolButton("line.diagonal", "line")
                        Divider()
                        toolButton("arrow.uturn.backward", "undo")
                        Divider()
                        Image(systemName: "square.and.arrow.up").frame(width: 34, height: 34)
                            .foregroundStyle(AVColor.inkMuted)
                            .onTapGesture { exportURL = vm.exportRecording(); showExport = true }
                    }
                    .frame(width: 34)
                    .padding(8)
                }
                .frame(width: 50)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: AVRadius.control))
                .overlay(RoundedRectangle(cornerRadius: AVRadius.control).stroke(AVColor.cardStroke))
                .padding(.leading, AVSpacing.s)

                VStack {
                    Spacer()
                    HStack(spacing: 8) {
                        colorSwatches
                        if vm.isInnovacion {
                            ForEach([2.56, 5.12, 10.24], id: \.self) { width in
                                Button("\(Int((width / 1.28).rounded()))") { vm.width = width }.buttonStyle(.bordered)
                            }
                        } else { Slider(value: $vm.width, in: 2...14).frame(width: 120) }
                    }
                    .padding(10).background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 8)
                }
                .frame(maxWidth: .infinity)
            }
            .sheet(isPresented: $showTextSheet) {
                VStack(spacing: 12) {
                    Text("Añadir texto").font(.headline)
                    TextField("Escribe…", text: $textDraft)
                        .textFieldStyle(.roundedBorder).padding(.horizontal)
                    HStack {
                        Button("Cancelar", role: .cancel) { showTextSheet = false }
                        Button("Insertar") {
                            vm.commitText(textDraft); textDraft = ""; showTextSheet = false
                        }.fontWeight(.semibold)
                    }
                }.padding().frame(height: 160)
            }
            .sheet(isPresented: $showExport) {
                VStack(spacing: 12) {
                    Text("Grabación de sesión exportada").font(.headline)
                    if let u = exportURL {
                        Text(u.lastPathComponent).font(.caption).foregroundStyle(AVColor.inkMuted)
                        ShareLink(item: u) { Label("Compartir fixture", systemImage: "square.and.arrow.up") }
                    }
                    Button("Cerrar") { showExport = false }
                }.padding().frame(height: 150)
            }
        }
    }

    private let colorChoices = ["#FF111827", "#FF6D28D9", "#FF2563EB", "#FFDC2626"]
    private var colorSwatches: some View {
        ForEach(vm.isInnovacion ? ["#FF0F172A", "#FF2563EB", "#FFDC2626", "#FF16A34A", "#FFF59E0B"] : colorChoices, id: \.self) { c in swatch(c) }
    }
    private func swatch(_ c: String) -> some View {
        let selected = vm.color == c
        return Circle()
            .fill(AVColor.color(c))
            .frame(width: 22, height: 22)
            .overlay(Circle().stroke(selected ? AVColor.brandNavy : Color.clear, lineWidth: 2))
            .onTapGesture { vm.color = c }
    }
    private func toolButton(_ icon: String, _ key: String) -> some View {
        Button {
            switch key {
            case "undo": vm.undo()
            default: vm.tool = ToolType(rawValue: key) ?? .pen
            }
        } label: {
            Image(systemName: icon)
                .frame(width: 34, height: 34)
                .foregroundStyle(toolKey(key) ? AVColor.brandPrimary : AVColor.inkMuted)
                .background(toolKey(key) ? AVColor.brandPrimary.opacity(0.12) : .clear,
                             in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain).accessibilityLabel(key == "undo" ? "Deshacer" : "Herramienta \(key)")
    }
    private func toolKey(_ key: String) -> Bool { vm.tool.rawValue == key }

    // MARK: barra inferior (páginas + lápiz FAB + zoom)

    /// F4: barra de llamada (spotlight docente + tira de tiles + mic/cam) — MockCallEngine.
    private var callStrip: some View {
        HStack(spacing: AVSpacing.s) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(vm.callTiles.prefix(6)) { tile in
                        VStack(spacing: 2) {
                            ZStack(alignment: .bottomTrailing) {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(LinearGradient(colors: [AVColor.brandNavySoft, AVColor.brandPrimary.opacity(0.5)],
                                                         startPoint: .top, endPoint: .bottom))
                                    .frame(width: 72, height: 44)
                                Text(tile.avatar)
                                    .font(.footnote.weight(.bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 72, height: 44)
                                Image(systemName: tile.micOn ? "mic.fill" : "mic.slash.fill")
                                    .font(.caption2)
                                    .foregroundStyle(tile.micOn ? .white : AVColor.leaveRed)
                                    .padding(3)
                                    .background(.black.opacity(0.4), in: Circle())
                                    .padding(2)
                            }
                            Text(tile.name.split(separator: " ").first.map(String.init) ?? tile.name)
                                .font(.caption2).lineLimit(1)
                        }
                    }
                    if vm.callTiles.count > 6 {
                        Text("+\(vm.callTiles.count - 6)").font(.caption)
                            .foregroundStyle(AVColor.inkMuted)
                    }
                }.padding(.horizontal, 6)
            }
            Button { vm.toggleMic() } label: {
                Image(systemName: vm.micOn ? "mic.fill" : "mic.slash.fill")
                    .frame(width: 34, height: 34)
                    .background(vm.micOn ? AVColor.brandPrimary.opacity(0.15) : AVColor.leaveRed.opacity(0.15),
                                in: Circle())
            }.buttonStyle(.plain)
            Button { vm.toggleCam() } label: {
                Image(systemName: vm.camOn ? "video.fill" : "video.slash.fill")
                    .frame(width: 34, height: 34)
                    .background(vm.camOn ? AVColor.brandPrimary.opacity(0.15) : AVColor.leaveRed.opacity(0.15),
                                in: Circle())
            }.buttonStyle(.plain)
            .overlay(alignment: .top) {
                if let t = vm.teacherWriting {
                    Text(t).font(.caption2).foregroundStyle(.white)
                        .padding(4).background(AVColor.brandPrimary, in: Capsule())
                        .offset(y: -18)
                }
            }
        }
        .padding(.horizontal, AVSpacing.m).padding(.vertical, 6)
        .background(AVColor.brandNavy.opacity(0.06))
    }

    private var bottomBar: some View {
        HStack(spacing: AVSpacing.m) {
            Button { idleTick += 1; chromeVisible = true; vm.simulateDrop() } label: { Image(systemName: "cable.connector.horizontal") }
                .help("QA: cortar red").buttonStyle(.plain).foregroundStyle(AVColor.inkMuted)
                .accessibilityIdentifier("qaDrop")
            if !vm.isInnovacion { HStack(spacing: 6) {
                Button { if vm.store.scene.current > 1 { vm.gotoPage(vm.store.scene.current - 1) } }
                    label: { Image(systemName: "chevron.left") }
                Text("\(vm.store.scene.current) / \(vm.store.scene.pages.count)")
                    .font(AVFont.caption).monospacedDigit()
                Button { if vm.store.scene.current < vm.store.scene.pages.count { vm.gotoPage(vm.store.scene.current + 1) } }
                    label: { Image(systemName: "chevron.right") }
                if vm.isTeacher {
                    Button { vm.addPage() } label: { Image(systemName: "plus") }
                }
            }.buttonStyle(.bordered) }
            Spacer()
            if vm.isTeacher {
                Button { idleTick += 1; vm.endSession() } label: {
                    Image(systemName: "stop.fill").foregroundStyle(AVColor.leaveRed)
                }.buttonStyle(.plain).accessibilityLabel("Finalizar clase").accessibilityIdentifier("qaEnd")
            }
            pencilButton
            Spacer()
            HStack {
                Button { vm.camera.zoom(by: 0.9) } label: { Image(systemName: "minus.magnifyingglass") }
                Text("\(Int(vm.camera.totalScale * 100))%").font(AVFont.caption).monospacedDigit()
                Button { vm.camera.zoom(by: 1.1) } label: { Image(systemName: "plus.magnifyingglass") }
            }.buttonStyle(.plain).foregroundStyle(AVColor.ink)
            Button { vm.toggleHand() } label: {
                Label("Mano", systemImage: "hand.raised.fill")
                    .foregroundStyle(myHand ? .white : AVColor.brandNavy)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(myHand ? AVColor.warnAmber : AVColor.background, in: Capsule())
            }.buttonStyle(.plain)
            Button { idleTick += 1; chromeVisible = true; vm.simulateRestore() } label: { Image(systemName: "arrow.clockwise") }
                .help("QA: restaurar red").buttonStyle(.plain).foregroundStyle(AVColor.inkMuted)
                .accessibilityIdentifier("qaRestore")
            Button { showQA = true } label: { Image(systemName: "number") }
                .help("QA: sala simulada (bots)").buttonStyle(.plain).foregroundStyle(AVColor.inkMuted)
            Button("Salir", role: .destructive) { showExitConfirm = true }
                .buttonStyle(.borderedProminent).tint(AVColor.leaveRed)
        }
        .padding(.horizontal, AVSpacing.m).padding(.vertical, 10)
        .background(AVColor.surface)
        .overlay(Rectangle().fill(AVColor.cardStroke).frame(height: 0.5), alignment: .top)

        .sheet(isPresented: $showQA) {
            VStack(alignment: .leading, spacing: AVSpacing.m) {
                Text("Sala simulada (F3)").font(.headline)
                Stepper("Bots dibujando: \(botCount)", value: $botCount, in: 0...5)
                PrimaryButton("Aplicar") {
                    Task { await vm.setBots(count: botCount) }
                    showQA = false
                }
                HStack {
                    Text("Red:").font(AVFont.caption)
                    ForEach(ClassRoomViewModel.DropProfile.allCases, id: \.self) { p in
                        Button(p.rawValue) { vm.dropProfile(p) }.buttonStyle(.bordered).controlSize(.small)
                    }
                }
                Text("Los bots toman/soltan el lápiz y garabatean en la página 1. Con 0 bots el lápiz queda libre para ti.").font(AVFont.caption).foregroundStyle(AVColor.inkMuted)
            }.padding(AVSpacing.l).frame(height: 220)
        }
    }
    private var myHand: Bool {
        vm.participants.first { $0.userId == vm.meId }?.handRaised ?? false
    }

    private var pencilButton: some View {
        Button {
            idleTick += 1
            vm.iHold ? vm.releasePencil() : vm.takePencil()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: vm.iHold ? "pencil.slash" : "pencil.circle.fill")
                Text(vm.iHold ? "Soltar lápiz" : vm.requestsPencil ? (vm.pencilRequestPending ? "Solicitud enviada" : "Solicitar lápiz") :
                     (vm.pencil.holderId == nil ? "Tomar lápiz" : "Lápiz: \(vm.holderName)"))
                    .fontWeight(.semibold)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(vm.iHold ? AVColor.brandPrimary :
                        (vm.pencil.holderId == nil ? AVColor.liveGreen : AVColor.inkMuted),
                        in: Capsule())
        }.buttonStyle(.plain).accessibilityIdentifier("pencilButton")
        .disabled(vm.requestsPencil && vm.pencilRequestPending && !vm.iHold)
    }

    // MARK: sheets y overlays

    private var participantsSheet: some View {
        ZStack(alignment: .bottomTrailing) {
            Color.black.opacity(0.3).ignoresSafeArea().onTapGesture { vm.showParticipants = false }
            VStack(alignment: .leading, spacing: AVSpacing.s) {
                HStack {
                    Text("Participantes (\(vm.participants.count))").font(.headline)
                    Spacer()
                    Button { vm.showParticipants = false } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(AVColor.inkMuted)
                }
                ForEach(vm.participants, id: \.userId) { p in
                    HStack {
                        AvatarCircle(initials: initial(vm.usersById[p.userId]?.avatar ?? "??"),
                                     colorARGB: vm.usersById[p.userId]?.colorARGB ?? "#FF6D28D9", size: 32)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(vm.usersById[p.userId]?.name ?? p.userId).font(.subheadline)
                            if let since = p.reconnectingSinceMs, since > 0 {
                                Text("🔄 reconectando…").font(.caption2).foregroundStyle(AVColor.warnAmber)
                            }
                        }
                        Spacer()
                        Image(systemName: p.micOn ? "mic.fill" : "mic.slash.fill")
                            .foregroundStyle(p.micOn ? AVColor.ink : AVColor.inkMuted)
                        if p.handRaised { Image(systemName: "hand.raised.fill").foregroundStyle(AVColor.warnAmber) }
                        if vm.isTeacher && (vm.isInnovacion || !vm.iHold) && p.userId != vm.meId {
                            Button(vm.isInnovacion && vm.pencil.holderId == p.userId ? "Retirar lápiz" : "Dar lápiz") {
                                if vm.isInnovacion && vm.pencil.holderId == p.userId { vm.revokePencil(p.userId) }
                                else { vm.grantPencil(to: p.userId) }
                            }
                                .buttonStyle(.bordered).controlSize(.mini)
                        }
                    }
                }
            }
            .padding(AVSpacing.m)
            .frame(width: 320)
            .background(AVColor.surface, in: RoundedRectangle(cornerRadius: AVRadius.card))
            .shadow(radius: 20)
            .padding(AVSpacing.m)
        }
    }
    private func initial(_ s: String) -> String { String(s.prefix(2)) }
    private var overlayPhase: some View {
        Group {
            switch vm.phase {
            case .syncing:
                VStack(spacing: 12) { ProgressView(); Text("Sincronizando escena…").foregroundStyle(.white) }
                    .padding(24).background(AVColor.brandNavy.opacity(0.9), in: RoundedRectangle(cornerRadius: AVRadius.card))
            case .expelled(let reason):
                VStack(spacing: 16) {
                    Image(systemName: "wifi.slash").font(.largeTitle).foregroundStyle(AVColor.leaveRed)
                    Text(reason).font(.title3.bold())
                    Text("Tus trazos siguen guardados aquí en el dispositivo.")
                        .font(AVFont.caption).foregroundStyle(AVColor.inkMuted)
                    PrimaryButton("Reintentar reconexión") { vm.simulateRestore() }
                        .frame(width: 260)
                    Button("Salir", role: .destructive) { onExit() }.buttonStyle(.bordered)
                }
                .padding(32).background(AVColor.surface, in: RoundedRectangle(cornerRadius: 24))
                .shadow(radius: 30)
            default:
                EmptyView()
            }
        }
    }

    @ViewBuilder private var sessionEndedOverlay: some View {
        if vm.sessionStatus == .ended {
            VStack(spacing: 16) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.largeTitle).foregroundStyle(AVColor.liveGreen)
                Text("La clase ha finalizado").font(AVFont.title(22))
                Text("El docente cerró la sesión. Gracias por participar.").font(AVFont.caption)
                    .foregroundStyle(AVColor.inkMuted)
                PrimaryButton("Salir") { onExit() }.frame(width: 220)
            }
            .padding(32).background(AVColor.surface, in: RoundedRectangle(cornerRadius: 24))
            .shadow(radius: 30)
        } else if vm.sessionStatus == .paused {
            VStack {
                Text("⏸ Clase pausada — esperando al docente")
                    .font(AVFont.caption).foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(AVColor.warnAmber.opacity(0.95), in: Capsule())
                    .padding(.top, 70)
                Spacer()
            }
        }
    }

    @ViewBuilder private var toastLayer: some View {
        if let t = vm.toast {
            VStack {
                Text(t).font(AVFont.caption).foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(AVColor.brandNavy.opacity(0.92), in: Capsule())
                    .padding(.top, 60)
                    .transition(.move(edge: .top).combined(with: .opacity))
                Spacer()
            }
            .task {
                try? await Task.sleep(for: .seconds(2.5))
                vm.toast = nil
            }
        }
    }
}



private extension View {
    @ViewBuilder func hiddenIfIntegration(_ hidden: Bool) -> some View {
        if hidden { self.hidden().frame(height: 0).clipped() } else { self }
    }
}
