import AppKit

final class BotSettingsController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let tokenField = NSTextField()
    private let enabledCheck = NSButton()
    private let fallbackField = NSTextField()
    private let rulesTextView = NSTextView()
    private let aiCheck = NSButton()
    private let endpointField = NSTextField()
    private let modelField = NSTextField()
    private let apiKeyField = NSSecureTextField()
    private let promptField = NSTextField()
    private(set) var result: BotConfig?

    private init(config: BotConfig) {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 640),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        super.init()
        window.title = "Trả lời tự động (Zalo Bot)"
        window.isReleasedWhenClosed = false
        window.delegate = self
        build(config)
    }

    static func present(config: BotConfig) -> BotConfig? {
        let controller = BotSettingsController(config: config)
        controller.run()
        return controller.result
    }

    private func run() {
        NSApp.activate(ignoringOtherApps: true)
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(tokenField)
        _ = NSApp.runModal(for: window)
        window.orderOut(nil)
        window.delegate = nil
    }

    private func makeLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.textColor = .secondaryLabelColor
        label.font = NSFont.systemFont(ofSize: 12)
        return label
    }

    private func build(_ config: BotConfig) {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 16, right: 20)

        let title = NSTextField(labelWithString: "Trả lời tự động (Zalo Bot)")
        title.font = NSFont.boldSystemFont(ofSize: 16)

        tokenField.stringValue = config.token
        tokenField.placeholderString = "Ví dụ: 123456789:abc123xyz"
        tokenField.font = NSFont.systemFont(ofSize: 13)

        enabledCheck.setButtonType(.switch)
        enabledCheck.title = "Bật trả lời tự động"
        enabledCheck.state = config.enabled ? .on : .off

        fallbackField.stringValue = config.fallback
        fallbackField.placeholderString = "Tin nhắn trả lời khi không khớp từ khóa và không có AI"
        fallbackField.font = NSFont.systemFont(ofSize: 13)

        let rulesLabel = makeLabel("Quy tắc từ khóa — mỗi dòng: từ khóa 1, từ khóa 2 => câu trả lời")
        let rulesScroll = NSScrollView()
        rulesScroll.hasVerticalScroller = true
        rulesScroll.borderType = .bezelBorder
        rulesScroll.translatesAutoresizingMaskIntoConstraints = false
        rulesTextView.isEditable = true
        rulesTextView.isRichText = false
        rulesTextView.font = NSFont.systemFont(ofSize: 13)
        rulesTextView.isVerticallyResizable = true
        rulesTextView.isHorizontallyResizable = false
        rulesTextView.autoresizingMask = [.width]
        rulesTextView.textContainer?.widthTracksTextView = true
        rulesTextView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        rulesTextView.string = BotSupport.rulesToText(config.rules)
        rulesScroll.documentView = rulesTextView
        rulesScroll.heightAnchor.constraint(equalToConstant: 140).isActive = true

        aiCheck.setButtonType(.switch)
        aiCheck.title = "Dùng AI khi không khớp từ khóa (OpenAI-compatible)"
        aiCheck.state = config.ai.enabled ? .on : .off

        endpointField.stringValue = config.ai.endpoint
        endpointField.placeholderString = "https://api.openai.com/v1"
        endpointField.font = NSFont.systemFont(ofSize: 13)

        modelField.stringValue = config.ai.model
        modelField.placeholderString = "gpt-4o-mini"
        modelField.font = NSFont.systemFont(ofSize: 13)

        apiKeyField.stringValue = config.ai.apiKey
        apiKeyField.font = NSFont.systemFont(ofSize: 13)

        let modelColumn = NSStackView(views: [makeLabel("Model"), modelField])
        modelColumn.orientation = .vertical
        modelColumn.alignment = .leading
        modelColumn.spacing = 4
        let keyColumn = NSStackView(views: [makeLabel("API Key"), apiKeyField])
        keyColumn.orientation = .vertical
        keyColumn.alignment = .leading
        keyColumn.spacing = 4
        let modelRow = NSStackView(views: [modelColumn, keyColumn])
        modelRow.orientation = .horizontal
        modelRow.alignment = .top
        modelRow.spacing = 12
        modelRow.distribution = .fillEqually
        modelField.widthAnchor.constraint(equalTo: modelColumn.widthAnchor).isActive = true
        apiKeyField.widthAnchor.constraint(equalTo: keyColumn.widthAnchor).isActive = true

        promptField.stringValue = config.ai.systemPrompt
        promptField.font = NSFont.systemFont(ofSize: 13)

        let cancelButton = NSButton(title: "Hủy", target: self, action: #selector(cancel))
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        let saveButton = NSButton(title: "Lưu", target: self, action: #selector(save))
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [spacer, cancelButton, saveButton])
        buttons.orientation = .horizontal
        buttons.spacing = 10
        buttons.distribution = .fill

        let views: [NSView] = [
            title,
            makeLabel("Bot Token"), tokenField, enabledCheck,
            makeLabel("Tin nhắn trả lời mặc định"), fallbackField,
            rulesLabel, rulesScroll,
            aiCheck,
            makeLabel("Endpoint"), endpointField,
            modelRow,
            makeLabel("System prompt"), promptField,
            buttons,
        ]
        for view in views { stack.addArrangedSubview(view) }
        for view in stack.arrangedSubviews {
            if view === title { continue }
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 560, height: 600))
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        window.contentView = container
        container.layoutSubtreeIfNeeded()
        let fitted = stack.fittingSize.height
        window.setContentSize(NSSize(width: 560, height: max(420, fitted)))
    }

    private func warn(_ text: String) {
        NSSound.beep()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Trả lời tự động"
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    @objc private func save() {
        let token = tokenField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let enabled = enabledCheck.state == .on
        if enabled && token.isEmpty {
            warn("Hãy nhập Bot Token trước khi bật trả lời tự động.")
            window.makeFirstResponder(tokenField)
            return
        }
        let aiEnabled = aiCheck.state == .on
        let endpoint = endpointField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = modelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if aiEnabled && (endpoint.isEmpty || model.isEmpty) {
            warn("Cần nhập Endpoint và Model để dùng AI.")
            window.makeFirstResponder(endpointField)
            return
        }
        let rules: [BotRule]
        do {
            rules = try BotSupport.parseRules(rulesTextView.string)
        } catch {
            warn("Quy tắc từ khóa lỗi: \(error.localizedDescription)")
            window.makeFirstResponder(rulesTextView)
            return
        }
        let ai = BotAI(
            enabled: aiEnabled,
            endpoint: endpoint,
            model: model,
            apiKey: apiKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            systemPrompt: promptField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        result = BotConfig(
            enabled: enabled,
            token: token,
            rules: rules,
            fallback: fallbackField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            ai: ai
        )
        NSApp.stopModal(withCode: .OK)
    }

    @objc private func cancel() {
        result = nil
        NSApp.stopModal(withCode: .cancel)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        cancel()
        return false
    }
}
