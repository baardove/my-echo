import Foundation
import Network

/// Loopback-only HTTP/1.1 byte-range proxy (`127.0.0.1`) that lets tvOS `AVPlayer` and `TVImageCache`
/// seamlessly stream lossless audio and cover art from SMB2/3, WebDAV, and authenticated HTTP file servers.
final class TVLocalNASProxyServer: @unchecked Sendable {
    private let client: TVFileServerClient
    private let queue = DispatchQueue(label: "com.myecho.tvos.nas.proxy", qos: .userInitiated)
    private let stateLock = NSLock()
    private let authToken = UUID().uuidString.replacingOccurrences(of: "-", with: "")

    private var listener: NWListener?
    private var listeningPort: UInt16 = 0
    private var currentConfig: TVFileServerConfig = TVFileServerConfig()

    private let artworkCache: NSCache<NSString, CachedArtwork> = {
        let c = NSCache<NSString, CachedArtwork>()
        c.countLimit = 200
        c.totalCostLimit = 50 * 1024 * 1024
        return c
    }()

    private final class CachedArtwork: NSObject {
        let data: Data
        let mimeType: String
        init(data: Data, mimeType: String) {
            self.data = data
            self.mimeType = mimeType
        }
    }

    init(client: TVFileServerClient) {
        self.client = client
    }

