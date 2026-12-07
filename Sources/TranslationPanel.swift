import AppKit
import QuartzCore
import SwiftUI
import Translation

final class TranslationWindow: NSPanel {
    fileprivate weak var resizeGrip: ReaderResizeHandle.GripView?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class TranslationPanel {
    private static let defaultWidth: CGFloat = 620
    private let window: TranslationWindow
    private let chip: TranslationWindow
    private let dismiss: () -> Void
    private var preferredSize: CGSize?
    private var mouseMonitors: [Any] = []

    var isResizing: Bool { window.resizeGrip != nil }

    init(state: TranslationState, dismiss: @escaping () -> Void, retry: @escaping () -> Void,
         reveal: @escaping () -> Void, choose: @escaping (MailMessageChoice) -> Void) {
        self.dismiss = dismiss
        window = TranslationWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.defaultWidth, height: 570),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel, .closable],
            backing: .buffered, defer: false
        )
        window.title = "Mail Translate"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.standardWindowButton(.closeButton)?.isHidden = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.isFloatingPanel = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isMovable = false
        window.sharingType = .none
        window.collectionBehavior = [.canJoinAllApplications, .canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        chip = TranslationWindow(contentRect: CGRect(x: 0, y: 0, width: 104, height: 36),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: PanelView(state: state, dismiss: dismiss, retry: retry, choose: choose) {
            [weak self] size in self?.preferredSize = size
        })

        chip.isFloatingPanel = true
        chip.hidesOnDeactivate = false
        chip.isMovable = false
        chip.isOpaque = false
        chip.backgroundColor = .clear
        chip.hasShadow = false
        chip.collectionBehavior = window.collectionBehavior
        chip.contentView = NSHostingView(rootView:
            Button(action: reveal) {
                Label("Translate", systemImage: "character.bubble")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
                    .overlay { Capsule().strokeBorder(.quaternary) }
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Translate Japanese into English")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        )
    }

    func show(beside mailFrame: CGRect?) {
        guard !isResizing else { return }
        hideButton()
        let screen = mailFrame.flatMap { screen(for: $0) } ?? NSScreen.main
        if let screen {
            let visible = screen.visibleFrame.insetBy(dx: 10, dy: 9)
            let intersected = mailFrame?.insetBy(dx: 8, dy: 8).intersection(visible) ?? visible
            let bounds = intersected.isNull ? visible : intersected
            let top = bounds.maxY - (mailFrame == nil ? 45 : min(82, bounds.height * 0.16))
            let width = preferredSize.map { min($0.width, bounds.maxX - visible.minX) }
                ?? min(Self.defaultWidth, max(360, bounds.width * 0.62), bounds.width)
            let height = preferredSize.map { min($0.height, top - visible.minY) }
                ?? min(690, max(100, top - bounds.minY))
            let frame = CGRect(x: bounds.maxX - width, y: top - height, width: width, height: height)
            if window.frame != frame { window.setFrame(frame, display: true) }
        }
        if !window.isVisible {
            window.orderFrontRegardless()
            monitorOutsideClicks()
        }
    }

    func hide() {
        mouseMonitors.forEach(NSEvent.removeMonitor)
        mouseMonitors.removeAll()
        window.resizeGrip?.stopTracking()
        if window.isVisible { window.orderOut(nil) }
    }

    private func monitorOutsideClicks() {
        guard mouseMonitors.isEmpty else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        let global = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            self?.dismissFromOutside()
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            if let self, event.window !== self.window { self.dismissFromOutside() }
            return event
        }
        mouseMonitors = [global, local].compactMap { $0 }
    }

    private func dismissFromOutside() {
        guard window.isVisible, window.attachedSheet == nil else { return }
        dismiss()
    }

    func showButton(in mail: CGRect) {
        guard let screen = screen(for: mail) else { return }
        let size = chip.frame.size
        let visible = screen.visibleFrame
        let origin = CGPoint(x: max(visible.minX, min(mail.maxX - 15, visible.maxX - 8) - size.width),
                             y: max(visible.minY, min(mail.maxY - 77, visible.maxY - size.height)))
        if chip.frame.origin != origin { chip.setFrameOrigin(origin) }
        if !chip.isVisible { chip.orderFrontRegardless() }
    }

    func hideButton() {
        if chip.isVisible { chip.orderOut(nil) }
    }

    private func screen(for frame: CGRect) -> NSScreen? {
        NSScreen.screens.max { overlap($0, with: frame) < overlap($1, with: frame) }
    }

    private func overlap(_ screen: NSScreen, with frame: CGRect) -> CGFloat {
        let intersection = screen.frame.intersection(frame)
        return intersection.isNull ? 0 : intersection.width * intersection.height
    }
}

