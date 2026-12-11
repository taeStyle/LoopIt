import SwiftUI

@MainActor final class Model: ObservableObject {
    enum Phase: Equatable { case idle, countdown(Int, String), recording(Date), playing(UUID, Int) }

    @Published var phase = Phase.idle { didSet { badge() } }
    @Published var recordings: [Recording] = []
    @Published var selected: UUID?
    @Published var message = ""
    @Published var trusted = AXIsProcessTrusted()
    @AppStorage("count") var count = 0
    @AppStorage("gap") var gap = 1.0
    @AppStorage("limit") var limit = 30
    @AppStorage("stopOnInput") var stopOnInput = true

    private let store = Store.standard, hotkeys = Hotkeys(), keyMouse = KeyMouseRecorder(), watch = UserWatch()
    private var player: Player?, timer: Timer?, activity: NSObjectProtocol?, hotkeysOn = false

    init() {
        recordings = store.load()
        selected = recordings.first?.id
        // 다른 앱으로 넘어가도 멈추지 않는다. 기록 안에서 다른 앱을 눌러 오가는 경우가 있어서다.
        // 사람이 직접 앱을 바꾸려고 키보드나 마우스를 쓰면 "직접 입력하면 멈추기"가 멈춰 준다.
        // 재생 중에 앱을 끄면 눌린 키를 떼고 나서 끝낸다
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let p = self?.player { p.cancel(); Thread.sleep(forTimeInterval: 0.15) } }
        }
        startHotkeys()
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.startHotkeys() } }
    }

    var current: Recording? { recordings.first { $0.id == selected } }

    private func startHotkeys() {
        let ok = AXIsProcessTrusted()
        if ok != trusted { trusted = ok }
        guard ok, !hotkeysOn else { return }
        hotkeysOn = hotkeys.start { [weak self] key in MainActor.assumeIsolated { self?.pressed(key) } }
    }

    private func pressed(_ key: Int64) {
        if key == recordKey { toggleRecord(wait: 0) } else { togglePlay(wait: 0) }
    }

    func askPermission() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    // MARK: 기록

    func toggleRecord(wait: Int) {
        switch phase {
        case .recording: finishRecording()
        case .idle: countdown(wait, T("기록", "Recording")) { self.beginRecording() }
        case .countdown: cancelCountdown()
        case .playing: break
        }
    }

    private func beginRecording() {
        guard keyMouse.start() else { message = T("손쉬운 사용 권한이 필요합니다.", "Accessibility permission is needed."); return }
        stayAwake()
        message = ""
        phase = .recording(Date())
        NSSound(named: "Tink")?.play()
    }

    private func finishRecording() {
        let (steps, duration) = keyMouse.stop()
        phase = .idle
        rest()
        NSSound(named: "Pop")?.play()
        guard !steps.isEmpty else { message = T("입력이 없어서 저장하지 않았습니다.", "Nothing was typed or clicked, so nothing was saved."); return }
        let f = DateFormatter(); f.locale = Locale(identifier: Lang.korean ? "ko_KR" : "en_US"); f.dateFormat = T("M월 d일 HH:mm:ss", "MMM d, HH:mm:ss")
        let r = Recording(name: f.string(from: Date()), duration: duration, steps: steps)
        do { try store.save(r); recordings.insert(r, at: 0); selected = r.id } catch { message = T("저장하지 못했습니다: \(error.localizedDescription)", "Couldn't save: \(error.localizedDescription)") }
    }

    // MARK: 재생

    func togglePlay(wait: Int) {
        switch phase {
        case .playing: stopPlaying("")
        case .countdown: cancelCountdown()
        case .recording: break
        case .idle:
            guard let r = current else { message = T("재생할 기록을 먼저 고르세요.", "Pick a recording to play first."); return }
            guard trusted else { message = T("손쉬운 사용 권한이 필요합니다.", "Accessibility permission is needed."); return }
            countdown(wait, T("재생", "Playback")) { self.beginPlaying(r) }
        }
    }

    private func stopPlaying(_ why: String) {
        guard case .playing = phase else { return }
        if !why.isEmpty { message = why }
        player?.cancel()
    }

    private func beginPlaying(_ r: Recording) {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        guard front != ProcessInfo.processInfo.processIdentifier else {
            message = T("반복할 앱을 앞에 둔 상태에서 시작하세요.", "Bring the app you want to repeat to the front, then start.")
            return
        }
        stayAwake()
        message = ""
        phase = .playing(r.id, 1)
        NSSound(named: "Tink")?.play()
        if stopOnInput { _ = watch.start { [weak self] in MainActor.assumeIsolated { self?.stopPlaying(T("직접 입력이 있어서 재생을 멈췄습니다.", "Stopped because you used the keyboard or mouse.")) } } }
        let p = Player(); player = p
        p.play(r, PlayOptions(count: count, gap: gap, limit: Double(limit) * 60), onLoop: { n in
            MainActor.assumeIsolated { if case .playing = self.phase { self.phase = .playing(r.id, n) } }
        }, onEnd: {
            MainActor.assumeIsolated {
                self.watch.stop()
                if case .playing(_, let n) = self.phase, self.message.isEmpty { self.message = T("재생을 마쳤습니다 (\(n)번째).", "Playback finished (run \(n)).") }
                self.phase = .idle; self.player = nil
                self.rest()
                NSSound(named: "Pop")?.play()
            }
        })
    }

    // MARK: 목록

    func rename(_ r: Recording, _ name: String) {
        guard let i = recordings.firstIndex(where: { $0.id == r.id }), !name.isEmpty, recordings[i].name != name else { return }
        recordings[i].name = name
        do { try store.save(recordings[i]) } catch { message = T("이름을 저장하지 못했습니다: \(error.localizedDescription)", "Couldn't save the name: \(error.localizedDescription)") }
    }
    func trash(_ r: Recording) {
        do { try store.trash(r); recordings.removeAll { $0.id == r.id }; if selected == r.id { selected = recordings.first?.id } }
        catch { message = T("지우지 못했습니다: \(error.localizedDescription)", "Couldn't delete: \(error.localizedDescription)") }
    }

    // MARK: 그 밖

    private func countdown(_ n: Int, _ what: String, then go: @escaping () -> Void) {
        guard n > 0 else { phase = .idle; go(); return }
        phase = .countdown(n, what)
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { _ in MainActor.assumeIsolated { self.countdown(n - 1, what, then: go) } }
    }
    private func cancelCountdown() { timer?.invalidate(); phase = .idle }

    /// 기록이나 재생 중인 것을 Dock 아이콘에도 표시해서, 다른 앱을 보고 있어도 알 수 있게 한다
    private func badge() {
        switch phase {
        case .recording: NSApp?.dockTile.badgeLabel = "REC"
        case .playing: NSApp?.dockTile.badgeLabel = "▶"
        default: NSApp?.dockTile.badgeLabel = nil
        }
    }

    /// 뒤에 있는 앱을 느리게 만드는 기능과 화면 잠자기를 막는다
    private func stayAwake() {
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical, .idleDisplaySleepDisabled], reason: T("입력 기록과 재생", "Recording and playing input"))
    }
    private func rest() { activity.map(ProcessInfo.processInfo.endActivity); activity = nil }
}

