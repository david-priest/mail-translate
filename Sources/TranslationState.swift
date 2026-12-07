import Foundation
import Combine
import OSLog
@preconcurrency import Translation

let mailTranslateLog = Logger(subsystem: "local.mail-translate", category: "workflow")

struct TranslationJob: Identifiable {
    let id = UUID()
    let message: MailMessage?
}

struct TranslatedMessage {
    let subject: String
    let body: String

    var plainText: String { [subject, body].filter { !$0.isEmpty }.joined(separator: "\n\n") }
}

@MainActor
final class TranslationState: ObservableObject {
    static let japanese = Locale.Language(identifier: "ja")
    static let english = Locale.Language(identifier: "en")

    @Published var message: MailMessage?
    @Published var choices: [MailMessageChoice] = []
    @Published var result: TranslatedMessage?
    @Published var job: TranslationJob?
    @Published var status: String?
    @Published var showsOriginal = false
    @Published var allowsRetry = false
    @Published var isBusy = false
    @Published var bodyUnavailable = false
    @Published var copiedTranslation = false
    private var cache: [(MailMessage, TranslatedMessage)] = []
    private var runningJobID: UUID?

    func receive(_ message: MailMessage) {
        reset()
        self.message = message
        guard message.containsKanaOrKanji else {
            showsOriginal = true
            status = "No Japanese characters found in this message."
            return
        }

        if let hit = cached(message) {
            result = hit
        } else {
            job = TranslationJob(message: message)
            isBusy = true
        }
    }

    func prepareJapanese() {
        reset()
        status = "Preparing Japanese and English on this Mac…"
        isBusy = true
        job = TranslationJob(message: nil)
    }

    func showStatus(_ text: String, retry: Bool = false) {
        reset()
        status = text
        allowsRetry = retry
    }

    func showChoices(_ choices: [MailMessageChoice]) {
        reset()
        self.choices = choices
    }

    func reset() {
        job = nil
        runningJobID = nil
        message = nil
        choices = []
        result = nil
        status = nil
        showsOriginal = false
        allowsRetry = false
        isBusy = false
        bodyUnavailable = false
        copiedTranslation = false
    }

    func pretranslate(_ message: MailMessage) async {
        guard message.containsKanaOrKanji, cached(message) == nil else { return }
        let readiness = await LanguageAvailability().status(from: Self.japanese, to: Self.english)
        guard readiness == .installed, !Task.isCancelled else { return }
        let session = TranslationSession(installedSource: Self.japanese, target: Self.english)
        guard let result = try? await Self.translate(message, with: session), !Task.isCancelled else { return }
        remember(message, result)
    }

    func run(_ job: TranslationJob, with session: TranslationSession) async {
        guard self.job?.id == job.id, runningJobID != job.id else { return }
        runningJobID = job.id
        do {
            if let message = job.message {
                let result = try await Self.translate(message, with: session)
                guard self.job?.id == job.id, !Task.isCancelled else { return }
                self.result = result
                remember(message, result)
                mailTranslateLog.notice("Translation completed.")
                if message.id < 0 {
                    let english = result.body.count > 30 && !result.body.containsKanaOrKanji
                        && !result.subject.containsKanaOrKanji && result.body != message.body
                    mailTranslateLog.notice("Japanese fixture translated into English: \(english, privacy: .public).")
                }
            } else {
                try await session.prepareTranslation()
                guard self.job?.id == job.id, !Task.isCancelled else { return }
                status = "Japanese and English have been enabled. Open a Japanese email in Mail to translate it."
                mailTranslateLog.notice("Japanese language preparation completed.")
            }
        } catch {
            guard self.job?.id == job.id, !Task.isCancelled else { return }
            showsOriginal = job.message != nil
            switch error {
            case TranslationError.unsupportedSourceLanguage, TranslationError.unsupportedLanguagePairing:
                status = "Japanese-to-English translation is unavailable in Apple Translation."
            case TranslationError.notInstalled:
                status = "Download the translation languages when macOS asks, then retry."
                allowsRetry = true
            default:
                status = "Apple Translation couldn’t finish. Try again."
                allowsRetry = true
            }
            let failure = error as NSError
            mailTranslateLog.error("Translation failed (\(failure.domain, privacy: .public), \(failure.code, privacy: .public)).")
        }
        isBusy = false
        self.job = nil
        runningJobID = nil
    }

    private func cached(_ message: MailMessage) -> TranslatedMessage? {
        guard let hit = cache.lastIndex(where: { $0.0 == message }) else { return nil }
        let entry = cache.remove(at: hit)
        cache.append(entry)
        return entry.1
    }

    private func remember(_ message: MailMessage, _ result: TranslatedMessage) {
        cache.removeAll { $0.0 == message }
        cache.append((message, result))
        if cache.count > 12 { cache.removeFirst() }
    }

    private nonisolated static func translate(_ message: MailMessage, with session: TranslationSession) async throws -> TranslatedMessage {
        let bodyParts = TranslationPart.split(message.body)
        let subjectParts = TranslationPart.split(message.subject)
        let parts = subjectParts + bodyParts
        var translated = parts.map { $0.text + $0.separator }
        // Keep the number of queued segments bounded for long mail threads.
        for start in stride(from: 0, to: parts.count, by: 12) {
            try Task.checkCancellation()
            let end = min(start + 12, parts.count)
            let japaneseParts = (start..<end).filter { parts[$0].text.containsKanaOrKanji }
            guard !japaneseParts.isEmpty else { continue }
            let requests = japaneseParts.map { index in
                TranslationSession.Request(sourceText: parts[index].text, clientIdentifier: String(index))
            }
            let responses = try await session.translations(from: requests)
            var received = Set<Int>()
            for response in responses {
                guard let id = response.clientIdentifier, let index = Int(id), japaneseParts.contains(index),
                      !response.targetText.isEmpty else { continue }
                translated[index] = response.targetText + parts[index].separator
                received.insert(index)
            }
            guard received.count == japaneseParts.count else { throw TranslationError.internalError }
        }
        return TranslatedMessage(subject: translated.prefix(subjectParts.count).joined(),
                                 body: translated.dropFirst(subjectParts.count).joined())
    }
}
