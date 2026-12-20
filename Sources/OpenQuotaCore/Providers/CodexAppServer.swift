import Foundation
import CoreFoundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

public struct CodexAccountRead: Sendable {
    public let planType: String?
    public let email: String?
    public let rateLimits: Data

    public init(planType: String?, email: String? = nil, rateLimits: Data) {
        self.planType = planType
        self.email = email
        self.rateLimits = rateLimits
    }
}

public enum CodexExecutableResolver {
    public static func resolve(
        preferredPath: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL? {
        if let preferredPath {
            guard preferredPath.hasPrefix("/") else { return nil }
            return FileManager.default.isExecutableFile(atPath: preferredPath)
                ? URL(fileURLWithPath: preferredPath).standardizedFileURL : nil
        }
        for directory in searchDirectories(environment: environment, homeDirectory: homeDirectory) {
            let candidate = URL(fileURLWithPath: directory).appendingPathComponent("codex")
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate.standardizedFileURL
            }
        }
        return nil
    }

    static func searchDirectories(environment: [String: String], homeDirectory: URL) -> [String] {
        let pathDirectories = (environment["PATH"] ?? "")
            .split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        // GUI apps inherit launchd's minimal PATH, so also try the usual
        // install locations for npm, bun, pnpm, Volta, nvm and Homebrew.
        let home = homeDirectory.path
        let fileManager = FileManager.default
        let nvmVersions = homeDirectory.appendingPathComponent(".nvm/versions/node").path
        let nvmBins = ((try? fileManager.contentsOfDirectory(atPath: nvmVersions)) ?? [])
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            .map { "\(nvmVersions)/\($0)/bin" }
        let directories = pathDirectories + [
            "\(home)/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.npm-global/bin",
            "\(home)/.bun/bin",
            "\(home)/.volta/bin",
            "\(home)/Library/pnpm",
            "\(home)/.local/share/pnpm",
            "\(home)/.cargo/bin",
        ] + nvmBins + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        var seen = Set<String>()
        return directories.filter { seen.insert($0).inserted }
    }

    static func launchEnvironment(
        executable: URL,
        codexHome: URL,
        environment: [String: String]
    ) -> [String: String] {
        var result = environment
        // npm's Codex entrypoint uses /usr/bin/env node. Resolving codex alone
        // is not enough when launchd omitted its runtime's bin directory.
        let directories = [
            executable.deletingLastPathComponent().path,
            executable.resolvingSymlinksInPath().deletingLastPathComponent().path,
        ] + searchDirectories(environment: environment, homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
        var seen = Set<String>()
        result["PATH"] = directories.filter { seen.insert($0).inserted }.joined(separator: ":")
        result.removeValue(forKey: "OPENAI_API_KEY")
        result.removeValue(forKey: "CODEX_API_KEY")
        result.removeValue(forKey: "OPENAI_BASE_URL")
        result["CODEX_HOME"] = codexHome.path
        return result
    }
}

public struct CodexUsageProvider: UsageProvider {
    public let id = "codex"
    public let displayName = "Codex"
    public let dashboardURL = URL(string: "https://chatgpt.com/codex/settings/usage")

    private let connections: [SubscriptionConnection]
    private let store: SubscriptionConnectionStore
    private let executablePath: String?
    private let environment: [String: String]

    public init(
        connections: [SubscriptionConnection],
        store: SubscriptionConnectionStore,
        executablePath: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.connections = connections.filter { $0.kind == .codexAppServer }
        self.store = store
        self.executablePath = executablePath
        self.environment = environment
    }

    public func accounts() async throws -> [AccountDescriptor] {
        connections.map { connection in
            AccountDescriptor(
                account: AccountIdentity(
                    providerID: id,
                    id: connection.accountID,
                    label: connection.label),
                source: .configFile)
        }
    }

