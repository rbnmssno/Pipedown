import Foundation

/// The permission to take other apps' sound ("System Audio Recording Only" in System Settings).
///
/// Without it the system hands over silence while still keeping the app away from the speakers, so
/// an app must never be tapped before the answer is yes. macOS has no public call that tells the
/// answer, so the system's own permission library is asked; if a future macOS drops these calls the
/// answer counts as yes and the system asks by itself on the first use.
enum Capture {
    enum State { case granted, denied, undecided }

    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int32
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void

    private static let library = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)
    private static let preflight = library.flatMap { dlsym($0, "TCCAccessPreflight") }.map { unsafeBitCast($0, to: Preflight.self) }
    private static let ask = library.flatMap { dlsym($0, "TCCAccessRequest") }.map { unsafeBitCast($0, to: Request.self) }
    private static let service = "kTCCServiceAudioCapture" as CFString
    private static var asking = false

    static var state: State {
        guard let preflight else { return .granted }
        switch preflight(service, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .undecided
        }
    }

    /// Shows the system's question once; `done` runs on the main queue with the answer.
    static func request(_ done: @escaping (Bool) -> Void) {
        guard let ask else { return done(true) }
        guard !asking else { return }
        asking = true
        ask(service, nil) { granted in
            DispatchQueue.main.async {
                asking = false
                done(granted)
            }
        }
    }
}
