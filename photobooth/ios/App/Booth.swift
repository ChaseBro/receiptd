// The booth: index.html's script, natively. Screens, settings, the active
// party, capture → compose/dither preview → print → archive.

import SwiftUI
import Network
import BoothCore

enum Screen: Equatable { case lock, camera, review, printing, settings }

/// Per-device settings (index.html `cfg()`), in UserDefaults.
struct Settings {
    private let d = UserDefaults.standard
    /// The PIN an adult saved: typed at the lock screen or from a setup link. Wins over the bundled one.
    var pin: String { get { d.string(forKey: "booth.pin") ?? "" } nonmutating set { d.set(newValue, forKey: "booth.pin") } }
    /// The PIN compiled in from the gitignored Booth.local.xcconfig (Info.plist `BoothPIN`); "" without it.
    /// `-booth.ignoreBundledPin YES` (the UI test) pretends there is none.
    var bundledPin: String {
        if d.bool(forKey: "booth.ignoreBundledPin") { return "" }
        return (Bundle.main.object(forInfoDictionaryKey: "BoothPIN") as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
    }
    /// The bundled PIN the server last answered 401 to (rotated since the build). Not retried until
    /// it changes (a new build) or an adult clears it in settings.
    var rejectedBundledPin: String { get { d.string(forKey: "booth.bundledPinRejected") ?? "" } nonmutating set { d.set(newValue, forKey: "booth.bundledPinRejected") } }
    /// What goes in `x-booth-pin`: the saved PIN, else the bundled one (unless rejected), else "" (lock screen).
    var effectivePin: String {
        if !pin.isEmpty { return pin }
        let b = bundledPin
        return b != rejectedBundledPin ? b : ""
    }
    /// Info.plist `BoothServer` (Booth.local.xcconfig `BOOTH_SERVER`), else production.
    static let defaultServer: URL = (Bundle.main.object(forInfoDictionaryKey: "BoothServer") as? String)
        .flatMap { URL(string: $0.trimmingCharacters(in: .whitespaces)) }
        .flatMap { $0.scheme != nil && $0.host() != nil ? $0 : nil } ?? BoothAPI.production
    var server: URL {
        get { d.string(forKey: "booth.server").flatMap { URL(string: $0) }.flatMap { $0.scheme == nil ? nil : $0 } ?? Settings.defaultServer }
        nonmutating set { d.set(newValue.absoluteString, forKey: "booth.server") }
    }
    var theme: String { get { d.string(forKey: "booth.theme") ?? "stars" } nonmutating set { d.set(newValue, forKey: "booth.theme") } }
    var shots: Int { get { d.object(forKey: "booth.shots") == nil ? 1 : (d.integer(forKey: "booth.shots") == 1 ? 1 : 3) } nonmutating set { d.set(newValue, forKey: "booth.shots") } }
    var footer: String { get { d.string(forKey: "booth.footer") ?? "" } nonmutating set { d.set(newValue, forKey: "booth.footer") } }
    /// Countdown (s): 0 = instant, the default; stored only when chosen in settings, so a device
    /// that picked one keeps it.
    var count: Int { get { clampCountdown(d.object(forKey: "booth.count") == nil ? nil : d.integer(forKey: "booth.count")) } nonmutating set { d.set(newValue, forKey: "booth.count") } }
    var gain: Double { get { d.object(forKey: "booth.gain") as? Double ?? 0.15 } nonmutating set { d.set(newValue, forKey: "booth.gain") } }
    var density: Int { get { d.object(forKey: "booth.density") as? Int ?? 3 } nonmutating set { d.set(newValue, forKey: "booth.density") } }
    var speed: Int { get { d.object(forKey: "booth.speed") as? Int ?? 2 } nonmutating set { d.set(newValue, forKey: "booth.speed") } }
    var sound: Bool { get { d.object(forKey: "booth.sound") == nil ? true : d.bool(forKey: "booth.sound") } nonmutating set { d.set(newValue, forKey: "booth.sound") } }
    /// Live print preview on the camera stage (dithered like the print). Default on.
    var livePreview: Bool { get { d.object(forKey: "booth.livePreview") == nil ? true : d.bool(forKey: "booth.livePreview") } nonmutating set { d.set(newValue, forKey: "booth.livePreview") } }
    /// Icon style: "drawn" (App/Icons.swift, default) or "classic" (the emoji used before).
    var iconStyle: String { get { d.string(forKey: "booth.icons") == "classic" ? "classic" : "drawn" } nonmutating set { d.set(newValue, forKey: "booth.icons") } }
    /// White screen flash on capture. Default on.
    var flash: Bool { get { d.object(forKey: "booth.flash") == nil ? true : d.bool(forKey: "booth.flash") } nonmutating set { d.set(newValue, forKey: "booth.flash") } }
    /// The camera the booth starts with. Default front.
    var startFront: Bool { get { d.object(forKey: "booth.startFront") == nil ? true : d.bool(forKey: "booth.startFront") } nonmutating set { d.set(newValue, forKey: "booth.startFront") } }
    /// Mirror the selfie preview (captures and prints are never mirrored). Default on.
    var mirror: Bool { get { d.object(forKey: "booth.mirror") == nil ? true : d.bool(forKey: "booth.mirror") } nonmutating set { d.set(newValue, forKey: "booth.mirror") } }
    /// Copies to start with: a floor under one-per-face (BoothCore startCopies).
    var copiesStart: Int { get { clampCopies(d.object(forKey: "booth.copiesStart") as? Int ?? START_COPIES) } nonmutating set { d.set(newValue, forKey: "booth.copiesStart") } }
    /// Most copies a kid can pick (hard cap MAX_COPIES).
    var copiesMax: Int { get { kidMax(d.object(forKey: "booth.copiesMax") as? Int ?? KID_MAX_COPIES) } nonmutating set { d.set(newValue, forKey: "booth.copiesMax") } }
    var ticket: Int { get { d.integer(forKey: "booth.ticket") } nonmutating set { d.set(newValue, forKey: "booth.ticket") } }
    /// The first-run coach (a pointing hand: shutter, then Print) is done: a print went out from this
    /// device. A device that printed before this setting existed counts as done.
    var coachDone: Bool { get { d.object(forKey: "booth.coachDone") == nil ? ticket > 0 : d.bool(forKey: "booth.coachDone") } nonmutating set { d.set(newValue, forKey: "booth.coachDone") } }
    var head: (sink: Double, t: Double)? {
        get { guard let a = d.array(forKey: "booth.head") as? [Double], a.count == 2 else { return nil }; return (a[0], a[1]) }
        nonmutating set { d.set(newValue.map { [$0.sink, $0.t] }, forKey: "booth.head") }
    }
    var event: BoothEvent? {
        get { d.data(forKey: "booth.event").flatMap { try? JSONDecoder().decode(BoothEvent.self, from: $0) } }
        nonmutating set { d.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "booth.event") }
    }
}

