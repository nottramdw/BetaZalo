import Foundation

enum BotError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text):
            return text
        }
    }
}

enum BotSupport {
    static func parseRules(_ text: String) throws -> [BotRule] {
        var rules: [BotRule] = []
        for (index, raw) in text.components(separatedBy: .newlines).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            guard let range = line.range(of: "=>") else {
                throw BotError.message("Dòng \(index + 1) thiếu dấu =>")
            }
            let left = String(line[..<range.lowerBound])
            let reply = String(line[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            let keywords = left.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if keywords.isEmpty {
                throw BotError.message("Dòng \(index + 1) chưa có từ khóa")
            }
            if reply.isEmpty {
                throw BotError.message("Dòng \(index + 1) chưa có câu trả lời")
            }
            rules.append(BotRule(keywords: keywords, reply: reply))
        }
        return rules
    }

    static func rulesToText(_ rules: [BotRule]) -> String {
        rules.map { "\($0.keywords.joined(separator: ", ")) => \($0.reply)" }.joined(separator: "\n")
    }
}

final class StopToken {
    private let lock = NSLock()
    private var stopped = false

    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
    }

    var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }
}

final class BotService {
    static let shared = BotService()

    private let lock = NSLock()
    private var token: StopToken?

    func apply(_ config: BotConfig) {
        stop()
        let token = config.token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard config.enabled, !token.isEmpty else {
            writeLog("Bot: đang tắt")
            return
        }
        let stopToken = StopToken()
        lock.lock()
        self.token = stopToken
        lock.unlock()
        Thread.detachNewThread {
            BotEngine.run(config, stop: stopToken)
        }
    }

    func stop() {
        lock.lock()
        let current = token
        token = nil
        lock.unlock()
        current?.stop()
    }
}

private final class ResponseBox {
    var value: Result<(Int, Data), Error>?
}

enum BotEngine {
    static let apiBase = "https://bot-api.zaloplatforms.com"
    static let pollTimeout = 25
    static let maxReplyChars = 2000
    static let maxInputChars = 4000
    static let seenLimit = 500

