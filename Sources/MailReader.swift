import AppKit
import Carbon
import CoreGraphics

enum MailAccessError: Error {
    case denied
    case unavailable
}

struct MailSelection: Equatable {
    let count: Int
    let firstID: Int
    let lastID: Int

    static let empty = Self(count: 0, firstID: 0, lastID: 0)
    var singleID: Int? { count == 1 ? firstID : nil }
}

struct MailMessageChoice: Identifiable {
    let id: Int
    let index: Int
    let subject: String
    let sender: String
    let date: Date?
}

@MainActor
struct MailReader {
    static let bundleID = "com.apple.mail"
    private let selection = load("Selection")
    private let message = load("Message")

    func selectedMessages() throws -> MailSelection {
        let result = try run(selection)
        guard result.numberOfItems == 3,
              let count = result.atIndex(1)?.int32Value,
              let first = result.atIndex(2)?.int32Value,
              let last = result.atIndex(3)?.int32Value else { throw MailAccessError.unavailable }
        return MailSelection(count: Int(count), firstID: Int(first), lastID: Int(last))
    }

    func selectedChoices() throws -> [MailMessageChoice] {
        let result = try run(message, handler: "listchoices")
        return (0..<result.numberOfItems).compactMap { offset in
            let index = offset + 1
            guard let row = result.atIndex(index), let id = row.atIndex(1)?.int32Value else { return nil }
            return MailMessageChoice(id: Int(id), index: index, subject: row.atIndex(2)?.stringValue ?? "",
                                     sender: row.atIndex(3)?.stringValue ?? "", date: row.atIndex(4)?.dateValue)
        }
    }

    func selectedMessage(at index: Int = 1, expecting id: Int) throws -> MailMessage? {
        let result = try run(message, handler: "readmessage", arguments: [index, id])
        guard result.numberOfItems == 3, result.atIndex(1)?.int32Value == Int32(exactly: id) else { return nil }
        let body = MailMessageSource.body(from: result.atIndex(3)?.stringValue ?? "")
        mailTranslateLog.notice("Decoded the selected Mail source (body present: \(!body.isEmpty, privacy: .public)).")
        return MailMessage(id: id, subject: result.atIndex(2)?.stringValue ?? "", body: body)
    }

    static func window(for pid: pid_t) -> CGRect? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]],
              let primary = NSScreen.screens.first else { return nil }
        for window in list where window[kCGWindowOwnerPID as String] as? Int == Int(pid)
            && window[kCGWindowLayer as String] as? Int == 0 {
            guard let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  rect.width >= 280, rect.height >= 250 else { continue }
            return CGRect(x: rect.minX, y: primary.frame.maxY - rect.maxY,
                          width: rect.width, height: rect.height)
        }
        return nil
    }

    private static func load(_ name: String) -> NSAppleScript? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "scpt") else { return nil }
        return NSAppleScript(contentsOf: url, error: nil)
    }

    private func run(_ script: NSAppleScript?, handler: String? = nil, arguments: [Int] = []) throws -> NSAppleEventDescriptor {
        guard let script else { throw MailAccessError.unavailable }
        var failure: NSDictionary?
        let result: NSAppleEventDescriptor
        if let handler {
            let event = NSAppleEventDescriptor(eventClass: AEEventClass(kASAppleScriptSuite),
                                               eventID: AEEventID(kASSubroutineEvent),
                                               targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
                                               transactionID: AETransactionID(kAnyTransactionID))
            let parameters = NSAppleEventDescriptor.list()
            for (offset, value) in arguments.enumerated() {
                guard let integer = Int32(exactly: value) else { throw MailAccessError.unavailable }
                parameters.insert(NSAppleEventDescriptor(int32: integer), at: offset + 1)
            }
            event.setParam(NSAppleEventDescriptor(string: handler), forKeyword: AEKeyword(keyASSubroutineName))
            event.setParam(parameters, forKeyword: keyDirectObject)
            result = script.executeAppleEvent(event, error: &failure)
        } else {
            result = script.executeAndReturnError(&failure)
        }
        if let code = failure?[NSAppleScript.errorNumber] as? Int {
            if code == -1743 || code == -1744 { throw MailAccessError.denied }
            throw MailAccessError.unavailable
        }
        if failure != nil { throw MailAccessError.unavailable }
        return result
    }
}
