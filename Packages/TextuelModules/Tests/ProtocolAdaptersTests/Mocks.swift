import Foundation
@testable import ProtocolAdapters
import TextuelKit

/// Serveur simulé : chaque ligne reçue du client est passée à `handler`, qui renvoie la réponse.
final class MockByteStream: ByteStream, @unchecked Sendable {
    private let lock = NSLock()
    private var inbound = Data()
    private var pendingLine = Data()
    private(set) var written = Data()
    private let greeting: String
    /// Coupe la connexion après N lignes reçues (simulation de perte réseau).
    var cutAfterLines: Int?
    private var linesReceived = 0
    private var literalRemaining = 0
    let handler: (String) -> String?
    var failConnect = false

    init(greeting: String, handler: @escaping (String) -> String?) {
        self.greeting = greeting
        self.handler = handler
    }

    func connect() async throws {
        if failConnect { throw TextuelError.connexionImpossible("mock") }
        lock.withLock { inbound.append(Data(greeting.utf8)) }
    }

    func write(_ data: Data) async throws { lock.withLock { writeSync(data) } }

    private func writeSync(_ data: Data) {
        written.append(data)
        for b in data {
            if literalRemaining > 0 { literalRemaining -= 1; pendingLine.append(b); continue }
            pendingLine.append(b)
            if b == 10 {
                let line = String(decoding: pendingLine, as: UTF8.self).trimmingCharacters(in: .newlines)
                pendingLine = Data()
                linesReceived += 1
                if let cut = cutAfterLines, linesReceived > cut { inbound = Data(); continue }
                if let m = line.range(of: #"\{(\d+)\+?\}$"#, options: .regularExpression) {
                    literalRemaining = Int(line[m].filter(\.isNumber)) ?? 0
                }
                if let r = handler(line) { inbound.append(Data(r.utf8)) }
            }
        }
    }

    func readLine() async throws -> Data { try lock.withLock { try readLineSync() } }

    private func readLineSync() throws -> Data {
        guard let nl = inbound.firstIndex(of: 10) else { throw TextuelError.connexionPerdue }
        var line = inbound[inbound.startIndex..<nl]
        if line.last == 13 { line = line.dropLast() }
        inbound = Data(inbound[(nl + 1)...])
        return Data(line)
    }

    func read(count: Int) async throws -> Data { try lock.withLock { try readSync(count) } }

    private func readSync(_ count: Int) throws -> Data {
        guard inbound.count >= count else { throw TextuelError.connexionPerdue }
        let d = inbound.prefix(count)
        inbound = Data(inbound.dropFirst(count))
        return Data(d)
    }

    func close() {}

    var writtenText: String { lock.lock(); defer { lock.unlock() }; return String(decoding: written, as: UTF8.self) }
}

/// Faux serveur IMAP couvrant les commandes utilisées par Textuel.
struct FakeIMAPServer {
    var password = "S3cr3t-Mot-De-Passe"
    var messages: [UInt32: String] = [
        1: "From: a@b.fr\r\nSubject: Premier\r\n\r\nBonjour 1",
        2: "From: c@d.fr\r\nSubject: Second\r\nContent-Type: text/html\r\n\r\n<p>Deux</p>",
    ]
    var uidValidity: UInt32 = 7

    func handler() -> (String) -> String? {
        let messages = self.messages
        let pw = self.password
        let validity = uidValidity
        return { line in
            let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
            guard parts.count >= 2 else { return nil }
            let tag = parts[0], cmd = parts[1].uppercased(), rest = parts.count > 2 ? parts[2] : ""
            switch cmd {
            case "CAPABILITY":
                return "* CAPABILITY IMAP4rev1 UIDPLUS MOVE LITERAL+ SPECIAL-USE\r\n\(tag) OK fait\r\n"
            case "LOGIN":
                return rest.contains("\"\(pw)\"") ? "\(tag) OK connecté\r\n" : "\(tag) NO [AUTHENTICATIONFAILED] refusé\r\n"
            case "LIST":
                return "* LIST (\\HasNoChildren) \"/\" \"INBOX\"\r\n* LIST (\\HasNoChildren \\Sent) \"/\" \"Envoy&AOk-s\"\r\n* LIST (\\Noselect) \"/\" \"[Gmail]\"\r\n* LIST (\\Trash) \"/\" {9}\r\nCorbeille\r\n\(tag) OK\r\n"
            case "SELECT":
                return "* \(messages.count) EXISTS\r\n* OK [UIDVALIDITY \(validity)] ok\r\n* OK [UIDNEXT 3] ok\r\n\(tag) OK [READ-WRITE] fait\r\n"
            case "UID":
                let sub = rest.split(separator: " ")
                switch sub.first?.uppercased() {
                case "SEARCH":
                    return "* SEARCH \(messages.keys.sorted().map(String.init).joined(separator: " "))\r\n\(tag) OK\r\n"
                case "FETCH":
                    let set = String(sub[1])
                    let uids = expand(set, max: messages.keys.max() ?? 0).filter { messages[$0] != nil }
                    var out = ""
                    for (i, u) in uids.enumerated() {
                        let raw = messages[u]!
                        if rest.contains("BODY.PEEK[]") {
                            out += "* \(i + 1) FETCH (UID \(u) FLAGS (\\Seen) INTERNALDATE \"01-Dec-2026 10:00:00 +0000\" BODY[] {\(raw.utf8.count)}\r\n\(raw))\r\n"
                        } else if rest.contains("RFC822.SIZE") {
                            out += "* \(i + 1) FETCH (UID \(u) RFC822.SIZE \(raw.utf8.count))\r\n"
                        } else {
                            out += "* \(i + 1) FETCH (UID \(u) FLAGS (\\Flagged))\r\n"
                        }
                    }
                    return out + "\(tag) OK\r\n"
                case "STORE", "MOVE", "EXPUNGE":
                    return "\(tag) OK\r\n"
                default:
                    return "\(tag) BAD\r\n"
                }
            case "LOGOUT":
                return "* BYE\r\n\(tag) OK\r\n"
            case "NOOP":
                return "\(tag) OK\r\n"
            default:
                return "\(tag) BAD commande inconnue\r\n"
            }
        }
    }

