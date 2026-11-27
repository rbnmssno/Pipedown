import AppKit
import os

/// Development output and a few lines in the system log
/// (`/usr/bin/log show --predicate 'subsystem == "app.pipedown.Pipedown"' --last 10m --style compact`).
enum Log {
    private static let logger = Logger(subsystem: "app.pipedown.Pipedown", category: "app")
    static var echo = CommandLine.arguments.contains("--log")

    static func debug(_ message: @autoclosure () -> String) {
        guard echo else { return }
        FileHandle.standardError.write(Data((message() + "\n").utf8))
    }

    static func note(_ message: String) {
        logger.notice("\(message, privacy: .public)")
        debug(message)
    }

    static func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
        debug("error: " + message)
    }
}

/// A cancellable one-shot timer on the main queue.
final class OneShot {
    private var item: DispatchWorkItem?

    var isPending: Bool { item != nil }

    func schedule(after delay: TimeInterval, _ block: @escaping () -> Void) {
        item?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.item = nil
            block()
        }
        item = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, delay), execute: work)
    }

    func cancel() {
        item?.cancel()
        item = nil
    }

    deinit { item?.cancel() }
}

extension Comparable {
    func clamped(_ low: Self, _ high: Self) -> Self { min(max(self, low), high) }
}

/// Command-line switches for development.
enum Args {
    static func has(_ flag: String) -> Bool { CommandLine.arguments.contains(flag) }

    static func value(_ flag: String) -> String? {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: flag), i + 1 < a.count else { return nil }
        return a[i + 1]
    }
}