    public func refresh(account: AccountDescriptor) async throws -> UsageSnapshot {
        guard let connection = connections.first(where: {
            $0.accountID == account.account.id
        }) else {
            throw ProviderError.notLoggedIn
        }
        let storedExecutable = try store.codexExecutable(for: connection)
        guard let executable = CodexExecutableResolver.resolve(
            preferredPath: storedExecutable?.path ?? executablePath,
            environment: environment) else {
            throw ProviderError.cliUnavailable(Localized.text("Codex CLI was not found", "Fant ikke Codex CLI"))
        }
        let home = try store.codexHome(for: connection)
        let accountRead = try await CodexAppServerClient.readAccount(
            executable: executable,
            codexHome: home,
            environment: environment)
        var identity = account.account
        identity.plan = accountRead.planType
        identity.email = accountRead.email ?? identity.email
        return try CodexUsageMapping.snapshot(
            result: accountRead.rateLimits,
            account: identity)
    }
}

public enum CodexAppServerClient {
    public static func readAccount(
        executable: URL,
        codexHome: URL,
        timeout: TimeInterval = 30,
        requestTimeout: TimeInterval = 30,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) async throws -> CodexAccountRead {
        try await run(
            executable: executable,
            codexHome: codexHome,
            timeout: min(timeout, 30),
            requestTimeout: min(requestTimeout, 30),
            environment: environment) { session in
            try session.initialize()
            var account = try session.request(
                method: "account/read",
                params: ["refreshToken": false])
            // Give Codex one chance to recover its own session in this home.
            // Never retry malformed replies or switch account types.
            if let reply = account as? [String: Any], reply["account"] is NSNull,
               reply["requiresOpenaiAuth"] as? Bool == true {
                account = try session.request(method: "account/read", params: ["refreshToken": true])
            }
            let accountInfo = try chatGPTAccount(from: account)
            let limits = try session.request(
                method: "account/rateLimits/read",
                params: [:])
            let data = try JSONSerialization.data(withJSONObject: limits, options: [.sortedKeys])
            return CodexAccountRead(planType: accountInfo.planType, email: accountInfo.email, rateLimits: data)
        }
    }

    public static func readActivity(executable: URL, codexHome: URL) async throws -> CodexActivity {
        try await run(executable: executable, codexHome: codexHome, timeout: 30, requestTimeout: 15,
                      environment: ProcessInfo.processInfo.environment) { session in
            try session.initialize()
            let account = try chatGPTAccount(from: session.request(method: "account/read", params: ["refreshToken": false]))
            let usage = try session.request(method: "account/usage/read")
            let owner = account.email.map { AccountIdentity.makeID(providerID: "codex", identityKey: $0.lowercased()) }
            return try CodexActivity.decode(JSONSerialization.data(withJSONObject: usage, options: [.fragmentsAllowed]),
                                            owner: owner)
        }
    }

    public static func login(
        executable: URL,
        codexHome: URL,
        timeout: TimeInterval = 180,
        requestTimeout: TimeInterval = 30,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        openAuthURL: @escaping @Sendable (URL) -> Void
    ) async throws -> String? {
        try await run(
            executable: executable,
            codexHome: codexHome,
            timeout: min(timeout, 180),
            requestTimeout: min(requestTimeout, 30),
            environment: environment) { session in
            try session.initialize()
            let response = try session.request(
                method: "account/login/start",
                params: ["type": "chatgpt"])
            guard let object = response as? [String: Any],
                  let loginID = object["loginId"] as? String,
                  !loginID.isEmpty,
                  let rawURL = object["authUrl"] as? String,
                  let authURL = validatedAuthURL(rawURL) else {
                throw ProviderError.badResponse(Localized.text("Invalid Codex sign-in response", "Ugyldig påloggingssvar fra Codex"))
            }
            session.setLoginID(loginID)
            openAuthURL(authURL)
            guard try session.waitForLoginCompletion(loginID: loginID) else {
                throw ProviderError.badResponse(Localized.text("ChatGPT sign-in was not completed", "ChatGPT-påloggingen ble ikke fullført"))
            }
            let account = try session.request(
                method: "account/read",
                params: ["refreshToken": false])
            return try chatGPTAccount(from: account).planType
        }
    }