private struct PanelView: View {
    @ObservedObject var state: TranslationState
    let dismiss: () -> Void
    let retry: () -> Void
    let choose: (MailMessageChoice) -> Void
    let didResize: (CGSize) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "translate")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                Text("Mail Translate")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                if let result = state.result {
                    Button {
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        state.copiedTranslation = pasteboard.setString(result.plainText, forType: .string)
                    } label: {
                        Label(state.copiedTranslation ? "Copied" : "Copy",
                              systemImage: state.copiedTranslation ? "checkmark" : "doc.on.doc")
                    }
                    .controlSize(.small)
                    .help("Copy the English subject and message")
                }
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Hide translation for this message")
                .accessibilityLabel("Hide translation")
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 17)
            .padding(.vertical, 10)

            if let message = state.message {
                messageHeader
                Divider()
                messageContent(message)
            } else if !state.choices.isEmpty {
                Divider()
                messageChoices
            } else {
                Divider()
                emptyContent
            }

            HStack {
                Image(systemName: "arrow.up.right.and.arrow.down.left")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 22)
                    .overlay { ReaderResizeHandle(didResize: didResize) }
                    .help("Drag to resize the translation reader")
                    .accessibilityHidden(true)
                Spacer()
            }
            .padding(.leading, 3)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .background {
            if let job = state.job {
                Color.clear
                    .frame(width: 1, height: 1)
                    .translationTask(source: TranslationState.japanese, target: TranslationState.english) { session in
                        await state.run(job, with: session)
                    }
                    .id(job.id)
            }
        }
    }

    private var messageHeader: some View {
        HStack(spacing: 12) {
            Text("Japanese → English")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            if state.result != nil {
                Picker("Reading version", selection: $state.showsOriginal) {
                    Text("English").tag(false)
                    Text("Original").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 166)
            } else if state.isBusy {
                Button(state.showsOriginal ? "Show English" : "Show Original") {
                    state.showsOriginal.toggle()
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 11)
        .padding(.top, 2)
    }

    private func messageContent(_ message: MailMessage) -> some View {
        let subject = state.showsOriginal ? message.subject : state.result?.subject ?? ""
        let body = state.showsOriginal ? message.body : state.result?.body ?? ""
        return ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                if let status = state.status {
                    statusRow(status)
                }
                if state.isBusy && !state.showsOriginal {
                    statusRow("Translating on this Mac…")
                }
                if !subject.isEmpty {
                    Text(verbatim: subject)
                        .font(.system(size: 21, weight: .semibold))
                        .textSelection(.enabled)
                        .accessibilityAddTraits(.isHeader)
                }
                if !body.isEmpty {
                    Text(verbatim: body)
                        .font(.system(size: 15))
                        .lineSpacing(4)
                        .textSelection(.enabled)
                }
                if state.bodyUnavailable {
                    Text("Mail didn’t provide any body text for this message.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(19)
        }
        .id(message.id)
    }

    private var emptyContent: some View {
        VStack(alignment: .leading) {
            statusRow(state.status ?? "Select one message in Mail.")
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(19)
    }

    private var messageChoices: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Choose a message to translate")
                    .font(.headline)
                ForEach(state.choices) { choice in
                    Button {
                        choose(choice)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(choice.subject.isEmpty ? "(No subject)" : choice.subject)
                                .fontWeight(.medium)
                            HStack {
                                Text(choice.sender).lineLimit(1)
                                Spacer()
                                if let date = choice.date {
                                    Text(date.formatted(date: .abbreviated, time: .shortened))
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(9)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(19)
        }
    }

    private func statusRow(_ status: String) -> some View {
        HStack(alignment: .center, spacing: 8) {
            if state.isBusy { ProgressView().controlSize(.small) }
            Text(status)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            if state.allowsRetry { Button("Retry", action: retry).controlSize(.small) }
        }
    }
}

private struct ReaderResizeHandle: NSViewRepresentable {
    let didResize: (CGSize) -> Void

    func makeNSView(context: Context) -> GripView { GripView() }

    func updateNSView(_ view: GripView, context: Context) {
        view.didResize = didResize
    }

    final class GripView: NSView {
        var didResize: ((CGSize) -> Void)?
        private var dragStart: (point: CGPoint, frame: CGRect, limit: CGRect)?
        private var pendingFrame: CGRect?
        private var displayLink: CADisplayLink?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .frameResize(position: .bottomLeft, directions: .all))
        }

        override func mouseDown(with event: NSEvent) {
            guard let window = window as? TranslationWindow, let screen = window.screen else { return }
            stopTracking()
            dragStart = (window.convertPoint(toScreen: event.locationInWindow), window.frame,
                         screen.visibleFrame.insetBy(dx: 10, dy: 9))
            window.resizeGrip = self
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window, let frame = resizeFrame(for: event) else { return }
            pendingFrame = frame
            if displayLink == nil {
                let link = window.displayLink(target: self, selector: #selector(updateResizeFrame(_:)))
                displayLink = link
                link.add(to: .main, forMode: .common)
            }
        }

        override func mouseUp(with event: NSEvent) {
            if let window, let start = dragStart, displayLink != nil {
                pendingFrame = resizeFrame(for: event)
                applyPendingFrame()
                if window.frame.size != start.frame.size { didResize?(window.frame.size) }
            }
            stopTracking()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== window { stopTracking() }
            super.viewWillMove(toWindow: newWindow)
        }

        private func resizeFrame(for event: NSEvent) -> CGRect? {
            guard let window, let start = dragStart else { return nil }
            let pointer = window.convertPoint(toScreen: event.locationInWindow)
            let maxWidth = start.frame.maxX - start.limit.minX
            let maxHeight = start.frame.maxY - start.limit.minY
            let width = min(maxWidth, max(320, (start.frame.width + start.point.x - pointer.x).rounded()))
            let height = min(maxHeight, max(235, (start.frame.height + start.point.y - pointer.y).rounded()))
            guard width > 0, height > 0 else { return nil }
            return CGRect(x: start.frame.maxX - width, y: start.frame.maxY - height, width: width, height: height)
        }

        @objc private func updateResizeFrame(_ link: CADisplayLink) {
            applyPendingFrame()
        }

        private func applyPendingFrame() {
            guard let frame = pendingFrame else { return }
            pendingFrame = nil
            guard let window, window.frame != frame else { return }
            window.setFrame(frame, display: false)
        }

        fileprivate func stopTracking() {
            displayLink?.invalidate()
            displayLink = nil
            pendingFrame = nil
            dragStart = nil
            if let window = window as? TranslationWindow, window.resizeGrip === self {
                window.resizeGrip = nil
            }
        }
    }
}