    static func postJSON(url: URL, body: [String: Any], headers: [String: String] = [:], timeout: TimeInterval) throws -> (Int, Data) {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
        let box = ResponseBox()
        let semaphore = DispatchSemaphore(value: 0)
        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            if let error = error {
                box.value = .failure(error)
            } else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                box.value = .success((status, data ?? Data()))
            }
            semaphore.signal()
        }
        task.resume()
        semaphore.wait()
        guard let value = box.value else {
            throw BotError.message("Không nhận được phản hồi")
        }
        return try value.get()
    }

    static func zaloCall(token: String, method: String, body: [String: Any], timeout: TimeInterval) throws -> Any {
        guard let url = URL(string: "\(apiBase)/bot\(token)/\(method)") else {
            throw BotError.message("Bot Token không hợp lệ")
        }
        let (status, data) = try postJSON(url: url, body: body, timeout: timeout)
        guard let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw BotError.message("\(method): phản hồi không phải JSON (HTTP \(status))")
        }
        let ok = dict["ok"] as? Bool ?? false
        guard status == 200, ok else {
            let description = dict["description"] as? String ?? "không rõ"
            let code = (dict["error_code"] as? NSNumber)?.intValue ?? 0
            throw BotError.message("\(method): \(description) (mã \(code), HTTP \(status))")
        }
        return dict["result"] ?? NSNull()
    }

    static func sleepInterruptible(_ stop: StopToken, seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while !stop.isStopped && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    static func run(_ config: BotConfig, stop: StopToken) {
        let token = config.token.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty { return }
        do {
            let me = try zaloCall(token: token, method: "getMe", body: [:], timeout: 20)
            if let dict = me as? [String: Any], let name = dict["account_name"] as? String {
                writeLog("Bot: đã kết nối @\(name)")
            }
        } catch {
            writeLog("Bot: không lấy được thông tin bot: \(error.localizedDescription)")
        }
        if stop.isStopped { return }
        do {
            _ = try zaloCall(token: token, method: "deleteWebhook", body: [:], timeout: 20)
        } catch {
            writeLog("Bot: bỏ webhook lỗi: \(error.localizedDescription)")
        }
        writeLog("Bot: bắt đầu lắng nghe tin nhắn")
        var seen = Set<Int64>()
        var order: [Int64] = []
        var lastError = ""
        while !stop.isStopped {
            do {
                let result = try zaloCall(token: token, method: "getUpdates", body: ["timeout": pollTimeout], timeout: TimeInterval(pollTimeout + 20))
                lastError = ""
                if stop.isStopped { break }
                if let update = result as? [String: Any] {
                    handleUpdate(config, token: token, update: update, seen: &seen, order: &order, stop: stop)
                }
            } catch {
                if stop.isStopped { break }
                let message = error.localizedDescription
                if message != lastError {
                    writeLog("Bot: \(message)")
                    lastError = message
                }
                sleepInterruptible(stop, seconds: 5)
            }
        }
        writeLog("Bot: đã dừng")
    }

    static func handleUpdate(_ config: BotConfig, token: String, update: [String: Any], seen: inout Set<Int64>, order: inout [Int64], stop: StopToken) {
        let event = update["event_name"] as? String ?? ""
        if event != "message.text.received" { return }
        guard let message = update["message"] as? [String: Any] else { return }
        var messageId: Int64 = 0
        if let number = message["message_id"] as? NSNumber {
            messageId = number.int64Value
        } else if let text = message["message_id"] as? String {
            messageId = Int64(text) ?? 0
        }
        if messageId != 0 {
            if seen.contains(messageId) { return }
            seen.insert(messageId)
            order.append(messageId)
            if order.count > seenLimit {
                let old = order.removeFirst()
                seen.remove(old)
            }
        }
        if let sender = message["from"] as? [String: Any], sender["is_bot"] as? Bool == true { return }
        guard let text = (message["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
        guard let chat = message["chat"] as? [String: Any], let chatId = chat["id"], !(chatId is NSNull) else { return }
        guard let reply = buildReply(config, text: text) else { return }
        let trimmed = String(reply.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxReplyChars))
        if trimmed.isEmpty || stop.isStopped { return }
        do {
            _ = try zaloCall(token: token, method: "sendMessage", body: ["chat_id": chatId, "text": trimmed], timeout: 30)
            writeLog("Bot: đã gửi trả lời cho tin \(messageId)")
        } catch {
            writeLog("Bot: gửi trả lời lỗi: \(error.localizedDescription)")
        }
    }

    static func buildReply(_ config: BotConfig, text: String) -> String? {
        let lower = text.lowercased()
        for rule in config.rules {
            if rule.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            let matched = rule.keywords.contains { keyword in
                let key = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return !key.isEmpty && lower.contains(key)
            }
            if matched { return rule.reply }
        }
        if config.ai.enabled {
            let endpoint = config.ai.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            let model = config.ai.model.trimmingCharacters(in: .whitespacesAndNewlines)
            if !endpoint.isEmpty && !model.isEmpty {
                do {
                    let answer = try askAI(config.ai, text: text)
                    if !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        return answer
                    }
                    writeLog("Bot: AI trả lời rỗng")
                } catch {
                    writeLog("Bot: AI lỗi: \(error.localizedDescription)")
                }
            }
        }
        if config.fallback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return nil
        }
        return config.fallback
    }

    static func askAI(_ ai: BotAI, text: String) throws -> String {
        var base = ai.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        let full = base.hasSuffix("/chat/completions") ? base : base + "/chat/completions"
        guard let url = URL(string: full) else {
            throw BotError.message("Endpoint AI không hợp lệ")
        }
        let key = ai.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).filter { $0 != "\r" && $0 != "\n" }
        var headers: [String: String] = [:]
        if !key.isEmpty {
            headers["Authorization"] = "Bearer \(key)"
        }
        var messages: [[String: String]] = []
        let systemPrompt = ai.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !systemPrompt.isEmpty {
            messages.append(["role": "system", "content": systemPrompt])
        }
        messages.append(["role": "user", "content": String(text.prefix(maxInputChars))])
        let body: [String: Any] = [
            "model": ai.model.trimmingCharacters(in: .whitespacesAndNewlines),
            "messages": messages,
            "max_tokens": 512,
        ]
        let (status, data) = try postJSON(url: url, body: body, headers: headers, timeout: 70)
        let json = try? JSONSerialization.jsonObject(with: data)
        guard (200...299).contains(status) else {
            let errorMessage = ((json as? [String: Any])?["error"] as? [String: Any])?["message"] as? String ?? "không rõ"
            throw BotError.message("HTTP \(status): \(errorMessage)")
        }
        guard let dict = json as? [String: Any],
              let choices = dict["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw BotError.message("phản hồi AI không hợp lệ")
        }
        return content.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