struct ContentView: View {
    @ObservedObject var m: Model
    private var idle: Bool { m.phase == .idle }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !m.trusted {
                HStack {
                    Label(T("입력을 기록하고 재생하려면 손쉬운 사용 권한이 필요합니다.", "LoopIt needs Accessibility permission to record and play input."), systemImage: "lock.fill")
                    Spacer()
                    Button(T("권한 켜기", "Turn On")) { m.askPermission() }
                }.padding(10).background(.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
            }
            HStack(spacing: 10) {
                Button { m.toggleRecord(wait: 3) } label: { Label(recordTitle, systemImage: isRecording ? "stop.fill" : "record.circle").frame(maxWidth: .infinity) }
                    .tint(.red).disabled(isPlaying)
                Button { m.togglePlay(wait: 3) } label: { Label(playTitle, systemImage: isPlaying ? "stop.fill" : "play.fill").frame(maxWidth: .infinity) }
                    .disabled(isRecording || (idle && m.current == nil))
            }.controlSize(.large).buttonStyle(.borderedProminent)
            status
            List(selection: $m.selected) {
                ForEach(m.recordings) { r in Row(r: r, m: m).tag(r.id) }
            }.frame(minHeight: 130).disabled(!idle)
                .overlay { if m.recordings.isEmpty { Text(T("아직 기록이 없습니다", "No recordings yet")).foregroundStyle(.secondary) } }
            options
            Text(T("기록은 이 Mac 안에만 저장되고 인터넷으로 보내지 않습니다. 비밀번호 칸에 친 글자는 macOS가 막아서 기록되지 않습니다.", "Recordings stay on this Mac and are never sent anywhere. macOS blocks what you type into password fields, so it isn't recorded."))
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(16).frame(minWidth: 440, minHeight: 460)
    }

