import AppKit

/// Apple Events sent straight to an app, with no AppleScript in between: nothing is compiled, no
/// text has to be escaped, and it is safe off the main thread.
enum AE {
    enum Failure: Error {
        /// The user has not allowed Pipedown to control the app.
        case notPermitted
        /// The app answered with an error of its own.
        case app(Int, String)
        case other(Int)
    }

    static func code(_ text: String) -> FourCharCode {
        text.utf8.reduce(0) { $0 << 8 | FourCharCode($1) }
    }

    /// Asks macOS whether Pipedown may control the app, showing the system's question the first time.
    /// Blocks until the user has answered, so never on the main thread.
    static func permitted(_ pid: pid_t) -> Bool {
        let target = NSAppleEventDescriptor(processIdentifier: pid)
        return AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true) == noErr
    }

    static func send(to pid: pid_t, _ eventClass: String, _ eventID: String, direct: NSAppleEventDescriptor? = nil,
                     _ parameters: [String: NSAppleEventDescriptor] = [:], timeout: TimeInterval = 2) -> Result<NSAppleEventDescriptor, Failure> {
        let event = NSAppleEventDescriptor(eventClass: code(eventClass), eventID: code(eventID),
                                           targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
                                           returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        if let direct { event.setParam(direct, forKeyword: keyDirectObject) }
        for (keyword, value) in parameters { event.setParam(value, forKeyword: code(keyword)) }
        do {
            let reply = try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: timeout)
            if let number = reply.paramDescriptor(forKeyword: keyErrorNumber)?.int32Value, number != 0 {
                if number == errAEEventNotPermitted { return .failure(.notPermitted) }
                return .failure(.app(Int(number), reply.paramDescriptor(forKeyword: keyErrorString)?.stringValue ?? ""))
            }
            return .success(reply.paramDescriptor(forKeyword: keyDirectObject) ?? NSAppleEventDescriptor.null())
        } catch {
            let number = (error as NSError).code
            return .failure(number == Int(errAEEventNotPermitted) ? .notPermitted : .other(number))
        }
    }

    // MARK: - Naming things inside an app

    private static func specifier(_ kind: String, form: String, _ data: NSAppleEventDescriptor, in container: NSAppleEventDescriptor?) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: code(kind)), forKeyword: code("want"))
        record.setDescriptor(NSAppleEventDescriptor(enumCode: code(form)), forKeyword: code("form"))
        record.setDescriptor(data, forKeyword: code("seld"))
        record.setDescriptor(container ?? NSAppleEventDescriptor.null(), forKeyword: code("from"))
        return record.coerce(toDescriptorType: code("obj ")) ?? record
    }

    /// The `index`-th element of a kind, counted from 1.
    static func element(_ kind: String, _ index: Int, in container: NSAppleEventDescriptor? = nil) -> NSAppleEventDescriptor {
        specifier(kind, form: "indx", NSAppleEventDescriptor(int32: Int32(index)), in: container)
    }

    /// The element with that identifier.
    static func element(_ kind: String, id: Int, in container: NSAppleEventDescriptor? = nil) -> NSAppleEventDescriptor {
        specifier(kind, form: "ID  ", NSAppleEventDescriptor(int32: Int32(id)), in: container)
    }

    /// Every element of a kind.
    static func every(_ kind: String, in container: NSAppleEventDescriptor? = nil) -> NSAppleEventDescriptor {
        var all = code("all ")
        return specifier(kind, form: "indx", NSAppleEventDescriptor(descriptorType: code("abso"), bytes: &all, length: 4) ?? .null(), in: container)
    }

    static func property(_ name: String, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        specifier("prop", form: "prop", NSAppleEventDescriptor(typeCode: code(name)), in: container)
    }

    /// Reads something from the app: the standard "get" event.
    static func get(_ what: NSAppleEventDescriptor, from pid: pid_t) -> Result<NSAppleEventDescriptor, Failure> {
        send(to: pid, "core", "getd", direct: what)
    }
}

extension NSAppleEventDescriptor {
    /// The items of a list, or the value itself when the app answered with a single one.
    var items: [NSAppleEventDescriptor] {
        guard descriptorType == typeAEList else { return descriptorType == typeNull ? [] : [self] }
        return (1...max(1, numberOfItems)).compactMap { numberOfItems == 0 ? nil : atIndex($0) }
    }
}
