// 실제로 입력을 보내고 다시 기록해서 비교한다. 다른 앱에 글자가 들어가지 않도록 F13, F16, Shift 와 마우스 이동만 쓴다.
import AppKit

@main struct Tests {
    static var failed = 0
    static func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { failed += 1 } }
    static func spin(_ s: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: s)) }

    static func play(_ r: Recording, _ o: PlayOptions, cancelAfter: Double? = nil) -> (steps: [Step], loops: Int, took: Double) {
        let rec = KeyMouseRecorder(includeOwn: true), p = Player()
        check(rec.start(), "기록 시작")
        spin(0.2)
        var loops = 0, ended: Double?
        let t0 = now()
        p.play(r, o, onLoop: { loops = $0 }, onEnd: { ended = now() })
        if let c = cancelAfter { DispatchQueue.main.asyncAfter(deadline: .now() + c) { p.cancel() } }
        while ended == nil && now() - t0 < 10 { spin(0.02) }
        spin(0.2)
        return (rec.stop().steps, loops, (ended ?? .infinity) - t0)
    }

    static func main() throws {
        let at = CGEvent(source: nil)!.location
        func key(_ t: Double, _ k: Int64, _ down: Bool) -> Step { Step(t: t, event: InputEvent(type: (down ? CGEventType.keyDown : .keyUp).rawValue, key: k)) }
        let shift = InputEvent(type: CGEventType.flagsChanged.rawValue, key: 56, flags: 0x20102)
        let r = Recording(name: "t", duration: 0.5, steps: [
            key(0.05, 105, true), key(0.15, 105, false),
            Step(t: 0.20, event: shift),
            Step(t: 0.25, event: InputEvent(type: CGEventType.mouseMoved.rawValue, dx: 12, dy: -7, x: at.x, y: at.y)),
            key(0.30, 106, true)])   // Shift 와 F16 은 눌린 채로 끝난다

        let a = play(r, PlayOptions(count: 2, gap: 0.2))
        let ev = a.steps.map { $0.event }
        check(a.loops == 2, "2번 반복")
        check(abs(a.took - 1.2) < 0.05, "걸린 시간 \(a.took)")
        check(ev.filter { $0.key == 105 && $0.type == CGEventType.keyDown.rawValue }.count == 2, "키 누름")
        check(ev.contains { $0.type == CGEventType.mouseMoved.rawValue && $0.dx == 12 && $0.dy == -7 }, "마우스 이동값")
        check(ev.contains { $0.key == 56 && $0.flags & 0x2 != 0 }, "왼쪽 Shift 구분")
        check(ev.filter { $0.key == 106 && $0.type == CGEventType.keyUp.rawValue }.count == 2, "눌린 키를 반복마다 뗌")
        check((ev.last { $0.key == 56 }?.flags ?? 2) & 2 == 0, "눌린 Shift 를 뗌")
        let downs = a.steps.filter { $0.event.key == 105 && $0.event.type == CGEventType.keyDown.rawValue }.map(\.t)
        check(downs.count == 2 && abs(downs[1] - downs[0] - 0.7) < 0.01, "반복 간격 \(downs)")

        let c = play(r, PlayOptions(count: 0), cancelAfter: 0.4)
        check(c.took < 0.5, "중간에 멈춤 \(c.took)")
        check(c.steps.last { $0.event.key == 106 }?.event.type == CGEventType.keyUp.rawValue, "멈출 때 키를 뗌")
        check(play(r, PlayOptions(count: 0, limit: 0.8)).took < 0.9, "시간 제한")
        check(!CGEventSource.keyState(.combinedSessionState, key: 106) && !CGEventSource.flagsState(.combinedSessionState).contains(.maskShift), "남은 눌림 없음")

        let own = KeyMouseRecorder(); _ = own.start(); spin(0.2); Player().send(r.steps[0].event); Player().send(r.steps[1].event); spin(0.2)
        check(!own.stop().steps.contains { $0.event.key == 105 }, "재생한 입력은 다시 기록하지 않음")

        // 직접 입력 감시: 이 앱이 보낸 입력에는 반응하지 않고, 사람이 친 키에는 반응한다
        var hit = 0
        let w = UserWatch(); check(w.start { hit += 1 }, "감시 시작"); spin(0.2)
        Player().send(r.steps[0].event); Player().send(r.steps[1].event); spin(0.3)
        check(hit == 0, "재생한 입력에는 멈추지 않음")
        CGEvent(keyboardEventSource: nil, virtualKey: 105, keyDown: true)?.post(tap: .cghidEventTap)
        CGEvent(keyboardEventSource: nil, virtualKey: 105, keyDown: false)?.post(tap: .cghidEventTap)
        spin(0.3); w.stop()
        check(hit == 1, "직접 친 키에 멈춤 \(hit)")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = Store(dir: dir)
        var r2 = r; r2.id = UUID()
        try store.save(r); try store.save(r2); r2.name = "새 이름"; try store.save(r2)
        let back = store.load()
        check(back.count == 2 && back.first { $0.id == r.id }?.steps == r.steps, "저장과 불러오기")
        check(back.first { $0.id == r2.id }?.name == "새 이름", "이름 변경")
        try FileManager.default.removeItem(at: dir)

        print(failed == 0 ? "모두 통과" : "실패 \(failed)개")
        exit(failed == 0 ? 0 : 1)
    }
}