    var port: UInt16 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return listeningPort
    }

    func updateConfig(_ config: TVFileServerConfig) {
        stateLock.lock()
        let changed = currentConfig.fingerprint != config.fingerprint
        currentConfig = config
        stateLock.unlock()
        if changed {
            artworkCache.removeAllObjects()
        }
    }

    private func getConfig() -> TVFileServerConfig {
        stateLock.lock()
        defer { stateLock.unlock() }
        return currentConfig
    }

    @discardableResult
    func startIfNeeded() async -> UInt16 {
        let existing = port
        if existing > 0 { return existing }

        return await withCheckedContinuation { continuation in
            let resumed = LockedFlag()
            do {
                let params = NWParameters.tcp
                params.allowLocalEndpointReuse = true
                params.requiredLocalEndpoint = NWEndpoint.hostPort(
                    host: NWEndpoint.Host("127.0.0.1"),
                    port: .any
                )
                let l = try NWListener(using: params)
                l.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        let p = l.port?.rawValue ?? 0
                        self.stateLock.lock()
                        self.listeningPort = p
                        self.stateLock.unlock()
                        if resumed.trySet() {
                            continuation.resume(returning: p)
                        }
                    case .failed, .cancelled:
                        self.stateLock.lock()
                        self.listeningPort = 0
                        self.stateLock.unlock()
                        if resumed.trySet() {
                            continuation.resume(returning: 0)
                        }
                    default:
                        break
                    }
                }
                l.newConnectionHandler = { [weak self] conn in
                    self?.handleConnection(conn)
                }
                stateLock.lock()
                listener = l
                stateLock.unlock()
                l.start(queue: queue)
            } catch {
                if resumed.trySet() {
                    continuation.resume(returning: 0)
                }
            }
        }
    }

    func stop() {
        stateLock.lock()
        let l = listener
        listener = nil
        listeningPort = 0
        stateLock.unlock()
        l?.cancel()
    }

    // MARK: - URL Builders

    func streamURL(forRelativePath relativePath: String) -> URL? {
        let p = port
        guard p > 0 else { return nil }
        let norm = TVNASMetadataParser.normalizeRelativePath(relativePath)
        guard !norm.isEmpty else { return nil }
        let ext = (norm as NSString).pathExtension.lowercased()
        let safeFile = ext.isEmpty ? "audio" : "track.\(ext)"
        let encodedPath = Self.base64URLEncode(norm)
        return URL(string: "http://127.0.0.1:\(p)/nas/stream/\(safeFile)?p=\(encodedPath)&t=\(authToken)")
    }

    func artworkURL(artworkPath: String?, embeddedTrackPath: String?) -> URL? {
        let p = port
        guard p > 0 else { return nil }
        let cleanArt = artworkPath.map(TVNASMetadataParser.normalizeRelativePath) ?? ""
        let cleanTrack = embeddedTrackPath.map(TVNASMetadataParser.normalizeRelativePath) ?? ""
        guard !cleanArt.isEmpty || !cleanTrack.isEmpty else { return nil }

        var queryItems: [String] = []
        if !cleanArt.isEmpty {
            queryItems.append("a=\(Self.base64URLEncode(cleanArt))")
        }
        if !cleanTrack.isEmpty {
            queryItems.append("e=\(Self.base64URLEncode(cleanTrack))")
        }
        queryItems.append("t=\(authToken)")
        return URL(string: "http://127.0.0.1:\(p)/nas/art?\(queryItems.joined(separator: "&"))")
    }

    // MARK: - HTTP Connection Handling

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveHTTPRequest(on: connection, buffer: Data())
    }

    private func receiveHTTPRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if error != nil {
                connection.cancel()
                return
            }
            var accum = buffer
            if let data { accum.append(data) }

            let headerDelimiter = Data("\r\n\r\n".utf8)
            if let range = accum.range(of: headerDelimiter) {
                let headerData = accum.subdata(in: 0..<range.lowerBound)
                self.dispatchRequest(headerData: headerData, on: connection)
            } else if isComplete || accum.count > 65_536 {
                connection.cancel()
            } else {
                self.receiveHTTPRequest(on: connection, buffer: accum)
            }
        }
    }

    private func dispatchRequest(headerData: Data, on connection: NWConnection) {
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            sendSimpleResponse(status: "400 Bad Request", body: nil, on: connection)
            return
        }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            sendSimpleResponse(status: "400 Bad Request", body: nil, on: connection)
            return
        }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendSimpleResponse(status: "400 Bad Request", body: nil, on: connection)
            return
        }
        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])

        guard method == "GET" || method == "HEAD" else {
            sendSimpleResponse(status: "405 Method Not Allowed", body: nil, on: connection)
            return
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = val
            }
        }

        guard let comps = URLComponents(string: "http://127.0.0.1" + rawTarget) else {
            sendSimpleResponse(status: "400 Bad Request", body: nil, on: connection)
            return
        }
        let queryMap = Dictionary(
            (comps.queryItems ?? []).compactMap { item -> (String, String)? in
                guard let val = item.value else { return nil }
                return (item.name, val)
            },
            uniquingKeysWith: { first, _ in first }
        )

        guard queryMap["t"] == authToken else {
            sendSimpleResponse(status: "401 Unauthorized", body: nil, on: connection)
            return
        }

        let path = comps.path
        if path.hasPrefix("/nas/stream/") {
            guard let encoded = queryMap["p"],
                  let relPath = Self.base64URLDecode(encoded),
                  !relPath.isEmpty else {
                sendSimpleResponse(status: "400 Bad Request", body: nil, on: connection)
                return
            }
            let rangeHeader = headers["range"]
            Task {
                await self.serveStream(
                    relativePath: relPath,
                    method: method,
                    rangeHeader: rangeHeader,
                    on: connection
                )
            }
        } else if path == "/nas/art" {
            let artPath = queryMap["a"].flatMap(Self.base64URLDecode)
            let embPath = queryMap["e"].flatMap(Self.base64URLDecode)
            Task {
                await self.serveArtwork(
                    artworkPath: artPath,
                    embeddedTrackPath: embPath,
                    method: method,
                    on: connection
                )
            }
        } else {
            sendSimpleResponse(status: "404 Not Found", body: nil, on: connection)
        }
    }

    // MARK: - Stream Handler (Full HTTP Byte-Range Support)

    private func serveStream(
        relativePath: String,
        method: String,
        rangeHeader: String?,
        on connection: NWConnection
    ) async {
        let config = getConfig()
        guard config.isConfigured else {
            sendSimpleResponse(status: "503 Service Unavailable", body: nil, on: connection)
            return
        }

        do {
            let totalSize = try await client.fileSize(relativePath: relativePath, config: config)
            guard totalSize > 0 else {
                sendSimpleResponse(status: "404 Not Found", body: nil, on: connection)
                return
            }

            let ext = (relativePath as NSString).pathExtension.lowercased()
            let contentType = TVNASMetadataParser.mimeType(forExtension: ext)

            let startByte: Int64
            let endByte: Int64
            let isPartial: Bool

            if let rangeHeader, !rangeHeader.isEmpty {
                guard let parsed = Self.parseByteRange(rangeHeader, totalLength: totalSize) else {
                    let head = "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */\(totalSize)\r\nConnection: close\r\n\r\n"
                    await sendAndFinish(Data(head.utf8), on: connection)
                    return
                }
                startByte = parsed.lowerBound
                endByte = parsed.upperBound
                isPartial = true
            } else {
                startByte = 0
                endByte = totalSize - 1
                isPartial = false
            }

            let contentLength = endByte - startByte + 1
            var headerStr = isPartial ? "HTTP/1.1 206 Partial Content\r\n" : "HTTP/1.1 200 OK\r\n"
            headerStr += "Content-Type: \(contentType)\r\n"
            headerStr += "Accept-Ranges: bytes\r\n"
            headerStr += "Content-Length: \(contentLength)\r\n"
            if isPartial {
                headerStr += "Content-Range: bytes \(startByte)-\(endByte)/\(totalSize)\r\n"
            }
            headerStr += "Connection: close\r\n\r\n"

            guard await sendChunk(Data(headerStr.utf8), on: connection) else {
                connection.cancel()
                return
            }

            if method == "HEAD" {
                connection.send(content: nil, isComplete: true, completion: .contentProcessed { _ in
                    connection.cancel()
                })
                return
            }

            try await client.streamBytes(
                relativePath: relativePath,
                start: startByte,
                endInclusive: endByte,
                config: config
            ) { chunk in
                let ok = await self.sendChunk(chunk, on: connection)
                if !ok {
                    throw CancellationError()
                }
            }

            connection.send(content: nil, isComplete: true, completion: .contentProcessed { _ in
                connection.cancel()
            })
        } catch {
            connection.cancel()
        }
    }

    // MARK: - Artwork Handler

    private func serveArtwork(
        artworkPath: String?,
        embeddedTrackPath: String?,
        method: String,
        on connection: NWConnection
    ) async {
        let config = getConfig()
        guard config.isConfigured else {
            sendSimpleResponse(status: "404 Not Found", body: nil, on: connection)
            return
        }

        let cacheKey = "\(config.fingerprint)|\(artworkPath ?? "")|\(embeddedTrackPath ?? "")" as NSString
        let resolved: (data: Data, mimeType: String)?
        if let cached = artworkCache.object(forKey: cacheKey) {
            resolved = (cached.data, cached.mimeType)
        } else if let fetched = await client.loadArtworkData(
            artworkPath: artworkPath,
            embeddedTrackPath: embeddedTrackPath,
            config: config
        ) {
            artworkCache.setObject(
                CachedArtwork(data: fetched.data, mimeType: fetched.mimeType),
                forKey: cacheKey,
                cost: fetched.data.count
            )
            resolved = fetched
        } else {
            resolved = nil
        }

        guard let art = resolved else {
            sendSimpleResponse(status: "404 Not Found", body: nil, on: connection)
            return
        }

        var headerStr = "HTTP/1.1 200 OK\r\n"
        headerStr += "Content-Type: \(art.mimeType)\r\n"
        headerStr += "Content-Length: \(art.data.count)\r\n"
        headerStr += "Cache-Control: public, max-age=86400\r\n"
        headerStr += "Connection: close\r\n\r\n"

        var packet = Data(headerStr.utf8)
        if method != "HEAD" {
            packet.append(art.data)
        }
        await sendAndFinish(packet, on: connection)
    }

    // MARK: - Socket Send Helpers

    private func sendChunk(_ data: Data, on connection: NWConnection) async -> Bool {
        await withCheckedContinuation { cont in
            connection.send(content: data, completion: .contentProcessed { err in
                cont.resume(returning: err == nil)
            })
        }
    }

    private func sendAndFinish(_ data: Data, on connection: NWConnection) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            connection.send(content: data, isComplete: true, completion: .contentProcessed { _ in
                connection.cancel()
                cont.resume()
            })
        }
    }

    private func sendSimpleResponse(status: String, body: Data?, on connection: NWConnection) {
        let len = body?.count ?? 0
        let header = "HTTP/1.1 \(status)\r\nContent-Length: \(len)\r\nConnection: close\r\n\r\n"
        var payload = Data(header.utf8)
        if let body { payload.append(body) }
        connection.send(content: payload, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - Range & Base64URL Helpers

    static func parseByteRange(_ header: String, totalLength: Int64) -> ClosedRange<Int64>? {
        guard totalLength > 0 else { return nil }
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("bytes=") else { return nil }
        let spec = String(trimmed.dropFirst(6)).split(separator: ",").first.map(String.init) ?? ""
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }

        let startStr = parts[0].trimmingCharacters(in: .whitespaces)
        let endStr = parts[1].trimmingCharacters(in: .whitespaces)

        if startStr.isEmpty {
            // Suffix range: bytes=-500
            guard let suffix = Int64(endStr), suffix > 0 else { return nil }
            let start = max(0, totalLength - suffix)
            return start...(totalLength - 1)
        }

        guard let start = Int64(startStr), start >= 0, start < totalLength else {
            return nil
        }

        if endStr.isEmpty {
            return start...(totalLength - 1)
        }

        guard let requestedEnd = Int64(endStr), requestedEnd >= start else {
            return nil
        }
        return start...min(requestedEnd, totalLength - 1)
    }

    static func base64URLEncode(_ string: String) -> String {
        Data(string.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func base64URLDecode(_ encoded: String) -> String? {
        var b64 = encoded
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem > 0 {
            b64 += String(repeating: "=", count: 4 - rem)
        }
        guard let data = Data(base64Encoded: b64) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func trySet() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if flag { return false }
        flag = true
        return true
    }
}