    private static func chatGPTAccount(from result: Any) throws -> (planType: String?, email: String?, type: String) {
        if let reply = result as? [String: Any], reply["account"] is NSNull {
            if reply["requiresOpenaiAuth"] as? Bool == false {
                throw ProviderError.cliUnavailable(Localized.text(
                    "This Codex provider does not use ChatGPT. Check the selected CLI and provider.",
                    "Denne Codex-leverandøren bruker ikke ChatGPT. Sjekk valgt CLI og leverandør."))
            }
            throw ProviderError.signInRequired(Localized.text(
                "Codex found no signed-in account. Reconnect with ChatGPT.",
                "Codex fant ingen pålogget konto. Koble til ChatGPT på nytt."))
        }
        guard let object = result as? [String: Any],
              let account = object["account"] as? [String: Any],
              let type = account["type"] as? String else {
            throw ProviderError.cliUnavailable(Localized.text(
                "Codex returned incomplete account details. Retry or check the Codex CLI version.",
                "Codex returnerte ufullstendig kontoinformasjon. Prøv igjen eller sjekk versjonen av Codex CLI."))
        }
        guard type == "chatgpt" else {
            throw ProviderError.signInRequired(Localized.text("Sign in with ChatGPT to use subscription limits", "Logg inn med ChatGPT for å se abonnementsgrensene"))
        }
        return (account["planType"] as? String, account["email"] as? String, type)
    }

    private static func validatedAuthURL(_ value: String) -> URL? {
        guard let components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(),
              host == "auth.openai.com" || host == "chatgpt.com",
              components.user == nil, components.password == nil,
              let url = components.url else {
            return nil
        }
        return url
    }

    private static func run<T: Sendable>(
        executable: URL,
        codexHome: URL,
        timeout: TimeInterval,
        requestTimeout: TimeInterval,
        environment: [String: String],
        operation: @escaping @Sendable (CodexAppServerSession) throws -> T
    ) async throws -> T {
        let session = CodexAppServerSession(
            executable: executable,
            codexHome: codexHome,
            timeout: timeout,
            requestTimeout: requestTimeout,
            environment: environment)
        let cancellation = CodexSessionCancellation()
        return try await withTaskCancellationHandler {
            do {
                return try await Task.detached {
                    cancellation.install(session)
                    defer {
                        session.close()
                        cancellation.clear(session)
                    }
                    try session.start()
                    return try operation(session)
                }.value
            } catch {
                if Task.isCancelled { throw CancellationError() }
                throw error
            }
        } onCancel: {
            cancellation.cancel()
        }
    }
}

private final class CodexSessionCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var session: CodexAppServerSession?
    private var cancelled = false

    func install(_ session: CodexAppServerSession) {
        lock.lock()
        if cancelled {
            lock.unlock()
            session.cancel()
            return
        }
        self.session = session
        lock.unlock()
    }

    func clear(_ session: CodexAppServerSession) {
        lock.lock()
        if self.session === session { self.session = nil }
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let session = self.session
        lock.unlock()
        session?.cancel()
    }
}

private final class CodexAppServerSession: @unchecked Sendable {
    private static let maxBytes = 1_048_576
    private let lock = NSLock()
    private let writeLock = NSLock()
    private let terminationLock = NSLock()
    private let executable: URL
    private let codexHome: URL
    private let deadline: Date
    private let requestTimeout: TimeInterval
    private let environment: [String: String]
    private let process = Process()
    private let inputPipe = Pipe()
    private let outputPipe = Pipe()
    private let errorPipe = Pipe()
    private var inputFD: Int32 = -1
    private var outputFD: Int32 = -1
    private var errorFD: Int32 = -1
    private var errorBuffer = Data()
    private var processStarted = false
    private var closed = false
    private var cancelled = false
    private var closedHandles = Set<ObjectIdentifier>()
    private var loginID: String?
    private var nextID = 1
    private var totalOutput = 0
    private var lineBuffer = Data()
    private var earlyNotifications: [[String: Any]] = []