    private var isRecording: Bool { if case .recording = m.phase { return true }; return false }
    private var isPlaying: Bool { if case .playing = m.phase { return true }; return false }
    private var recordTitle: String { isRecording ? T("기록 끝내기 (F8)", "Stop Recording (F8)") : T("기록 (F8)", "Record (F8)") }
    private var playTitle: String { isPlaying ? T("멈추기 (F9)", "Stop (F9)") : T("재생 (F9)", "Play (F9)") }

    @ViewBuilder private var status: some View {
        switch m.phase {
        case .idle: Text(!m.message.isEmpty ? m.message : T("반복할 앱을 앞에 두고 F8로 기록, F9로 재생하세요. 맥북 키보드에서는 fn과 함께 누릅니다.", "Bring the app to repeat to the front, then press F8 to record and F9 to play. On a MacBook keyboard, hold fn too.")).foregroundStyle(.secondary)
        case .countdown(let n, let what): Text(T("\(n)초 뒤 \(what) 시작. 반복할 앱으로 넘어가세요.", "\(what) starts in \(n)s. Switch to the app to repeat.")).bold()
        case .recording(let since): HStack { Text(T("기록 중", "Recording")).bold().foregroundStyle(.red); Text(since, style: .timer).monospacedDigit() }
        case .playing(_, let n): Text(T("재생 중: \(n)번째", "Playing: run \(n)") + (m.count > 0 ? T(" / \(m.count)번", " of \(m.count)") : "") + (m.stopOnInput ? T(" · 키보드나 마우스를 건드리면 멈춥니다", " · touching the keyboard or mouse stops it") : "")).bold()
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 10) {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
            GridRow { Text(T("반복 횟수", "Repeat")); number($m.count, 0...9999); Text(m.count == 0 ? T("멈출 때까지", "until stopped") : T("번", "times")) }
            GridRow { Text(T("반복 사이 쉬기", "Pause between runs")); HStack(spacing: 4) { TextField("", value: $m.gap, format: .number).frame(width: 64); Stepper("", value: $m.gap, in: 0...600, step: 0.5).labelsHidden() }; Text(T("초", "sec")) }
            GridRow { Text(T("전체 시간 제한", "Time limit")); number($m.limit, 0...1440); Text(m.limit == 0 ? T("없음", "none") : T("분", "min")) }
        }
        // 그리드 밖에 두어야 긴 영어 문구가 위 칸들의 폭을 넓히지 않는다
        Toggle(T("직접 입력하면 멈추기", "Stop when I touch the keyboard or mouse"), isOn: $m.stopOnInput)
        }.disabled(!idle)
    }
    private func number(_ v: Binding<Int>, _ range: ClosedRange<Int>) -> some View {
        HStack(spacing: 4) { TextField("", value: v, format: .number).frame(width: 64); Stepper("", value: v, in: range).labelsHidden() }
    }
}

struct Row: View {
    let r: Recording
    let m: Model
    @State private var name = ""
    var body: some View {
        HStack {
            TextField(T("이름", "Name"), text: $name).textFieldStyle(.plain).onSubmit { m.rename(r, name) }
            Spacer()
            Text(String(format: "%d:%04.1f", Int(r.duration) / 60, r.duration.truncatingRemainder(dividingBy: 60))).monospacedDigit().foregroundStyle(.secondary)
            Button { m.trash(r) } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help(T("휴지통으로 옮기기", "Move to Trash"))
        }.onAppear { name = r.name }
    }
}

#if !SNAPSHOT
@main struct MainApp: App {
    @StateObject private var model = Model()
    @AppStorage(Lang.key) private var language = Lang.auto.rawValue
    init() { Updates.start() }
    var body: some Scene {
        Window(appName, id: "main") { ContentView(m: model).id(language) }.defaultSize(width: 480, height: 580)
            .commands { CommandGroup(after: .appInfo) { Button(Updates.title) { Updates.check() } } }
        Settings { LanguageSettings().id(language) }
    }
}
#endif

/// 설정 창(⌘,)에서 화면 언어를 고른다. 고르면 창이 바로 그 언어로 바뀐다.
struct LanguageSettings: View {
    @AppStorage(Lang.key) private var language = Lang.auto.rawValue
    var body: some View {
        Form {
            Picker(T("언어", "Language"), selection: Binding(get: { Lang(rawValue: language) ?? .auto }, set: { Lang.choice = $0; language = $0.rawValue })) {
                ForEach(Lang.allCases) { Text($0.name).tag($0) }
            }
            Text(T("메뉴 막대의 메뉴는 앱을 다시 열면 바뀝니다.", "Menu bar menus change the next time you open the app.")).font(.callout).foregroundStyle(.secondary)
        }
        .padding(20).frame(width: 380)
    }
}