/// The shoot in progress (archive session + what review/print need).
struct Shoot {
    var id: String
    var capturedAt: Date
    var event: String?
    var frames: [CGImage]          // upright, ≤ 1440 px, for compose
    var full: [CGImage]            // upright, native size, for the archive
    var rotations: [Int]
    var faces: [[Box]]?            // per frame, in `frames` pixels (nil: detector not done)
    var seed: Int
    var sentRotations: [Int]? = nil
}

struct Preview { var bits: [UInt8]; var gray: [Float]; var layout: StripLayout; var image: CGImage }

@MainActor final class Booth: ObservableObject {
    let settings = Settings()
    let camera = BoothCamera()
    let archive = ArchiveQueue()
    private(set) var api: BoothAPI

    @Published var screen: Screen = .lock
    @Published var theme: String
    @Published var shots: Int
    @Published var party: BoothEvent?
    @Published var printer: PrinterHealth? {
        didSet { if printer?.online == true, wake.failed || wake.phase != .idle { wake = PrinterWake(nudgedAt: wake.nudgedAt) } }   // a check-in clears it
    }
    /// Waking a napping printer (BoothCore PrinterWake): drives asleep vs offline.
    @Published var wake = PrinterWake()
    /// What the printer needs now (asleep until a wake-up nudge goes unanswered).
    var printerState: PrinterState? { printer?.state(wake: wake) }
    @Published var busy = false
    /// First-run coach (DESIGN.md): done for good after the first print; skipped for this visit by a
    /// tap anywhere but the highlighted control. In memory too (a launch-argument default can't be overwritten).
    @Published private(set) var coachDone = Settings().coachDone
    @Published private(set) var coachSkipped = false
    /// What the coach points at now: "shutter" on the camera screen, "print" on review, else nil.
    var coachStep: String? {
        guard !coachDone, !coachSkipped else { return nil }
        if screen == .camera, !busy, !shutterLocked, mine == nil { return "shutter" }
        if screen == .review, mine == nil, preview != nil { return "print" }
        return nil
    }
    /// A tap somewhere (root gesture): if the coach is still on the same control a moment later, the
    /// tap wasn't on it (the shutter / Print move the booth on): skip for this visit.
    func coachTapped() {
        guard let step = coachStep else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            if coachStep == step { coachSkipped = true }
        }
    }
    func showCoachAgain() { settings.coachDone = false; coachDone = false; coachSkipped = false }
    @Published var shot: Shoot?
    @Published var preview: Preview?
    @Published var copies = 1
    @Published var faceCount: Int?
    @Published var copiesTouched = false
    // capture UI
    @Published var countdown: Int?          // big numeral during the ring
    @Published var ringProgress: Double = 0 // 0…1
    @Published var ringMode: RingMode = .idle
    @Published var flash = false
    @Published var dotsDone = 0
    // printing UI
    @Published var printing = PrintingState()
    @Published var celebrate: String?
    @Published var shutterLocked = false
    @Published var lockShake = 0
    @Published var status: String?
    /// "Your photos" overlay (share this photo): which session, and its /s/<token> link once made.
    @Published var mine: MineShare?

    struct MineShare: Equatable { var id: String; var url: String?; var failed = false }
    /// Icon style (settings): drawn or classic emoji.
    @Published var iconStyle: IconStyle = .drawn
    /// The one adult label on screen (gear / share the booth / printer badge), or nil.
    @Published var hint: AdultHint?
    struct AdultHint: Equatable { var anchor: String; var text: String; var id = UUID(); var shown = Date() }

    enum RingMode { case idle, countdown, cooldown }
    struct PrintingState { var copies = 1, done = 0, position = 0, error = false, slip: CGImage? = nil, height = 0, go = 0 }

    private var printTimes: [Date] = []
    private var shareURLs: [String: String] = [:]          // session id → its /s/<token> link (one per session)
    private var mineCloseTask: Task<Void, Never>?
    private var printingNow = false
    private var printKey = ""
    private var printedStrip: (id: String, bits: [UInt8], h: Int)?   // copy 1 as printed, for the share sheet
    private var lastTouch = Date()
    private var idleTask: Task<Void, Never>?
    private var timers: [Task<Void, Never>] = []
    private let path = NWPathMonitor()

    init() {
        let pin = Settings().effectivePin
        api = BoothAPI(server: Settings().server, pin: pin)
        theme = Settings().theme; shots = Settings().shots; party = Settings().event
        iconStyle = IconStyle(rawValue: Settings().iconStyle) ?? .drawn
        camera.facing = Settings().startFront ? .front : .back
        Sfx.shared.enabled = settings.sound
        Task { [weak self] in
            guard let self else { return }
            await archive.start(api)
            // An upload 401 (PIN rotated since this build / link): re-check the PIN like a print 401 would,
            // instead of the queue going quiet until the next launch.
            await archive.setOnLocked { [weak self] in Task { @MainActor in self?.archiveLocked() } }
        }
        path.pathUpdateHandler = { [weak self] p in if p.status == .satisfied { Task { await self?.archive.kick(after: 2) } } }
        path.start(queue: .main)
        // With a PIN (saved or bundled), open straight to the camera and check the PIN
        // in the background; a 401 sends us to the lock screen.
        if !pin.isEmpty { startCamera(); Task { await unlock(pin, quiet: true) } }
        timers.append(Task { [weak self] in   // printer health while the camera is up
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(15)); if self?.screen == .camera { await self?.refreshPrinter() } }
        })
        timers.append(Task { [weak self] in   // the active party, once a minute when idle
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(60)); if let s = self, s.screen == .camera, !s.busy { await s.refreshEvent() } }
        })
    }

    func touched() {
        lastTouch = Date()
        // Any other touch dismisses the adult label (a label's own control re-shows it).
        if let h = hint, Date().timeIntervalSince(h.shown) > 0.35 { hint = nil }
    }

    // MARK: adult labels
    // One quiet pill, only in answer to an adult's tap/hold on the gear, share-the-booth or the
    // printer badge: never on load, never because a state changed. One at a time; ~2.5 s.
    static let hintSeconds = 2.5
    private var hintTask: Task<Void, Never>?
    func showHint(_ anchor: String, _ text: String, seconds: Double? = Booth.hintSeconds) {
        let h = AdultHint(anchor: anchor, text: text)
        hint = h
        hintTask?.cancel()
        guard let seconds else { return }
        hintTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, self?.hint?.id == h.id else { return }
            self?.hint = nil
        }
    }
    func hideHint(_ anchor: String? = nil) { if anchor == nil || hint?.anchor == anchor { hintTask?.cancel(); hint = nil } }

    // MARK: lock / pairing

    /// A setup / share link (or settings → Server). A link with a PIN saves it and opens straight
    /// to the camera, like a launch with a saved PIN; the PIN is checked in the background and a
    /// 401 falls back to the lock screen.
    func pair(server: URL, pin: String?) {
        settings.server = server; api.server = server
        Task { await archive.setAPI(api) }
        guard let pin, !pin.isEmpty else { return }
        if pin == settings.bundledPin { settings.pin = ""; settings.rejectedBundledPin = "" } else { settings.pin = pin }
        api.pin = pin
        if screen == .lock { startCamera() }
        Task { await unlock(pin, quiet: true) }
    }

    /// The links Settings → Share booth hands out (they carry this booth's PIN).
    var shareLinks: (web: URL, app: URL)? {
        let pin = api.pin
        guard !pin.isEmpty else { return nil }
        return (BoothLinks.web(server: settings.server, pin: pin), BoothLinks.app(server: settings.server, pin: pin))
    }

    /// Try a PIN. Typed / setup-link PINs are saved first (so they work offline); the bundled
    /// one never is (typing it clears a saved PIN, so the bundled one is used again). `quiet`: the launch / background check, already on the camera.
    func unlock(_ pin: String, quiet: Bool = false) async {
        let bundled = !pin.isEmpty && pin == settings.bundledPin
        settings.pin = bundled ? "" : pin
        api.pin = pin
        await archive.setAPI(api)
        do {
            try await api.unlock()
            if bundled { settings.rejectedBundledPin = "" }   // the server took it back
            if !quiet { Sfx.shared.play("yay") }
            if screen == .lock { startCamera() }
            await archive.kick(after: 3)
        } catch BoothAPIError.locked {
            if !quiet { Sfx.shared.play("boo"); lockShake += 1 }
            rejected(pin)
        } catch {
            // Offline at the party: trust the cached PIN; prints will retry.
            if quiet { if screen == .lock { startCamera() } } else { Sfx.shared.play("boo"); lockShake += 1 }
        }
    }

    /// The server said 401 to `pin`: forget it (a saved PIN is cleared, a bundled one is marked
    /// rejected so it isn't retried in a loop), then fall back to what's left, or the lock screen.
    private func rejected(_ pin: String) {
        guard pin == api.pin else { return }   // a later 401 for a PIN already dropped or replaced
        if pin == settings.pin { settings.pin = "" }
        if !pin.isEmpty, pin == settings.bundledPin { settings.rejectedBundledPin = pin }
        let next = settings.effectivePin
        api.pin = next
        Task { await archive.setAPI(api) }
        if !next.isEmpty, next != pin { Task { await unlock(next, quiet: true) } } else { showLock() }
    }

    /// The archive got a 401 for the PIN in use: check it once (a 401 there falls back / locks).
    private var lockCheck: Task<Void, Never>?
    private func archiveLocked() {
        guard lockCheck == nil else { return }
        let pin = api.pin
        lockCheck = Task { await unlock(pin, quiet: true); lockCheck = nil }
    }

    private func showLock() { camera.stop(); closeMine(); screen = .lock }

    /// Settings: with no bundled PIN, "Lock booth" (forget the PIN, back to the lock screen).
    /// With one, "Forget saved PIN": back to the bundled PIN, checked in the background.
    func forgetSavedPin() {
        settings.pin = ""; settings.rejectedBundledPin = ""
        let next = settings.effectivePin
        api.pin = next
        Task { await archive.setAPI(api) }
        if next.isEmpty { showLock() } else { Task { await unlock(next, quiet: true) } }
    }

    /// `pin`: what the failed request carried (`api.pin` may have moved on since).
    private func handle(_ e: Error, pin: String) { if case BoothAPIError.locked = e { rejected(pin) } }

    // MARK: camera screen

    func startCamera() {
        screen = .camera
        applyTheme()
        UIApplication.shared.isIdleTimerDisabled = true
        camera.start()
        Task { await refreshPrinter(); await refreshEvent() }
    }

    var offeredThemes: [String] {
        let want = party?.themes.filter { THEMES[$0] != nil } ?? []
        return want.isEmpty ? THEME_ORDER : want
    }
    var footerText: String { party?.footer?.isEmpty == false ? party!.footer! : settings.footer }

    func applyTheme() {
        let offered = offeredThemes
        if !offered.contains(theme) { setTheme(party?.theme.flatMap { offered.contains($0) ? $0 : nil } ?? offered[0]) }
    }
    func setTheme(_ t: String) { theme = t; settings.theme = t }
    func toggleShots() { shots = shots == 3 ? 1 : 3; settings.shots = shots; Sfx.shared.play("boop") }

    func refreshEvent() async {
        let pin = api.pin
        do {
            let ev = try await api.activeEvent()
            let prev = party?.slug
            party = ev; settings.event = ev
            if ev?.slug != prev, let t = ev?.theme { setTheme(t) }
            applyTheme()
        } catch { handle(error, pin: pin) }
    }

    // With MQTT the printer barely polls on its own (hourly), so its check-in goes stale and its status
    // (paper, cover) with it. When it's stale and the booth is in use, wake it: a nudge (at most every
    // PrinterWake.cooldown s, or `force`d right before / after a print), then re-check for
    // PrinterWake.window s. Only an unanswered nudge makes it "offline" (printer-state.js, same rules).
    private var refreshing: Task<Void, Never>?
    func refreshPrinter(force: Bool = false) async {
        if let t = refreshing { return await t.value }
        let t = Task { @MainActor in
            guard var h = await fetchPrinter() else { return }
            var w = wake, r = w.step(h, inUse: Date().timeIntervalSince(lastTouch) < 600, force: force)
            wake = w; printer = h
            if r.nudge { Task { await sendNudge() } }
            while r.recheck {
                try? await Task.sleep(for: .seconds(PrinterWake.recheck))
                guard let h2 = await fetchPrinter() else { break }
                h = h2; w = wake; r = w.step(h, inUse: false); wake = w; printer = h
            }
        }
        refreshing = t
        await t.value
        refreshing = nil
    }

    /// UI tests: `-booth.fakePrinter napping` (stale check-in, never answers a nudge) or
    /// `nappingWakes` (checks in ~3 s after a nudge) stand in for /api/printer + /api/nudge.
    private let fakePrinter = UserDefaults.standard.string(forKey: "booth.fakePrinter")
    private var fakeNudgedAt: Date?
    private func fetchPrinter() async -> PrinterHealth? {
        guard let f = fakePrinter else { return try? await api.printer() }
        if f == "nappingWakes", let n = fakeNudgedAt, Date().timeIntervalSince(n) > 3 { return PrinterHealth(code: 200, text: "200 OK", online: true, lastSeenSec: 2) }
        return PrinterHealth(code: 200, text: "200 OK", online: false, lastSeenSec: 7200)
    }
    private func sendNudge() async {
        if fakePrinter != nil { fakeNudgedAt = Date(); return }
        await api.nudge()
    }

    // MARK: capture

    private func ring(_ mode: RingMode, seconds: Double) async {
        ringMode = mode; ringProgress = 0
        let t0 = Date(); var last = -1
        while true {
            let p = min(1, Date().timeIntervalSince(t0) / seconds)
            ringProgress = p
            if mode == .countdown {
                let left = max(1, Int((seconds - Date().timeIntervalSince(t0)).rounded(.up)))
                if left != last { last = left; countdown = left; Sfx.shared.tick(left); buzz(.light) }
            }
            if p >= 1 { break }
            try? await Task.sleep(for: .milliseconds(16))
        }
        ringMode = .idle; countdown = nil
    }

    func shutter() async {
        guard !busy, !shutterLocked, camera.running else { return }
        touched(); busy = true; Sfx.shared.play("tap"); closeMine()
        defer { busy = false; dotsDone = 0 }
        var frames: [CGImage] = [], full: [CGImage] = []
        dotsDone = 0
        for i in 0..<shots {
            // Instant by default (no ring at all); strips get a short posing beat between shots.
            let wait = shotCountdown(settings.count, shot: i)
            if wait > 0 { await ring(.countdown, seconds: Double(wait)) }
            guard let g = camera.grab() else { Sfx.shared.play("boo"); return }
            frames.append(g.frame); full.append(g.full)
            Sfx.shared.play("snap"); buzz(.heavy)
            if settings.flash { flash = true; try? await Task.sleep(for: .milliseconds(70)); flash = false }
            dotsDone = i + 1
            if i < shots - 1 { try? await Task.sleep(for: .milliseconds(700)) }
        }
        var s = Shoot(id: newSessionId(), capturedAt: Date(), event: party?.slug, frames: frames, full: full,
                      rotations: Array(repeating: 0, count: frames.count), faces: nil, seed: Int(Int32.random(in: 0...Int32.max)))
        copies = startCopies(nil, start: settings.copiesStart, max: settings.copiesMax); faceCount = nil; copiesTouched = false
        // Faces: usually instant; wait briefly so copies + tone are ready at review.
        let faceTask = Task.detached { await detectFaces(frames) }
        let early = await withTaskGroup(of: [[Box]]?.self) { g -> [[Box]]? in
            g.addTask { await faceTask.value }
            g.addTask { try? await Task.sleep(for: .milliseconds(1200)); return nil }
            let first = await g.next() ?? nil; g.cancelAll(); return first
        }
        if let f = early { s.faces = f; setFaceDefaults(f) }
        shot = s
        await buildPreview()
        screen = .review; armIdle()
        syncOriginals()
        if early == nil {
            let f = await faceTask.value
            guard shot?.id == s.id else { return }
            shot?.faces = f; setFaceDefaults(f)
            if f.contains(where: { !$0.isEmpty }), screen == .review { await buildPreview() }
        }
    }

    private func setFaceDefaults(_ f: [[Box]]) {
        let counts = f.map(\.count)
        faceCount = maxFaces(counts)
        if !copiesTouched { copies = startCopies(counts, start: settings.copiesStart, max: settings.copiesMax) }
    }

    func bumpCopies(_ d: Int) {
        armIdle(); touched()
        let n = copies + d
        guard (MIN_COPIES...settings.copiesMax).contains(n) else { Sfx.shared.play("boo"); return }
        copiesTouched = true; Sfx.shared.play(d > 0 ? "tap" : "boop"); copies = n
    }

    var headHeatNow: Double {
        guard let h = settings.head else { return 0 }
        return headHeat(sink: h.sink, at: h.t, now: Date().timeIntervalSince1970)
    }

    func qrURL(_ s: Shoot) -> String {
        guard let p = party, p.qr, let share = p.share, !share.isEmpty, s.event == p.slug else { return "" }
        return api.albumURL(share: share, session: s.id)
    }

    func buildPreview() async {
        guard let s = shot else { return }
        var o = ComposeOptions()
        o.theme = theme; o.seed = s.seed; o.footer = footerText; o.ticket = settings.ticket + 1
        o.date = StubDate(s.capturedAt); o.qr = qrURL(s)
        let upright = zip(s.frames, s.rotations).map { rotate($0, $1) }
        if let f = s.faces { o.faces = zip(zip(s.frames, f), s.rotations).map { rotateBoxes($0.1, Double($0.0.width), Double($0.0.height), $1) } }
        let gain = settings.gain, sink = headHeatNow
        let p = await Task.detached(priority: .userInitiated) { () -> Preview in
            let (canvas, L) = compose(upright, o)
            let gray = luminance(canvas.getImageData(), PRINT_WIDTH, L.H)
            let bits = ditherStrip(gray, w: PRINT_WIDTH, h: L.H, segments: stripSegments(L, gain: gain), copies: 1, sinkStart: sink).bits[0]
            return Preview(bits: bits, gray: gray, layout: L, image: thermalImage(bits, L.H))
        }.value
        if shot?.id == s.id { preview = p }
    }

    func rotatePhoto(_ i: Int) async {
        guard shot != nil, i < shot!.rotations.count else { return }
        Sfx.shared.play("boop"); armIdle()
        shot!.rotations[i] = (shot!.rotations[i] + 90) % 360
        await buildPreview()
    }

    func retake() { Sfx.shared.play("boop"); idleTask?.cancel(); syncOriginals(); closeMine(); screen = .camera }

    private func armIdle() {
        idleTask?.cancel()
        idleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(45))
            guard let self, !Task.isCancelled, self.screen == .review else { return }
            self.syncOriginals(); self.closeMine(); self.screen = .camera
        }
    }

    // MARK: share this photo

    /// The strip-with-arrow sticker (review + printing): "your photos" — a big QR to /s/<token> (a 24 h
    /// link to this session only, made once per session; works with or without a party) and 📲, the
    /// files themselves through the share sheet (peer to peer). This session's archive upload jumps
    /// the queue. Stays until tapped away, or ~30 s (from the end of the print, if one is running).
    func openMine() async {
        guard let s = shot else { return }
        Sfx.shared.play("tap"); touched()
        if screen == .review { armIdle() }
        mine = MineShare(id: s.id, url: shareURLs[s.id])
        armMineClose()
        await archive.prioritize(s.id)
        syncOriginals()
        guard mine?.url == nil else { return }
        let pin = api.pin
        do {
            let r = try await api.sessionShare(s.id)
            let url = api.sessionShareURL(token: r.token)   // this booth's own server (staging, local dev)
            shareURLs[s.id] = url
            if mine?.id == s.id { mine?.url = url }
        } catch {
            handle(error, pin: pin)
            if mine?.id == s.id { mine?.failed = true }    // offline: 📲 still works
        }
    }

    func closeMine() { mineCloseTask?.cancel(); mine = nil }

    func armMineClose() {
        mineCloseTask?.cancel()
        guard !printingNow else { return }
        mineCloseTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            self?.mine = nil
        }
    }

    /// 📲: the strip (as printed, else the preview) + the originals, for the share sheet.
    func mineImages() async -> [UIImage] {
        guard let s = shot, s.id == mine?.id else { return [] }
        armMineClose(); touched()
        if screen == .review { armIdle() }
        let strip: ([UInt8], Int)? = printedStrip?.id == s.id ? (printedStrip!.bits, printedStrip!.h) : preview.map { ($0.bits, $0.layout.H) }
        return await Task.detached(priority: .userInitiated) { () -> [UIImage] in
            var out: [UIImage] = []
            if let (bits, h) = strip, let img = UIImage(data: encodeBitPNG(bits, PRINT_WIDTH, h)) { out.append(img) }
            for (i, f) in s.full.enumerated() {
                if let jpg = encodeArchiveJPEG(rotate(f, s.rotations[i])), let img = UIImage(data: jpg) { out.append(img) }
            }
            return out
        }.value
    }

    // MARK: archive

    private func meta(_ s: Shoot, printed: Bool = false, copies: Int? = nil) -> ArchiveMeta {
        var m = ArchiveMeta(id: s.id)
        m.capturedAt = ISO8601DateFormatter().string(from: s.capturedAt)
        m.theme = theme; m.shots = s.full.count
        m.faces = s.faces?.map { $0.count }; m.rotations = s.rotations; m.mirrored = false
        m.ticket = settings.ticket + 1; m.ua = "receiptd-booth-ios/\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] ?? "?") \(UIDevice.current.model) iOS \(UIDevice.current.systemVersion)"
        m.printed = printed; m.event = s.event; m.copies = copies
        return m
    }

    /// (Re-)queue the originals unless already queued with the current ↻ rotations.
    func syncOriginals() {
        guard var s = shot, s.sentRotations != s.rotations else { return }
        s.sentRotations = s.rotations; shot = s
        let m = meta(s), archive = archive
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(600))   // review screen + dither first
            var files: [String: Data] = [:], bytes: [String: Int] = [:]
            for (i, f) in s.full.enumerated() {
                guard let jpg = encodeArchiveJPEG(rotate(f, s.rotations[i])) else { continue }
                files["orig-\(i + 1).jpg"] = jpg; bytes["orig-\(i + 1).jpg"] = jpg.count
            }
            var mm = m; mm.bytes = bytes
            await archive.enqueue(mm, files: files)
        }
    }

    // MARK: print

    /// `retry`: "try again" after a failure keeps the tap's key, so a lost answer never prints twice.
    func printStrip(retry: Bool = false) async {
        // `printingNow`: a second quick tap on Print (kids) lands before the screen changes.
        guard !printingNow, let s = shot, let pv = preview else { return }
        if !retry { printKey = newPrintKey() }
        idleTask?.cancel(); touched()
        Sfx.shared.play("whirr")
        let n = copies
        printing = PrintingState(copies: n, done: 0, position: 0, error: false, slip: pv.image, height: pv.layout.H, go: printing.go + 1)
        screen = .printing
        printingNow = true; mineCloseTask?.cancel()
        defer { printingNow = false; if mine != nil { armMineClose() } }   // "your photos" stays ~30 s after the print
        await archive.pause()   // the print request gets the Wi-Fi to itself
        Task { await refreshPrinter(force: true) }   // napping printer: wake it now (no-op if it checked in lately)
        let pin = api.pin
        do {
            // Re-render every copy from the head heat right now.
            let segs = stripSegments(pv.layout, gain: settings.gain), sink = headHeatNow, gray = pv.gray, H = pv.layout.H
            let r = await Task.detached(priority: .userInitiated) { ditherStrip(gray, w: PRINT_WIDTH, h: H, segments: segs, copies: n, sinkStart: sink) }.value
            let job = try await api.print(bits: r.bits, height: H, density: settings.density, speed: settings.speed, key: printKey)
            settings.coachDone = true; coachDone = true   // a print went out from this device: no more how-to
            await archive.resume()
            printedStrip = (s.id, r.bits[0], H)
            let png = encodeBitPNG(r.bits[0], PRINT_WIDTH, H)
            var m = meta(s, printed: true, copies: n); m.bytes = ["strip.png": png.count]
            await archive.enqueue(m, files: ["strip.png": png])
            syncOriginals()
            settings.head = (r.sink, Date().timeIntervalSince1970)
            settings.ticket += 1
            for _ in 0..<n { printTimes.append(Date()) }
            // The job is safely queued (201): the printer takes it when it next polls (nudged over
            // MQTT), so don't wait for the printer. The animation runs for a beat (ticks advance on
            // an estimate if it starts printing, all fill if it finishes), then confetti and back to
            // the camera, PRINT_HOLD s after the 201 at most. followJob keeps watching in the
            // background (re-nudges, the printer badge) and never blocks the next shot.
            let view = JobView(copies: n, height: H)
            Task { await followJob(job.id, view: view) }
            let t0 = Date()
            while !printScreenDone(elapsed: Date().timeIntervalSince(t0), status: view.status) { try? await Task.sleep(for: .milliseconds(250)) }
            view.on = false
            if view.status == "completed" { printing.done = n }
            Task { await refreshPrinter(force: true) }
            printingNow = false; if mine != nil { armMineClose() }
            celebrate = ["🎉", "🥳", "🤩", "😻", "🦄"].randomElement()
            Sfx.shared.play("yay")
            try? await Task.sleep(for: .seconds(CELEBRATE))
            celebrate = nil
            screen = .camera
            shutterLocked = true
            printTimes.removeAll { Date().timeIntervalSince($0) > 60 }
            await ring(.cooldown, seconds: cooldownSeconds(recentPrints: printTimes.count))
            shutterLocked = false
        } catch {
            await archive.resume()
            handle(error, pin: pin)
            if screen == .printing { Sfx.shared.play("boo"); printing.error = true }
        }
    }

    /// One queued job as the printing screen sees it (`on` while that screen shows it).
    private final class JobView {
        let copies: Int, height: Int
        var on = true, status: String?, printingSince: Date?, shown = 0
        init(copies: Int, height: Int) { self.copies = copies; self.height = height }
    }

    /// Follow a queued job in the background until the printer acks it (or followSeconds): re-send
    /// the MQTT "poll now" if the first one seems lost, and keep the printer badge current. Polls
    /// every 1 s while the printing screen shows it, then every 3 s.
    private func followJob(_ id: String, view v: JobView) async {
        let sent = Date(), until = sent.addingTimeInterval(followSeconds(copies: v.copies))
        let perCopy = perCopySeconds(height: v.height)
        var nudges = 0
        while Date() < until {
            if nudgeDue(sinceSent: Date().timeIntervalSince(sent), nudges: nudges, copies: v.copies, height: v.height) {
                nudges += 1; Task { await sendNudge() }
            }
            do {
                let s = try await api.job(id)
                if let p = s.printer { printer = p }
                v.status = s.status
                if v.on {
                    if s.status == "printing", v.copies > 1 {
                        v.printingSince = v.printingSince ?? Date()
                        let est = min(v.copies - 1, Int(Date().timeIntervalSince(v.printingSince!) / perCopy))
                        if est > v.shown { v.shown = est; printing.done = est; Sfx.shared.play("whirr"); buzz(.medium); printing.go += 1 }
                    }
                    printing.position = s.position ?? 0
                }
                if s.status == "completed" { return }
            } catch {
                if case BoothAPIError.locked = error { return }   // locked: stop asking
            }
            try? await Task.sleep(for: .seconds(v.on ? 1 : 3))
        }
    }

    func printRetry() async { Sfx.shared.play("tap"); await printStrip(retry: true) }
    func printBack() { Sfx.shared.play("boop"); screen = .camera }

    // MARK: app lifecycle

    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    func phaseChanged(_ p: ScenePhase) {
        switch p {
        case .active:
            Task { await archive.kick(after: 5) }
            if screen == .camera { camera.start() }
        case .background:
            // Give queued uploads a little time to finish before iOS suspends us.
            bgTask = UIApplication.shared.beginBackgroundTask { [weak self] in self.map { UIApplication.shared.endBackgroundTask($0.bgTask) } }
            Task { await archive.flush(); UIApplication.shared.endBackgroundTask(bgTask); bgTask = .invalid }
        default: break
        }
    }

    // MARK: settings

    func openSettings() {
        status = nil; hint = nil; closeMine(); if screen == .camera { camera.rememberOnScreen() }; screen = .settings
        Task { await refreshEvent(); await refreshPrinter() }
    }
    func closeSettings() { Sfx.shared.enabled = settings.sound; camera.liveFallback = false; startCamera() }
    func setIconStyle(_ s: IconStyle) { iconStyle = s; settings.iconStyle = s.rawValue }

    /// Settings → Nudge printer: the MQTT "poll now", then re-read its status.
    func nudgePrinter() async {
        status = "Asking the printer to check in…"
        if let t = refreshing { await t.value }   // let an automatic wake-up finish first
        if printer?.online == true {
            await sendNudge()
            try? await Task.sleep(for: .seconds(3))
            if let h = await fetchPrinter() { printer = h }
        } else { await refreshPrinter(force: true) }
        status = printer?.online == true ? "The printer checked in." : "No answer yet. Check the printer's power and Wi-Fi."
    }
    /// Settings → Upload now: clear backoffs, upload everything waiting.
    func uploadNow() async {
        status = "Uploading…"
        await archive.uploadNow()
        let n = await archive.pending().sessions
        status = n == 0 ? "Everything is uploaded." : "\(n) still waiting (will keep retrying)."
    }

    func printCalibration() async {
        status = "Printing calibration strip…"
        let (gray, H, bandH) = await Task.detached { calibrationGray(CALIBRATION_GAINS) }.value
        let bits = await Task.detached { ditherStrip(gray, w: PRINT_WIDTH, h: H, segments: calibrationSegments(H: H, bandH: bandH)).bits }.value
        let pin = api.pin
        do { _ = try await api.print(bits: bits, height: H, density: settings.density, speed: settings.speed)
            status = "Sent. Pick the band (A–E) with the most even greys below the black block."
        } catch { handle(error, pin: pin); status = "Failed: \(error)" }
    }
}

/// The preview bitmap, tinted like receipt paper (ink 26, paper cream). `w`: bitmap width (strip: PRINT_WIDTH).
func thermalImage(_ bits: [UInt8], _ h: Int, w: Int = PRINT_WIDTH) -> CGImage {
    var px = [UInt8](repeating: 0, count: w * h * 4)
    for i in 0..<bits.count {
        let v: UInt8 = bits[i] != 0 ? 26 : 255
        px[i * 4] = v; px[i * 4 + 1] = v &- 6; px[i * 4 + 2] = bits[i] != 0 ? 35 : 255; px[i * 4 + 3] = 255
    }
    let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    return ctx.makeImage()!
}
