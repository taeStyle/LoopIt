// 입력을 기록하고 다시 보내는 부분. 화면 코드는 App.swift 에 있다.
import AppKit

/// 앱 이름. 기록을 저장하는 폴더 이름으로도 쓴다.
let appName = "LoopIt"

/// 키보드나 마우스 이벤트 하나
struct InputEvent: Codable, Equatable {
    var type: UInt32
    var key: Int64 = 0
    var flags: UInt64 = 0
    var dx: Int64 = 0, dy: Int64 = 0
    var x = 0.0, y = 0.0
    var button: Int64 = 0, clicks: Int64 = 0
}

struct Step: Codable, Equatable {
    var t: Double
    var event: InputEvent
}

struct Recording: Codable, Identifiable {
    var id = UUID()
    var name: String
    var date = Date()
    var duration: Double
    var steps: [Step]
}

func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

// MARK: 저장

struct Store {
    var dir: URL
    static let standard = Store(dir: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(appName))

    private func url(_ id: UUID) -> URL { dir.appendingPathComponent("\(id.uuidString).plist") }

    func save(_ r: Recording) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let e = PropertyListEncoder(); e.outputFormat = .binary
        try e.encode(r).write(to: url(r.id), options: .atomic)
    }
    func load() -> [Recording] {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "plist" }
            .compactMap { try? PropertyListDecoder().decode(Recording.self, from: Data(contentsOf: $0)) }
            .sorted { $0.date > $1.date }
    }
    func trash(_ r: Recording) throws { try FileManager.default.trashItem(at: url(r.id), resultingItemURL: nil) }
}

// MARK: 이벤트 엿듣기

/// 화면이 바빠도 입력이 밀리지 않도록 따로 도는 스레드
final class InputThread: Thread {
    static let shared: InputThread = { let t = InputThread(); t.qualityOfService = .userInteractive; t.start(); t.ready.wait(); return t }()
    private let ready = DispatchSemaphore(value: 0)
    private(set) var loop: CFRunLoop!
    override func main() {
        loop = CFRunLoopGetCurrent()
        RunLoop.current.add(Port(), forMode: .common)
        ready.signal()
        while true { CFRunLoopRun() }
    }
}

final class Tap {
    typealias Handler = (CGEventType, CGEvent) -> Bool   // false 를 돌려주면 다른 앱에 전달하지 않는다
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private let handler: Handler
    init(_ handler: @escaping Handler) { self.handler = handler }