    init(
        executable: URL,
        codexHome: URL,
        timeout: TimeInterval,
        requestTimeout: TimeInterval,
        environment: [String: String]
    ) {
        self.executable = executable
        self.codexHome = codexHome
        self.deadline = Date().addingTimeInterval(timeout)
        self.requestTimeout = requestTimeout
        self.environment = environment
    }

    func start() throws {
        if isCancelled { throw CancellationError() }
        signal(SIGPIPE, SIG_IGN)
        process.executableURL = executable
        process.arguments = ["app-server", "-c", "cli_auth_credentials_store=\"file\""]
        process.currentDirectoryURL = codexHome
        process.environment = CodexExecutableResolver.launchEnvironment(
            executable: executable, codexHome: codexHome, environment: environment)
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        do {
            try process.run()
        } catch {
            closePipes()
            throw ProviderError.cliUnavailable(Localized.text(
                "Could not launch Codex. Choose an executable Codex CLI and check that its installation and account directory are accessible.",
                "Kunne ikke starte Codex. Velg en kjørbar Codex CLI og sjekk at installasjonen og kontomappen er tilgjengelige."))
        }
        _ = setpgid(process.processIdentifier, process.processIdentifier)
        closeHandle(inputPipe.fileHandleForReading)
        closeHandle(outputPipe.fileHandleForWriting)
        closeHandle(errorPipe.fileHandleForWriting)
        inputFD = inputPipe.fileHandleForWriting.fileDescriptor
        outputFD = outputPipe.fileHandleForReading.fileDescriptor
        errorFD = errorPipe.fileHandleForReading.fileDescriptor
        let flags = fcntl(outputFD, F_GETFL)
        if flags >= 0 { _ = fcntl(outputFD, F_SETFL, flags | O_NONBLOCK) }
        let errorFlags = fcntl(errorFD, F_GETFL)
        if errorFlags >= 0 { _ = fcntl(errorFD, F_SETFL, errorFlags | O_NONBLOCK) }
        lock.lock()
        processStarted = true
        lock.unlock()
        if isCancelled {
            terminate()
            throw CancellationError()
        }
    }

    func initialize() throws {
        _ = try request(
            method: "initialize",
            params: ["clientInfo": [
                "name": "openquota",
                "title": "OpenQuota",
                "version": "0.1.0",
            ]],
            id: 0)
        try send(["jsonrpc": "2.0", "method": "initialized"])
    }

    func request(method: String, params: [String: Any]? = nil, id: Int? = nil) throws -> Any {
        let requestID: Int
        if let id {
            requestID = id
        } else {
            lock.lock()
            requestID = nextID
            nextID += 1
            lock.unlock()
        }
        let responseDeadline = min(deadline, Date().addingTimeInterval(requestTimeout))
        var request: [String: Any] = ["jsonrpc": "2.0", "id": requestID, "method": method]
        request["params"] = params
        try send(request, timeout: requestTimeout)
        while true {
            let message = try readMessage(until: responseDeadline)
            if let method = message["method"] as? String {
                if method == "account/login/completed" {
                    try bufferNotification(message)
                } else if message["id"] != nil {
                    try rejectServerRequest(id: message["id"]!)
                }
                continue
            }
            guard numericID(message["id"]) == requestID else { continue }
            if let error = message["error"] {
                // Decode only explicit status codes. Diagnostics may contain account data.
                switch (error as? [String: Any])?["code"] as? Int {
                case 401, 403:
                    throw ProviderError.signInRequired(Localized.text(
                        "Codex rejected this sign-in. Reconnect with ChatGPT.",
                        "Codex avviste denne påloggingen. Koble til ChatGPT på nytt."))
                case 429: throw ProviderError.rateLimited(retryAfter: nil)
                case -32601:
                    throw ProviderError.cliUnavailable(Localized.text(
                        "This Codex CLI lacks the requested method. Check the selected CLI version.",
                        "Denne Codex CLI-en mangler den forespurte metoden. Sjekk valgt CLI-versjon."))
                default: break
                }
                throw ProviderError.badResponse(Localized.text(
                    "Codex rejected \(method). Try again later.",
                    "Codex avviste \(method). Prøv igjen senere."))
            }
            guard let result = message["result"] else {
                throw ProviderError.badResponse(Localized.text("Codex app-server response is incomplete", "Svaret fra Codex app-server er ufullstendig"))
            }
            return result
        }
    }