    func expand(_ set: String, max: UInt32) -> [UInt32] {
        set.split(separator: ",").flatMap { r -> [UInt32] in
            let b = r.split(separator: ":")
            let lo = UInt32(b[0]) ?? 0
            let hi = b.count > 1 ? (b[1] == "*" ? max : UInt32(b[1]) ?? lo) : lo
            return lo <= hi ? Array(lo...hi) : []
        }
    }
}

/// URLProtocol simulé pour JMAP, Graph et OAuth.
final class MockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, [String: String], Data))?
    nonisolated(unsafe) static var requests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var req = request
        if req.httpBody == nil, let stream = req.httpBodyStream {
            stream.open()
            var data = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                data.append(buf, count: n)
            }
            stream.close()
            req.httpBody = data
        }
        Self.requests.append(req)
        let (status, headers, body) = Self.handler?(req) ?? (404, [:], Data())
        let resp = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    static func session() -> URLSession {
        let c = SecureHTTP.configuration()
        c.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: c)
    }

    static func json(_ obj: Any, status: Int = 200) -> (Int, [String: String], Data) {
        (status, ["Content-Type": "application/json"], try! JSONSerialization.data(withJSONObject: obj))
    }
}

/// Flux sonde : délègue à `MockByteStream`, cède la main à chaque opération (pour provoquer
/// l'entrelacement) et mesure le nombre de commandes IMAP en vol sur la connexion.
/// Une commande est « en vol » entre l'écriture de sa ligne taguée et la lecture de sa réponse taguée.
final class InterleavingProbeStream: ByteStream, @unchecked Sendable {
    let inner: MockByteStream
    private let lock = NSLock()
    private var inFlight: Set<String> = []
    private var _maxInFlight = 0
    private var _commands = 0
    private var _concurrentReads = 0
    private var _maxConcurrentReads = 0

    init(_ inner: MockByteStream) { self.inner = inner }

    var maxInFlight: Int { lock.withLock { _maxInFlight } }
    var commands: Int { lock.withLock { _commands } }
    var maxConcurrentReads: Int { lock.withLock { _maxConcurrentReads } }

    private func pause() async {
        await Task.yield()
        try? await Task.sleep(nanoseconds: 200_000)
    }

    private static func tag(of data: Data) -> String? {
        let s = String(decoding: data.prefix(16), as: UTF8.self)
        guard let r = s.range(of: #"^T\d{4} "#, options: .regularExpression) else { return nil }
        return String(s[r].dropLast())
    }

    func connect() async throws { try await inner.connect() }

    func write(_ data: Data) async throws {
        if let t = Self.tag(of: data) {
            lock.withLock {
                inFlight.insert(t)
                _commands += 1
                _maxInFlight = max(_maxInFlight, inFlight.count)
            }
        }
        await pause()
        try await inner.write(data)
        await pause()
    }

    func readLine() async throws -> Data {
        lock.withLock { _concurrentReads += 1; _maxConcurrentReads = max(_maxConcurrentReads, _concurrentReads) }
        defer { lock.withLock { _concurrentReads -= 1 } }
        await pause()
        let line = try await inner.readLine()
        if let t = Self.tag(of: line) { _ = lock.withLock { inFlight.remove(t) } }
        await pause()
        return line
    }

    func read(count: Int) async throws -> Data {
        await pause()
        return try await inner.read(count: count)
    }

    func close() { inner.close() }
}
