import AppKit
import ServiceManagement

@main
@MainActor
final class MailTranslateApp: NSObject, NSApplicationDelegate {
    private let reader = MailReader()
    private let state = TranslationState()
    private let preview = CommandLine.arguments.contains("--preview")
    private let defaults = UserDefaults.standard
    private var statusItem: NSStatusItem?
    private var timer: Timer?
    private var selection = MailSelection.empty
    private var currentMessage: MailMessage?
    private var selectionChangedAt = Date.distantPast
    private var triedAutomaticRead = false
    private var wantsPanel = false
    private var preparation: Task<Void, Never>?
    private var accessDenied = false
    private var confirmedMailAccess = false
    private var setupOpen = false
    private var sampleIndex = 1
    private var lastMailFrame: CGRect?
    private lazy var panel = TranslationPanel(
        state: state,
        dismiss: { [weak self] in self?.dismiss() },
        retry: { [weak self] in self?.retry() },
        reveal: { [weak self] in self?.showCurrent() },
        choose: { [weak self] in self?.showChosenMessage($0) }
    )

    private var automatic: Bool { defaults.bool(forKey: "prepareTranslationsAutomatically") }

    static func main() {
        if CommandLine.arguments.contains("--self-test") {
            runSelfTests()
            return
        }
        let app = NSApplication.shared
        let delegate = MailTranslateApp()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "translate", accessibilityDescription: "Mail Translate")
                ?? NSImage(systemSymbolName: "character.bubble", accessibilityDescription: "Mail Translate")
            button.toolTip = "Mail Translate"
        }
        statusItem = item
        refreshMenu()

        if preview {
            showSample()
        } else {
            let timer = Timer(timeInterval: 0.55, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
            tick()
        }
        mailTranslateLog.notice("Mail Translate launched (preview: \(self.preview, privacy: .public)).")
    }

    private func refreshMenu() {
        let menu = NSMenu()
        if preview {
            menu.addItem(item("Next Sample Message", #selector(showSample)))
        } else {
            menu.addItem(item("Show Current Message", #selector(showCurrent)))
            let auto = item("Prepare Translations Automatically", #selector(toggleAutomatic))
            auto.state = automatic ? .on : .off
            menu.addItem(auto)
        }
        menu.addItem(item("Set Up Japanese", #selector(prepareJapanese)))
        if !preview {
            let login = item("Open at Login", #selector(toggleLogin))
            login.state = SMAppService.mainApp.status == .enabled ? .on : .off
            menu.addItem(login)
            if accessDenied { menu.addItem(item("Open Automation Settings", #selector(openAutomationSettings))) }
        }
        menu.addItem(.separator())
        menu.addItem(item("Quit Mail Translate", #selector(quit)))
        statusItem?.menu = menu
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func tick() {
        if setupOpen || (wantsPanel && panel.isResizing) { return }
        guard let front = NSWorkspace.shared.frontmostApplication else { return }
        if front.processIdentifier == ProcessInfo.processInfo.processIdentifier { return }
        guard front.bundleIdentifier == MailReader.bundleID,
              let frame = MailReader.window(for: front.processIdentifier) else {
            if wantsPanel { dismiss() }
            panel.hideButton()
            preparation?.cancel()
            return
        }
        lastMailFrame = frame
        if !accessDenied { readSelection(showExplicitly: false) }
        if wantsPanel { panel.show(beside: frame) }
        else if selection.count > 0 { panel.showButton(in: frame) }
        else { panel.hideButton() }
    }

    private func readSelection(showExplicitly: Bool) {
        do {
            let snapshot = try reader.selectedMessages()
            if !confirmedMailAccess {
                confirmedMailAccess = true
                mailTranslateLog.notice("Read the selection from Apple Mail.")
            }
            if accessDenied {
                accessDenied = false
                refreshMenu()
            }

            if selection != snapshot {
                selection = snapshot
                if snapshot.count > 1 {
                    mailTranslateLog.notice("Mail returned a selection of \(snapshot.count, privacy: .public) messages.")
                }
                currentMessage = nil
                preparation?.cancel()
                triedAutomaticRead = false
                selectionChangedAt = Date()
                wantsPanel = false
                panel.hide()
                state.reset()
            }
            guard snapshot.count > 0 else {
                if showExplicitly {
                    state.showStatus("Select one message in the Mail message list.")
                    wantsPanel = true
                }
                return
            }

            if showExplicitly {
                preparation?.cancel()
                if let id = snapshot.singleID {
                    let message = try currentMessage ?? reader.selectedMessage(expecting: id)
                    if let message, !message.body.isEmpty { currentMessage = message }
                    display(message)
                } else {
                    let choices = try reader.selectedChoices()
                    if choices.count == snapshot.count,
                       choices.first?.id == snapshot.firstID, choices.last?.id == snapshot.lastID {
                        state.showChoices(choices)
                        wantsPanel = true
                    } else {
                        display(nil)
                    }
                }
            } else if let id = snapshot.singleID, automatic && currentMessage == nil && !triedAutomaticRead
                        && Date().timeIntervalSince(selectionChangedAt) >= 0.7 {
                triedAutomaticRead = true
                if let message = try reader.selectedMessage(expecting: id), !message.body.isEmpty {
                    currentMessage = message
                    prepare(message)
                }
            }
        } catch MailAccessError.denied {
            if !accessDenied {
                mailTranslateLog.notice("macOS withheld permission to read the Mail selection.")
            }
            accessDenied = true
            refreshMenu()
            state.showStatus("Allow Mail Translate to control Mail in System Settings → Privacy & Security → Automation, then retry.", retry: true)
            wantsPanel = true
        } catch {
            if showExplicitly {
                state.showStatus("Mail couldn’t provide the selected message. Try again.", retry: true)
                wantsPanel = true
            }
        }
    }

    private func showChosenMessage(_ choice: MailMessageChoice) {
        do {
            display(try reader.selectedMessage(at: choice.index, expecting: choice.id))
        } catch {
            state.showStatus("Mail couldn’t provide the selected message. Try again.", retry: true)
        }
    }

    private func display(_ message: MailMessage?) {
        wantsPanel = true
        if let message {
            state.receive(message)
            state.bodyUnavailable = message.body.isEmpty
        } else {
            state.showStatus("The selected message changed. Try again.", retry: true)
        }
    }

    @objc private func showCurrent() {
        setupOpen = false
        guard let mail = NSRunningApplication.runningApplications(withBundleIdentifier: MailReader.bundleID).first,
              let frame = MailReader.window(for: mail.processIdentifier) else {
            setupOpen = true
            state.showStatus("Open Mail and select one message in the message list.")
            panel.show(beside: nil)
            return
        }
        lastMailFrame = frame
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier != MailReader.bundleID {
            _ = mail.activate()
        }
        let wasDenied = accessDenied
        readSelection(showExplicitly: true)
        if accessDenied && wasDenied {
            openAutomationSettings()
        }
        if wantsPanel { panel.show(beside: frame) }
    }

    @objc private func toggleAutomatic() {
        defaults.set(!automatic, forKey: "prepareTranslationsAutomatically")
        if automatic {
            triedAutomaticRead = false
            if let currentMessage, !wantsPanel { prepare(currentMessage) }
            tick()
        } else {
            preparation?.cancel()
        }
        refreshMenu()
    }

    private func prepare(_ message: MailMessage) {
        preparation?.cancel()
        preparation = Task { [state] in
            do { try await Task.sleep(for: .milliseconds(350)) }
            catch { return }
            await state.pretranslate(message)
        }
    }

    @objc private func prepareJapanese() {
        setupOpen = true
        state.prepareJapanese()
        panel.show(beside: lastMailFrame)
    }

    @objc private func showSample() {
        state.receive(.sample(sampleIndex))
        sampleIndex = sampleIndex == 1 ? 2 : 1
        panel.show(beside: nil)
    }

    private func retry() {
        if setupOpen { prepareJapanese() }
        else if preview { showSample() }
        else { showCurrent() }
    }

    private func dismiss() {
        if setupOpen {
            setupOpen = false
            selection = .empty
        }
        wantsPanel = false
        panel.hide()
        state.reset()
    }

    @objc private func openAutomationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Automation") else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() }
            else { try service.register() }
        } catch {
            setupOpen = true
            state.showStatus("Couldn’t change Open at Login. You can manage it in System Settings → General → Login Items & Extensions.")
            panel.show(beside: lastMailFrame)
        }
        refreshMenu()
    }

    @objc private func quit() { NSApplication.shared.terminate(nil) }

    private static func runSelfTests() {
        let englishMessage = MailMessage(id: 0, subject: "Order confirmation", body: "Thank you for your order.")
        let forward = MailMessage(id: 1, subject: "Fwd: Order update",
                                  body: String(repeating: "Forwarding this update. ", count: 120) + "\n\n会議資料")
        precondition(MailMessage.sample().containsKanaOrKanji && "ｶﾀｶﾅ".containsKanaOrKanji)
        let state = TranslationState()
        let mixedChoices = [
            MailMessageChoice(id: 31, index: 1, subject: "Meeting update 会議", sender: "Sample sender", date: nil),
            MailMessageChoice(id: 32, index: 2, subject: "Re: Meeting update", sender: "Sample recipient", date: nil)
        ]
        precondition(MailSelection(count: 2, firstID: 31, lastID: 32).singleID == nil)
        precondition(MailSelection(count: 1, firstID: 31, lastID: 31).singleID == 31)
        state.showChoices(mixedChoices)
        precondition(state.choices.map(\.id) == [31, 32] && state.job == nil)
        state.receive(englishMessage)
        precondition(state.choices.isEmpty && state.job == nil && state.showsOriginal)
        state.receive(forward)
        precondition(state.job?.message == forward && TranslationState.japanese.languageCode?.identifier == "ja")
        let text = String(repeating: "お荷物の状況をお知らせします。\n\n👩🏽‍🔬 Details here.\n", count: 160)
        let parts = TranslationPart.split(text)
        precondition(parts.count > 1 && parts.allSatisfy { $0.text.count <= 1500 })
        precondition(parts.map { $0.text + $0.separator }.joined() == text)
        precondition(TranslationPart.split("").isEmpty)
        precondition(MailMessage(id: 0, subject: "  Test ", body: "First\r\nSecond\rThird\u{fffc}").body == "First\nSecond\nThird")
        let quotedPrintable = "Content-Type: text/plain; charset=UTF-8\r\nContent-Transfer-Encoding: quoted-printable\r\n"
            + "\r\n=E3=81=82=\r\n=E3=81=84"
        precondition(MailMessageSource.body(from: quotedPrintable) == "あい")
        let reservationText = "予約が終了しました。\nご利用ありがとうございました。"
        let projectedUTF8 = String(String.UnicodeScalarView(reservationText.utf8.map { UnicodeScalar($0) }))
        let utf8Header = "Content-Type: text/plain; charset=UTF-8\r\nContent-Transfer-Encoding: 8bit\r\n\r\n"
        precondition(projectedUTF8 != reservationText)
        precondition(MailMessageSource.body(from: utf8Header + projectedUTF8) == reservationText)
        precondition(MailMessageSource.body(from: "Content-Type: text/plain\n\n" + projectedUTF8) == reservationText)
        precondition(MailMessageSource.body(from: utf8Header + reservationText) == reservationText)
        precondition(MailMessageSource.body(from: utf8Header + "Café déjà vu") == "Café déjà vu")
        let htmlHeader = "Content-Type: text/html; charset=UTF-8\nContent-Transfer-Encoding: 8bit\n\n"
        precondition(MailMessageSource.body(from: htmlHeader + "<p>\(projectedUTF8)</p>")
                     == reservationText.replacingOccurrences(of: "\n", with: " "))
        let encodedProjection = Data(projectedUTF8.utf8).base64EncodedString()
        precondition(MailMessageSource.body(from: "Content-Type: text/plain; charset=UTF-8\n"
                     + "Content-Transfer-Encoding: base64\n\n" + encodedProjection) == reservationText)
        let legacyText = "Delivery update\n荷物を発送しました。\n詳細をご確認ください。"
        let jis = String(decoding: legacyText.data(using: .iso2022JP)!, as: UTF8.self)
        let legacyHeader = "Content-Type: text/plain; charset=ISO-2022-JP\r\nContent-Transfer-Encoding: 7bit\r\n\r\n"
        precondition(jis.contains("\u{001b}$"))
        precondition(MailMessageSource.body(from: legacyHeader + jis) == legacyText)
        precondition(MailMessageSource.body(from: legacyHeader + jis.replacingOccurrences(of: "\u{001b}", with: "")) == legacyText)
        precondition(MailMessageSource.body(from: legacyHeader + legacyText) == legacyText)
        precondition(TranslatedMessage(subject: "Delivery update", body: "Your parcel has shipped.").plainText
                     == "Delivery update\n\nYour parcel has shipped.")
        let html = """
            <html><head><title>Invisible title</title></head><body>
            <p>配送 &amp; 受け取り</p><p>明日お届けします。<br>ご確認ください。</p>
            <script>hidden()</script><img src="https://example.invalid/pixel">
            </body></html>
            """
        let base64 = Data(html.utf8).base64EncodedString()
        let multipart = """
            Content-Type: multipart/mixed;
             boundary="outer"

            --outer
            Content-Type: text/plain; name="attachment.txt"
            Content-Disposition: attachment

            Attachment content
            --outer
            Content-Type: multipart/alternative; boundary=inner

            --inner
            Content-Type: text/plain

            Plain alternative
            --inner
            Content-Type: text/html; charset=utf-8
            Content-Transfer-Encoding: base64

            \(base64)
            --inner--
            --outer--
            """
        let decoded = MailMessageSource.body(from: multipart)
        precondition(decoded == "配送 & 受け取り\n明日お届けします。\nご確認ください。", "Unexpected multipart message text")
        precondition(MailMessageSource.body(from: "From: sender@example.invalid\n\nOrdinary text") == "Ordinary text")
        precondition(MailMessageSource.body(from: "Content-Type: application/pdf\n\nAttachment").isEmpty)
        print("Mail translation text and message source checks passed.")
    }
}