    func setLoginID(_ value: String) {
        lock.lock()
        loginID = value
        lock.unlock()
    }

    func waitForLoginCompletion(loginID: String) throws -> Bool {
        while true {
            if let notification = takeEarlyNotification(loginID: loginID) {
                return completionSuccess(notification)
            }
            let message = try readMessage(until: deadline)
            guard message["method"] as? String == "account/login/completed" else {
                if message["method"] as? String != nil, let id = message["id"] {
                    try rejectServerRequest(id: id)
                }
                continue
            }
            guard let params = message["params"] as? [String: Any],
                  let notifiedID = params["loginId"] as? String else {
                throw ProviderError.badResponse(Localized.text("Invalid Codex sign-in status", "Ugyldig påloggingsstatus fra Codex"))
            }
            if notifiedID == loginID { return completionSuccess(message) }
            try bufferNotification(message)
        }
    }

    func cancel() {
        lock.lock()
        guard !cancelled else {
            lock.unlock()
            return
        }
        cancelled = true
        let loginID = self.loginID
        let canSend = processStarted && !closed
        lock.unlock()
        if let loginID, canSend {
            try? send([
                "jsonrpc": "2.0",
                "id": -1,
                "method": "account/login/cancel",
                "params": ["loginId": loginID],
            ], allowCancelled: true, timeout: 0.25)
        }
        terminate()
    }

