import LocalAuthentication
import ParleyCore
import SwiftUI

@main
struct ParleyApp: App {
    @State private var hosts = HostStore()
    @State private var keys = DeviceKeyStore()
    @State private var prompter = HostKeyPrompter(known: KnownHosts())
    @State private var sessions = SessionStore()
    @State private var locker = AppLocker()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ZStack {
                // Nothing is built until the first unlock. After that a cover hides it, so
                // locking doesn't throw away a half-filled form.
                if locker.hasOpened {
                    HostListView()
                        .environment(hosts)
                        .environment(keys)
                        .environment(prompter)
                        .environment(prompter.known)
                        .environment(sessions)
                        .hostKeyPrompt(prompter)
                }
            }
            .background(LockCover(locker: locker))
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await sessions.resumeDropped() }
            }
        }
    }
}

/// Locks the app when it leaves the screen, and asks who is holding the device to open it.
@MainActor @Observable
private final class AppLocker {
    private var lock = AppLock()
    private(set) var hasOpened = false
    private(set) var problem: String?
    @ObservationIgnored private var isAsking = false
    /// Asked without being told to, once each time the app comes forward. The check itself makes
    /// the app inactive for a moment, so asking on every return would never stop.
    @ObservationIgnored private var hasAsked = false
    @ObservationIgnored private let anchors = NSHashTable<LockCover.Anchor>.weakObjects()

    var isLocked: Bool { lock.isLocked }

    init() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(leftTheScreen), name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    @objc private func leftTheScreen() {
        lock.lock()
        hasAsked = false
        updateCovers()
    }

    /// Covers are told directly: SwiftUI may not update a view that has another shown over it.
    func add(_ anchor: LockCover.Anchor) { anchors.add(anchor) }

    private func updateCovers() {
        for anchor in anchors.allObjects { anchor.updateCover() }
    }

    func cameForward() {
        guard isLocked, !hasAsked else { return }
        hasAsked = true
        Task { await unlock() }
    }

    func unlock() async {
        guard !isAsking else { return }
        isAsking = true
        defer { isAsking = false }
        problem = nil
        let attempt = lock.begin()
        do {
            let succeeded = try await LAContext().evaluatePolicy(
                .deviceOwnerAuthentication, localizedReason: "Unlock Parley to reach your servers.")
            lock.finish(attempt, succeeded: succeeded)
            if !isLocked { hasOpened = true }
            updateCovers()
        } catch let error as LAError where error.code == .passcodeNotSet {
            problem = "Set a passcode on this device to use Parley."
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// Covers a window while the app is locked, and in the app switcher. The cover is a window of its
/// own above alerts, because a view can't cover the sheets shown over it.
private struct LockCover: UIViewRepresentable {
    let locker: AppLocker

    func makeUIView(context: Context) -> Anchor { Anchor(locker: locker) }
    func updateUIView(_ anchor: Anchor, context: Context) {}

    /// Finds the window to cover, and follows its scene.
    final class Anchor: UIView {
        private let locker: AppLocker
        private var cover: UIWindow?
        private weak var covered: UIWindow?
        private var isActive = false

        init(locker: AppLocker) {
            self.locker = locker
            super.init(frame: .zero)
            locker.add(self)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("Not made from a nib") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard cover == nil, let window, let scene = window.windowScene else { return }
            covered = window
            let cover = UIWindow(windowScene: scene)
            cover.windowLevel = .alert + 1
            cover.rootViewController = UIHostingController(rootView: LockView(locker: locker))
            self.cover = cover
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(activated), name: UIScene.didActivateNotification, object: scene)
            center.addObserver(self, selector: #selector(deactivated), name: UIScene.willDeactivateNotification, object: scene)
            if scene.activationState == .foregroundActive { activated() } else { updateCover() }
        }

        @objc private func activated() {
            isActive = true
            updateCover()
            locker.cameForward()
        }

        @objc private func deactivated() {
            isActive = false
            updateCover()
        }

        func updateCover() {
            guard let cover else { return }
            let isLocked = locker.isLocked, isCovered = isLocked || !isActive
            // Neither touch, typing nor VoiceOver may reach what's underneath.
            covered?.isUserInteractionEnabled = !isLocked
            covered?.accessibilityElementsHidden = isCovered
            if isLocked {
                covered?.endEditing(true)
                cover.isHidden = false
                if !cover.isKeyWindow { cover.makeKey() }
            } else {
                if cover.isKeyWindow { covered?.makeKey() }
                cover.isHidden = !isCovered
            }
        }
    }
}

private struct LockView: View {
    let locker: AppLocker

    var body: some View {
        ContentUnavailableView {
            Label(locker.isLocked ? "Parley Is Locked" : "Parley", systemImage: "lock.fill")
        } description: {
            if let problem = locker.problem { Text(problem) }
        } actions: {
            if locker.isLocked {
                Button("Unlock") { Task { await locker.unlock() } }
                    .buttonStyle(.parleyGlassProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
    }
}

private struct HostKeyPromptModifier: ViewModifier {
    @Bindable var prompter: HostKeyPrompter

    func body(content: Content) -> some View {
        content.alert(
            "Trust This Server?",
            isPresented: Binding(
                get: { prompter.current != nil },
                set: { shown in if !shown { prompter.answer(false) } }
            ),
            presenting: prompter.current
        ) { _ in
            Button("Trust") { prompter.answer(true) }
            Button("Cancel", role: .cancel) { prompter.answer(false) }
        } message: { prompt in
            Text(
                "This is the first connection to \(prompt.hostLabel). Its \(prompt.keyType) host key is:\n\n\(prompt.fingerprint)\n\nTo check it, run ssh-keygen -lf on the server's /etc/ssh/ssh_host_*_key.pub files."
            )
        }
    }
}

extension View {
    func hostKeyPrompt(_ prompter: HostKeyPrompter) -> some View {
        modifier(HostKeyPromptModifier(prompter: prompter))
    }
}