    func start(_ types: [CGEventType], listenOnly: Bool) -> Bool {
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: listenOnly ? .listenOnly : .defaultTap,
                                 eventsOfInterest: mask, callback: { _, type, event, me in
            let tap = Unmanaged<Tap>.fromOpaque(me!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let p = tap.port { CGEvent.tapEnable(tap: p, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            return tap.handler(type, event) ? Unmanaged.passUnretained(event) : nil
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let port else { return false }
        source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(InputThread.shared.loop, source, .commonModes)
        return true
    }

    /// 입력 스레드에서 정리해서, 처리 중인 이벤트가 끝난 뒤에 돌아온다
    func stop() {
        guard let port else { return }
        let done = DispatchSemaphore(value: 0)
        CFRunLoopPerformBlock(InputThread.shared.loop, CFRunLoopMode.commonModes.rawValue) { [self] in
            CGEvent.tapEnable(tap: port, enable: false)
            CFRunLoopRemoveSource(InputThread.shared.loop, source, .commonModes)
            CFMachPortInvalidate(port)
            done.signal()
        }
        CFRunLoopWakeUp(InputThread.shared.loop)
        done.wait()
        self.port = nil
    }
}

// MARK: 단축키

let recordKey: Int64 = 100, playKey: Int64 = 101   // F8, F9
/// 이 앱이 보낸 입력이라는 표시. 다시 기록하거나 단축키로 받아들이지 않으려고 붙인다.
let ownMark: Int64 = 0x4147_4E31

final class Hotkeys {
    private var tap: Tap?
    func start(_ pressed: @escaping (Int64) -> Void) -> Bool {
        let t = Tap { type, e in
            let key = e.getIntegerValueField(.keyboardEventKeycode)
            guard key == recordKey || key == playKey, e.getIntegerValueField(.eventSourceUserData) != ownMark else { return true }
            if type == .keyDown, e.getIntegerValueField(.keyboardEventAutorepeat) == 0 { DispatchQueue.main.async { pressed(key) } }
            return false
        }
        guard t.start([.keyDown, .keyUp], listenOnly: false) else { return false }
        tap = t
        return true
    }
}

// MARK: 기록

final class KeyMouseRecorder {
    private let lock = NSLock()
    private var steps: [Step] = [], began = 0.0
    private var tap: Tap?
    private let includeOwn: Bool
    /// includeOwn: 테스트에서 이 앱이 보낸 입력까지 받을 때만 켠다
    init(includeOwn: Bool = false) { self.includeOwn = includeOwn }

    static let moves: Set<UInt32> = [CGEventType.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged].reduce(into: []) { $0.insert($1.rawValue) }

    func start() -> Bool {
        steps = []
        let t = Tap { [unowned self] type, e in add(type, e); return true }
        guard t.start([.keyDown, .keyUp, .flagsChanged, .scrollWheel, .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
                       .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged], listenOnly: true) else { return false }
        tap = t
        lock.lock(); steps = []; began = now(); lock.unlock()   // 감지를 켜는 데 걸린 시간은 빼고 잰다
        return true
    }

    private func add(_ type: CGEventType, _ e: CGEvent) {
        if !includeOwn, e.getIntegerValueField(.eventSourceUserData) == ownMark { return }
        let time = now()
        var v = InputEvent(type: type.rawValue, flags: e.flags.rawValue)
        switch type {
        case .keyDown, .keyUp, .flagsChanged:
            v.key = e.getIntegerValueField(.keyboardEventKeycode)
            if v.key == recordKey || v.key == playKey || e.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return }
        case .scrollWheel:
            v.dy = e.getIntegerValueField(.scrollWheelEventDeltaAxis1); v.dx = e.getIntegerValueField(.scrollWheelEventDeltaAxis2)
            if v.dx == 0 && v.dy == 0 { return }
        default:
            v.dx = e.getIntegerValueField(.mouseEventDeltaX); v.dy = e.getIntegerValueField(.mouseEventDeltaY)
            v.x = e.location.x; v.y = e.location.y
            v.button = e.getIntegerValueField(.mouseEventButtonNumber); v.clicks = e.getIntegerValueField(.mouseEventClickState)
        }
        lock.lock(); defer { lock.unlock() }
        let t = time - began
        if began == 0 || t < 0 { return }
        // 마우스는 초당 1000번까지 오므로 4ms 안의 이동은 하나로 합친다
        if Self.moves.contains(v.type), let last = steps.last, last.event.type == v.type, t - last.t < 0.004 {
            var old = last.event
            old.dx += v.dx; old.dy += v.dy; old.x = v.x; old.y = v.y
            steps[steps.count - 1].event = old
        } else { steps.append(Step(t: t, event: v)) }
    }

    func stop() -> (steps: [Step], duration: Double) {
        tap?.stop(); tap = nil
        return (steps, now() - began)
    }
}

// MARK: 재생

struct PlayOptions {
    var count = 1          // 0 이면 멈출 때까지
    var gap = 0.0          // 반복 사이에 쉬는 초
    var limit = 0.0        // 전체 시간 제한(초), 0 이면 없음
}

final class Player {
    /// 왼쪽과 오른쪽 조합키가 눌려 있는지 나타내는 비트
    static let modifierBits: [Int64: UInt64] = [59: 0x1, 56: 0x2, 60: 0x4, 55: 0x8, 54: 0x10, 58: 0x20, 61: 0x40, 62: 0x2000]

    private let lock = NSLock()
    private var cancelled = false
    private let src: CGEventSource? = {
        let s = CGEventSource(stateID: .hidSystemState)
        s?.localEventsSuppressionInterval = 0   // 재생 중에도 사용자의 키보드가 막히지 않게 한다
        return s
    }()
    private var keys: Set<Int64> = [], buttons: [Int64: InputEvent] = [:]

    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    private var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    /// onLoop 와 onEnd 는 메인 스레드에서 불린다
    func play(_ r: Recording, _ o: PlayOptions, onLoop: @escaping (Int) -> Void, onEnd: @escaping () -> Void) {
        let t = Thread { [self] in
            makeRealtime()
            // 처음 만들고 보내는 이벤트는 수십 ms 늦으므로, 시간을 재기 전에 빈 이벤트로 준비시킨다
            _ = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true)
            CGEvent(source: src)?.post(tap: .cghidEventTap)
            let end = o.limit > 0 ? now() + o.limit : .infinity
            var start = now(), n = 0
            run: while !isCancelled, now() < end, o.count == 0 || n < o.count {
                n += 1
                let round = n
                DispatchQueue.main.async { onLoop(round) }
                for s in r.steps {
                    guard wait(until: start + s.t, end) else { break run }
                    send(s.event)
                }
                guard wait(until: start + r.duration, end) else { break }
                releaseAll()
                start += r.duration + o.gap
                if o.count == 0 || n < o.count { guard wait(until: start, end) else { break } }
            }
            releaseAll()
            DispatchQueue.main.async(execute: onEnd)
        }
        t.qualityOfService = .userInteractive
        t.start()
    }

    /// 앞에 있는 앱이 CPU 를 많이 써도 입력 시점이 밀리지 않게, 이 스레드를 실시간 순위로 올린다
    private func makeRealtime() {
        var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)
        let ms = 1_000_000 * Double(tb.denom) / Double(tb.numer)
        var p = thread_time_constraint_policy(period: 0, computation: UInt32(0.5 * ms), constraint: UInt32(2 * ms), preemptible: 1)
        let n = mach_msg_type_number_t(MemoryLayout<thread_time_constraint_policy>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &p) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) {
            thread_policy_set(pthread_mach_thread_np(pthread_self()), thread_policy_flavor_t(THREAD_TIME_CONSTRAINT_POLICY), $0, n) } }
    }

    private func wait(until t: Double, _ end: Double) -> Bool {
        while true {
            if isCancelled || now() >= end { return false }
            let left = t - now()
            if left <= 0 { return true }
            var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)
            mach_wait_until(mach_absolute_time() + UInt64(min(left, 0.02) * 1e9) * UInt64(tb.denom) / UInt64(tb.numer))
        }
    }

    func send(_ v: InputEvent) {
        guard let type = CGEventType(rawValue: v.type) else { return }
        var e: CGEvent?
        switch type {
        case .keyDown, .keyUp:
            e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(v.key), keyDown: type == .keyDown)
            if type == .keyDown { keys.insert(v.key) } else { keys.remove(v.key) }
        case .flagsChanged:
            e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(v.key), keyDown: true)
            e?.type = .flagsChanged
            if let bit = Self.modifierBits[v.key] { if v.flags & bit != 0 { keys.insert(v.key) } else { keys.remove(v.key) } }
        case .scrollWheel:
            e = CGEvent(scrollWheelEvent2Source: src, units: .line, wheelCount: 2, wheel1: Int32(v.dy), wheel2: Int32(v.dx), wheel3: 0)
        default:
            e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: CGPoint(x: v.x, y: v.y), mouseButton: CGMouseButton(rawValue: UInt32(v.button)) ?? .left)
            e?.setIntegerValueField(.mouseEventButtonNumber, value: v.button)
            e?.setIntegerValueField(.mouseEventClickState, value: v.clicks)
            e?.setIntegerValueField(.mouseEventDeltaX, value: v.dx); e?.setIntegerValueField(.mouseEventDeltaY, value: v.dy)
            if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(type) { buttons[v.button] = v }
            if [.leftMouseUp, .rightMouseUp, .otherMouseUp].contains(type) { buttons[v.button] = nil }
        }
        e?.flags = CGEventFlags(rawValue: v.flags)
        e?.setIntegerValueField(.eventSourceUserData, value: ownMark)
        e?.post(tap: .cghidEventTap)
    }

    /// 눌린 채로 끝난 키와 마우스 버튼을 떼어서, 멈춘 뒤에 혼자 계속 움직이지 않게 한다
    private func releaseAll() {
        for (_, var b) in buttons { b.type += 1; b.dx = 0; b.dy = 0; b.flags = 0; send(b) }   // 떼기 이벤트 번호는 누르기 + 1
        for k in keys { send(InputEvent(type: (Self.modifierBits[k] == nil ? CGEventType.keyUp : .flagsChanged).rawValue, key: k)) }
    }
}