    func close() {
        lock.lock()
        let shouldTerminate = !closed
        closed = true
        lock.unlock()
        if shouldTerminate { terminate() }
        lock.lock()
        inputFD = -1
        outputFD = -1
        lock.unlock()
        closePipes()
    }

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    private func send(
        _ message: [String: Any],
        allowCancelled: Bool = false,
        timeout: TimeInterval? = nil
    ) throws {
        guard JSONSerialization.isValidJSONObject(message) else {
            throw ProviderError.badResponse(Localized.text("Invalid Codex app-server request", "Ugyldig forespørsel til Codex app-server"))
        }
        var data = try JSONSerialization.data(withJSONObject: message, options: [.sortedKeys])
        guard data.count + 1 <= Self.maxBytes else {
            throw ProviderError.badResponse(Localized.text("Codex app-server request too large", "Forespørselen til Codex app-server er for stor"))
        }
        data.append(0x0A)
        let end = min(deadline, Date().addingTimeInterval(timeout ?? requestTimeout))
        writeLock.lock()
        defer { writeLock.unlock() }
        if isCancelled && !allowCancelled { throw CancellationError() }
        var offset = 0
        while offset < data.count {
            let remaining = end.timeIntervalSinceNow
            guard remaining > 0 else { throw ProviderError.timedOut }
            var descriptor = pollfd(fd: inputFD, events: Int16(POLLOUT | POLLERR | POLLHUP), revents: 0)
            let ready = poll(&descriptor, 1, max(1, Int32(min(remaining * 1_000, Double(Int32.max)))))
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0, descriptor.revents & Int16(POLLOUT) != 0 else {
                throw ProviderError.badResponse(Localized.text("Codex app-server input closed", "Inndata til Codex app-server ble lukket"))
            }
            let count = data.withUnsafeBytes { bytes -> Int in
                guard let base = bytes.baseAddress else { return 0 }
                return write(inputFD, base.advanced(by: offset), bytes.count - offset)
            }
            if count > 0 {
                offset += count
            } else if count < 0 && errno == EINTR {
                continue
            } else if count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                continue
            } else {
                throw ProviderError.badResponse(Localized.text("Codex app-server input failed", "Kunne ikke skrive til Codex app-server"))
            }
        }
    }

    private func readMessage(until messageDeadline: Date) throws -> [String: Any] {
        while true {
            if isCancelled { throw CancellationError() }
            drainErrors()
            if let newline = lineBuffer.firstIndex(of: 0x0A) {
                var line = Data(lineBuffer[..<newline])
                lineBuffer.removeSubrange(...newline)
                if line.last == 0x0D { line.removeLast() }
                guard !line.isEmpty,
                      let value = try? JSONSerialization.jsonObject(with: line),
                      let message = value as? [String: Any] else {
                    throw ProviderError.badResponse(Localized.text("Malformed Codex app-server response", "Ugyldig svar fra Codex app-server"))
                }
                return message
            }
            guard lineBuffer.count <= Self.maxBytes else {
                throw ProviderError.badResponse(Localized.text("Codex app-server line too large", "Linjen fra Codex app-server er for lang"))
            }
            let remaining = messageDeadline.timeIntervalSinceNow
            guard remaining > 0 else { throw ProviderError.timedOut }
            var descriptor = pollfd(fd: outputFD, events: Int16(POLLIN | POLLERR | POLLHUP), revents: 0)
            let ready = poll(&descriptor, 1, max(1, Int32(min(remaining * 1_000, 100))))
            if ready < 0 && errno == EINTR { continue }
            if ready == 0 { continue }
            guard ready > 0 else { throw ProviderError.badResponse(Localized.text("Codex app-server read failed", "Kunne ikke lese fra Codex app-server")) }
            var buffer = [UInt8](repeating: 0, count: 32 * 1024)
            let count = buffer.withUnsafeMutableBytes {
                read(outputFD, $0.baseAddress, $0.count)
            }
            if count == 0 {
                drainErrors()
                throw earlyExitError()
            }
            if count < 0 {
                if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
                throw ProviderError.badResponse(Localized.text("Codex app-server read failed", "Kunne ikke lese fra Codex app-server"))
            }
            guard totalOutput + count <= Self.maxBytes,
                  lineBuffer.count + count <= Self.maxBytes else {
                throw ProviderError.badResponse(Localized.text("Codex app-server output too large", "Utdata fra Codex app-server er for store"))
            }
            totalOutput += count
            lineBuffer.append(contentsOf: buffer.prefix(count))
        }
    }

    private func drainErrors() {
        var buffer = [UInt8](repeating: 0, count: 8_192)
        // Drain beyond the retained tail, but yield regularly to cancellation
        // and the request deadline even when a CLI writes stderr endlessly.
        for _ in 0..<8 {
            let count = buffer.withUnsafeMutableBytes { read(errorFD, $0.baseAddress, $0.count) }
            guard count > 0 else { return }
            errorBuffer.append(contentsOf: buffer.prefix(count))
            if errorBuffer.count > 8_192 {
                errorBuffer.removeFirst(errorBuffer.count - 8_192)
            }
        }
    }

    private func earlyExitError() -> ProviderError {
        let diagnostic = String(decoding: errorBuffer, as: UTF8.self).lowercased()
        // Never display raw CLI output: it may contain authentication URLs,
        // tokens or account data. Only emit fixed, actionable categories.
        if diagnostic.contains("node") &&
            (diagnostic.contains("no such file") || diagnostic.contains("not found")) {
            return .cliUnavailable(Localized.text("Codex could not find Node.js. Reinstall Codex with Homebrew, or choose the Codex executable from your active Node.js installation.", "Codex fant ikke Node.js. Installer Codex på nytt med Homebrew, eller velg Codex-filen fra Node.js-installasjonen du bruker."))
        }
        if diagnostic.contains("app-server") &&
            (diagnostic.contains("unrecognized") || diagnostic.contains("unexpected argument")) {
            return .cliUnavailable(Localized.text("This Codex CLI does not support app-server. Update Codex, then choose the updated executable.", "Denne Codex CLI-en støtter ikke app-server. Oppdater Codex og velg den oppdaterte filen."))
        }
        let status = process.isRunning ? "" : " (exit \(process.terminationStatus))"
        return .cliUnavailable(Localized.text(
            "Codex app-server stopped\(status). Check that the selected CLI runs “codex app-server” in Terminal, update Codex, then try again.",
            "Codex app-server stoppet\(status). Sjekk at «codex app-server» kjører i Terminal, oppdater Codex og prøv igjen."))
    }

    private func bufferNotification(_ message: [String: Any]) throws {
        guard let params = message["params"] as? [String: Any],
              params["loginId"] as? String != nil else {
            throw ProviderError.badResponse(Localized.text("Invalid Codex sign-in status", "Ugyldig påloggingsstatus fra Codex"))
        }
        lock.lock()
        defer { lock.unlock() }
        guard earlyNotifications.count < 32 else {
            throw ProviderError.badResponse(Localized.text("Too many Codex app-server notifications", "For mange varsler fra Codex app-server"))
        }
        earlyNotifications.append(message)
    }

    private func takeEarlyNotification(loginID: String) -> [String: Any]? {
        lock.lock()
        defer { lock.unlock() }
        guard let index = earlyNotifications.firstIndex(where: {
            (($0["params"] as? [String: Any])?["loginId"] as? String) == loginID
        }) else {
            return nil
        }
        return earlyNotifications.remove(at: index)
    }

    private func completionSuccess(_ message: [String: Any]) -> Bool {
        let params = message["params"] as? [String: Any]
        return params?["success"] as? Bool == true
    }

    private func rejectServerRequest(id: Any) throws {
        try send([
            "jsonrpc": "2.0",
            "id": id,
            "error": ["code": -32601, "message": "Unsupported request"],
        ])
    }

    private func terminate() {
        terminationLock.lock()
        defer { terminationLock.unlock() }
        lock.lock()
        guard processStarted else {
            lock.unlock()
            return
        }
        // Claim the process atomically: a second terminate() (cancel plus the
        // deferred close) must not group-kill a pid that may already be
        // reaped and reused.
        processStarted = false
        let process = self.process
        lock.unlock()
        let pid = process.processIdentifier
        if process.isRunning { process.terminate() }
        _ = kill(-pid, SIGKILL)
        if process.isRunning { _ = kill(pid, SIGKILL) }
        reap(pid: pid)
    }

    // NSConcreteTask.waitUntilExit() can spin a runloop forever on macOS when
    // the termination notification is delivered to a blocked thread; reap via
    // waitpid with a hard bound instead. ECHILD means Foundation's monitor
    // already reaped it — any other error stops the wait.
    private func reap(pid: pid_t) {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            var status: Int32 = 0
            let result = waitpid(pid, &status, WNOHANG)
            if result == pid { return }
            if result == -1 {
                if errno == EINTR { continue }
                return
            }
            usleep(10_000)
        }
    }

    private func closePipes() {
        closeHandle(inputPipe.fileHandleForReading)
        closeHandle(inputPipe.fileHandleForWriting)
        closeHandle(outputPipe.fileHandleForReading)
        closeHandle(outputPipe.fileHandleForWriting)
        closeHandle(errorPipe.fileHandleForReading)
        closeHandle(errorPipe.fileHandleForWriting)
    }

    private func closeHandle(_ handle: FileHandle) {
        lock.lock()
        let shouldClose = closedHandles.insert(ObjectIdentifier(handle)).inserted
        lock.unlock()
        if shouldClose { handle.closeFile() }
    }

    private func numericID(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return nil
        }
        return number.intValue
    }
}
