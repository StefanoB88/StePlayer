#if os(iOS)
import MetricKit
import os
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Orientation lock used by the player (landscape on iPhone).
    static var orientationLock: UIInterfaceOrientationMask = .allButUpsideDown

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        DiagnosticsRecorder.shared.start()
        KeyboardDismiss.install()
        // Scrolling a list/scroll view also lowers the keyboard (e.g. scrolling search results).
        UIScrollView.appearance().keyboardDismissMode = .onDrag
        return true
    }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        #if DEBUG
        if let mask = Self.demoPadOrientation { return mask }
        #endif
        return UIDevice.current.userInterfaceIdiom == .pad ? .all : Self.orientationLock
    }

    #if DEBUG
    /// Development only: set by `STEPLAYER_DEMO_LANDSCAPE=1|0` on iPad (see `demoForcePadOrientation`).
    static var demoPadOrientation: UIInterfaceOrientationMask?

    /// Development only: turns an iPad simulator to landscape. `simctl` cannot rotate a simulator and the
    /// iPhone path (`lockOrientation`) is phone-only, so the iPad window is restricted to landscape and
    /// asked to rotate: layout checks of iPad landscape without touching the Simulator app.
    /// iPadOS refuses programmatic rotation for an app that supports multitasking (UISceneErrorDomain 101,
    /// "windowing mode does not allow…"): for the check, install a copy of the debug build with
    /// `UIRequiresFullScreen = YES` added to its Info.plist (PlistBuddy + `codesign --force --sign -`).
    /// `landscape: false` (`STEPLAYER_DEMO_LANDSCAPE=0`) turns it back to portrait.
    @MainActor static func demoForcePadOrientation(landscape: Bool) {
        guard UIDevice.current.userInterfaceIdiom == .pad, let scene = windowScene else { return }
        let mask: UIInterfaceOrientationMask = landscape ? .landscapeRight : .portrait
        demoPadOrientation = mask
        var vc = scene.keyWindow?.rootViewController
        while let current = vc {
            current.setNeedsUpdateOfSupportedInterfaceOrientations()
            vc = current.presentedViewController
        }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { error in
            print("STEPLAYER_DEMO_LANDSCAPE (iPad): \(error.localizedDescription) (needs UIRequiresFullScreen, see above)")
        }
    }
    #endif

    /// Background URLSession wake-up for finished downloads.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        BackgroundDownloadEngine.backgroundCompletionHandler = completionHandler
    }

    private static var windowScene: UIWindowScene? { UIApplication.shared.connectedScenes.first as? UIWindowScene }

    /// iPhone: the interface is already landscape.
    @MainActor static var isLandscape: Bool { windowScene?.effectiveGeometry.interfaceOrientation.isLandscape ?? false }

    /// iPhone: turns the interface to landscape BEFORE the player is presented. During a presentation UIKit
    /// only accepts the current orientation, so a rotation requested from inside the player was refused
    /// (logged) and the player showed one portrait frame. Returns once the window is landscape (≤ ~0.6 s).
    @MainActor static func rotateForPlayer() async {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        if isLandscape { orientationLock = .landscape; return } // keep the current side, just lock it
        lockOrientation(.landscape, rotateTo: .landscapeRight)
        for _ in 0..<40 where !isLandscape {
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    /// Inside the player: lock to landscape; ask for a rotation only if the interface isn't landscape yet
    /// (a player not opened through `AppModel.play`), never for a side change during the presentation.
    @MainActor static func lockPlayerOrientation() {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        if isLandscape { orientationLock = .landscape } else { lockOrientation(.landscape, rotateTo: .landscapeRight) }
    }

    static func lockOrientation(_ mask: UIInterfaceOrientationMask, rotateTo orientation: UIInterfaceOrientationMask? = nil) {
        orientationLock = mask
        guard UIDevice.current.userInterfaceIdiom == .phone,
              let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        // The view controllers must learn the new mask BEFORE the geometry request, otherwise the request is
        // checked against the old one and refused (e.g. back to portrait after the landscape-only player).
        var vc = scene.keyWindow?.rootViewController
        while let current = vc {
            current.setNeedsUpdateOfSupportedInterfaceOrientations()
            vc = current.presentedViewController
        }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientation ?? mask)) { _ in }
    }
}

/// Crash and hang diagnostics with Apple's MetricKit only: nothing is sent anywhere. iOS hands over the
/// diagnostic reports of earlier runs (crashes, hangs, CPU and disk-write exceptions); each one is written
/// as JSON to Library/Caches/Diagnostics (the newest ten are kept) and summarised in one log line, so a
/// problem seen on a device can be read later from the app container or the Console. iOS only: tvOS has no
/// MetricKit.
final class DiagnosticsRecorder: NSObject, MXMetricManagerSubscriber {
    static let shared = DiagnosticsRecorder()
    private static let keep = 10
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.steplayer.app", category: "diagnostics")

    func start() { MXMetricManager.shared.add(self) }

    /// Called by the system on a background queue.
    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let fm = FileManager.default
        guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let folder = caches.appendingPathComponent("Diagnostics", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        // The names sort by arrival (seconds since 1970, then the position in this delivery): the cap below
        // needs no file dates.
        let stamp = Int(Date().timeIntervalSince1970)
        for (index, payload) in payloads.enumerated() {
            let name = String(format: "diagnostics-%010d-%02d.json", stamp, index)
            let crashes = payload.crashDiagnostics?.count ?? 0
            let hangs = payload.hangDiagnostics?.count ?? 0
            let cpu = payload.cpuExceptionDiagnostics?.count ?? 0
            let disk = payload.diskWriteExceptionDiagnostics?.count ?? 0
            log.notice("MetricKit diagnostics: \(crashes) crashes, \(hangs) hangs, \(cpu) CPU exceptions, \(disk) disk-write exceptions (\(name, privacy: .public))")
            try? payload.jsonRepresentation().write(to: folder.appendingPathComponent(name), options: .atomic)
        }
        let saved = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".json") }.sorted()
        for old in saved.dropLast(Self.keep) { try? fm.removeItem(at: folder.appendingPathComponent(old)) }
    }
}
#endif