// MARK: 직접 입력 감시

/// 재생 중에 사람이 키를 누르거나 마우스를 크게 움직이면 알려 준다. 재생을 바로 멈출 수 있게 하려는 안전장치.
final class UserWatch {
    private var tap: Tap?
    private var moved = 0.0
    func start(_ interrupted: @escaping () -> Void) -> Bool {
        moved = 0
        var fired = false
        let t = Tap { [unowned self] type, e in
            guard !fired, e.getIntegerValueField(.eventSourceUserData) != ownMark else { return true }
            switch type {
            case .keyDown:
                let key = e.getIntegerValueField(.keyboardEventKeycode)
                if key == recordKey || key == playKey { return true }   // 단축키는 따로 처리한다
            case .mouseMoved, .leftMouseDragged, .rightMouseDragged:
                moved += abs(Double(e.getIntegerValueField(.mouseEventDeltaX))) + abs(Double(e.getIntegerValueField(.mouseEventDeltaY)))
                if moved < 40 { return true }   // 손이 살짝 닿은 정도는 넘어간다
            default: break
            }
            fired = true
            DispatchQueue.main.async(execute: interrupted)
            return true
        }
        guard t.start([.keyDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .rightMouseDragged], listenOnly: true) else { return false }
        tap = t
        return true
    }
    func stop() { tap?.stop(); tap = nil }
}
