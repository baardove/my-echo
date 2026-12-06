import Foundation
import Network
import AMSMB2

// MARK: - Bonjour Discovery for NAS / File Servers (_smb._tcp, _webdav._tcp, _webdavs._tcp)

final class TVBonjourFileServerBrowser: @unchecked Sendable {
    private var browsers: [NWBrowser] = []
    private let queue = DispatchQueue(label: "com.myecho.tvos.nas.bonjour")
    var onServersUpdated: (@Sendable ([TVDiscoveredFileServer]) -> Void)?

    private var resolvedByKey: [String: TVDiscoveredFileServer] = [:]

    func start() {
        stop()
        let serviceTypes: [(type: String, proto: TVFileServerProtocol, defaultPort: UInt16)] = [
            ("_smb._tcp", .smb, 445),
            ("_webdav._tcp", .webdav, 80),
            ("_webdavs._tcp", .webdav, 443)
        ]
        for svc in serviceTypes {
            let desc = NWBrowser.Descriptor.bonjour(type: svc.type, domain: nil)
            let params = NWParameters()
            params.includePeerToPeer = true
            let b = NWBrowser(for: desc, using: params)
            b.browseResultsChangedHandler = { [weak self] results, _ in
                guard let self else { return }
                for result in results {
                    if case .service(let name, _, _, _) = result.endpoint {
                        self.resolveEndpoint(
                            result.endpoint,
                            serviceName: name,
                            protocolType: svc.proto,
                            fallbackPort: svc.defaultPort
                        )
                    }
                }
            }
            browsers.append(b)
            b.start(queue: queue)
        }
    }

    func stop() {
        for b in browsers {
            b.cancel()
        }
        browsers.removeAll()
    }

    private func resolveEndpoint(
        _ endpoint: NWEndpoint,
        serviceName: String,
        protocolType: TVFileServerProtocol,
        fallbackPort: UInt16
    ) {
        let key = "\(protocolType.rawValue)|\(serviceName)"
        if resolvedByKey[key] != nil { return }

        let params = NWParameters.tcp
        if let ipOpts = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ipOpts.version = .v4
        }
        let conn = NWConnection(to: endpoint, using: params)
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if case .ready = state {
                if let remote = conn.currentPath?.remoteEndpoint,
                   case .hostPort(let host, let port) = remote {
                    let hostStr: String?
                    switch host {
                    case .ipv4(let addr):
                        hostStr = "\(addr)".components(separatedBy: "%").first ?? "\(addr)"
                    case .ipv6(let addr):
                        let clean = "\(addr)".components(separatedBy: "%").first ?? "\(addr)"
                        hostStr = clean.lowercased().hasPrefix("fe80:") ? nil : "[\(clean)]"
                    case .name(let hostname, _):
                        hostStr = hostname
                    @unknown default:
                        hostStr = nil
                    }
                    if let hostStr, !hostStr.isEmpty {
                        let resolvedPort = port.rawValue > 0 ? port.rawValue : fallbackPort
                        let server = TVDiscoveredFileServer(
                            name: serviceName,
                            host: hostStr,
                            port: resolvedPort,
                            protocolType: protocolType
                        )
                        self.resolvedByKey[key] = server
                        let list = Array(self.resolvedByKey.values).sorted {
                            if $0.protocolType != $1.protocolType {
                                return $0.protocolType.rawValue < $1.protocolType.rawValue
                            }
                            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                        }
                        self.onServersUpdated?(list)
                    }
                }
                conn.cancel()
            } else if case .failed = state {
                conn.cancel()
            }
        }
        conn.start(queue: queue)
    }
}

// MARK: - File Server Errors

enum TVFileServerError: LocalizedError {
    case invalidAddress
    case missingShareName
    case smbInitFailed
    case authenticationFailed
    case notFound(String)
    case httpError(Int)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .invalidAddress:
            return "Invalid NAS / File Server address. Enter an IP or hostname (e.g. 192.168.1.10 or http://nas.local:8080/music)."
        case .missingShareName:
            return "Enter or pick an SMB share name (e.g. music or media)."
        case .smbInitFailed:
            return "Could not initialize SMB connection for that host."
        case .authenticationFailed:
            return "Authentication failed — check your username and password (or leave blank for Guest)."
        case .notFound(let path):
            return "Path not found on file server: \(path)"
        case .httpError(let code):
            return "File server returned HTTP \(code)."
        case .emptyResponse:
            return "File server returned an empty response."
        }
    }
}

// MARK: - Unified NAS / File Server Client (SMB2/3 via AMSMB2 + WebDAV + HTTP Directory Index)

actor TVFileServerClient {
    private let session: URLSession
    private var smbManager: SMB2Manager?
    private var smbConnectedKey: String = ""
    private var cachedFileSizes: [String: Int64] = [:]

    private static let ignoredDirectoryNames: Set<String> = [
        ".", "..", ".myecho", "@eadir", "#recycle", ".trash", ".trashes",
        ".spotlight-v100", ".fseventsd", "$recycle.bin", "system volume information",
        ".temporaryitems", ".appledouble", "@tmp"
    ]

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 120
        cfg.httpMaximumConnectionsPerHost = 6
        self.session = URLSession(configuration: cfg)
    }

    func resetConnection() async {
        if let mgr = smbManager {
            try? await mgr.disconnectShare(gracefully: false)
        }
        smbManager = nil
        smbConnectedKey = ""
        cachedFileSizes.removeAll()
    }

    // MARK: - SMB Share Enumeration

    func listSMBShares(config: TVFileServerConfig) async throws -> [String] {
        let mgr = try makeSMBManager(config: config)
        let shares = try await mgr.listShares(enumerateHidden: false)
        return shares
            .map(\.name)
            .filter { name in
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                return !trimmed.isEmpty && !trimmed.hasSuffix("$")
            }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    // MARK: - Test Connection

    func testConnection(config: TVFileServerConfig) async throws -> String {
        let entries = try await listDirectory(relativePath: "", config: config)
        let folderCount = entries.filter(\.isDirectory).count
        let audioCount = entries.filter(\.isAudioFile).count
        switch config.protocolType {
        case .smb:
            return "SMB Connected · \(folderCount) folders, \(audioCount) audio files in /\(config.cleanShare)"
        case .webdav:
            return "WebDAV Connected · \(folderCount) folders, \(audioCount) audio files"
        case .http:
            return "HTTP Connected · \(folderCount) folders, \(audioCount) audio files"
        }
    }

    // MARK: - Directory Listing

    func listDirectory(relativePath: String, config: TVFileServerConfig) async throws -> [TVFileServerEntry] {
        let cleanRel = TVNASMetadataParser.normalizeRelativePath(relativePath)
        switch config.protocolType {
        case .smb:
            return try await listSMBDirectory(relativePath: cleanRel, config: config)
        case .webdav:
            do {
                return try await listWebDAVDirectory(relativePath: cleanRel, config: config)
            } catch TVFileServerError.httpError(let code) where code == 405 || code == 501 || code == 400 {
                // Gracefully fall back to HTML HTTP directory listing if server doesn't support WebDAV PROPFIND
                return try await listHTTPDirectory(relativePath: cleanRel, config: config)
            }
        case .http:
            return try await listHTTPDirectory(relativePath: cleanRel, config: config)
        }
    }

    // MARK: - File Size & Byte Reading / Streaming

    func fileSize(relativePath: String, config: TVFileServerConfig) async throws -> Int64 {
        let cleanRel = TVNASMetadataParser.normalizeRelativePath(relativePath)
        let cacheKey = "\(config.fingerprint)|\(cleanRel)"
        if let cached = cachedFileSizes[cacheKey], cached > 0 {
            return cached
        }

        let size: Int64
        switch config.protocolType {
        case .smb:
            let mgr = try await ensureSMBShareConnected(config: config)
            let smbPath = smbSharePath(relativePath: cleanRel, config: config)
            let attrs = try await mgr.attributesOfItem(atPath: smbPath)
            if let sz = attrs[.fileSizeKey] as? Int64 {
                size = sz
            } else if let szNum = attrs[.fileSizeKey] as? NSNumber {
                size = szNum.int64Value
            } else {
                size = 0
            }
        case .webdav, .http:
            let url = try buildHTTPURL(relativePath: cleanRel, isDirectory: false, config: config)
            var headReq = URLRequest(url: url)
            headReq.httpMethod = "HEAD"
            applyHTTPAuth(&headReq, config: config)
            let (_, headResp) = try await session.data(for: headReq)
            try validateHTTP(headResp, path: cleanRel)
            if let http = headResp as? HTTPURLResponse,
               let lenStr = http.value(forHTTPHeaderField: "Content-Length"),
               let parsed = Int64(lenStr), parsed > 0 {
                size = parsed
            } else {
                // Fallback: 1-byte Range request to inspect Content-Range total size
                var rangeReq = URLRequest(url: url)
                rangeReq.httpMethod = "GET"
                rangeReq.setValue("bytes=0-0", forHTTPHeaderField: "Range")
                applyHTTPAuth(&rangeReq, config: config)
                let (data, rangeResp) = try await session.data(for: rangeReq)
                try validateHTTP(rangeResp, path: cleanRel)
                if let http = rangeResp as? HTTPURLResponse,
                   let cr = http.value(forHTTPHeaderField: "Content-Range"),
                   let slash = cr.lastIndex(of: "/"),
                   let total = Int64(cr[cr.index(after: slash)...]) {
                    size = total
                } else {
                    size = Int64(data.count)
                }
            }
        }

        if size > 0 {
            cachedFileSizes[cacheKey] = size
        }
        return size
    }

    func readBytes(relativePath: String, offset: Int64 = 0, maxLength: Int, config: TVFileServerConfig) async throws -> Data {
        let cleanRel = TVNASMetadataParser.normalizeRelativePath(relativePath)
        guard maxLength > 0 else { return Data() }

        switch config.protocolType {
        case .smb:
            let mgr = try await ensureSMBShareConnected(config: config)
            let smbPath = smbSharePath(relativePath: cleanRel, config: config)
            let collector = SMBByteCollector(maxBytes: maxLength)
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                mgr.contents(
                    atPath: smbPath,
                    offset: offset,
                    fetchedData: { _, _, chunk in
                        collector.append(chunk)
                    },
                    completionHandler: { err in
                        if let err {
                            cont.resume(throwing: err)
                        } else {
                            cont.resume()
                        }
                    }
                )
            }
            return collector.result()

        case .webdav, .http:
            let url = try buildHTTPURL(relativePath: cleanRel, isDirectory: false, config: config)
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            let endByte = offset + Int64(maxLength) - 1
            req.setValue("bytes=\(offset)-\(endByte)", forHTTPHeaderField: "Range")
            applyHTTPAuth(&req, config: config)
            let (data, resp) = try await session.data(for: req)
            try validateHTTP(resp, path: cleanRel)
            if data.count > maxLength {
                return data.prefix(maxLength)
            }
            return data
        }
    }

    func readEntireFile(relativePath: String, maxBytes: Int = 16 * 1024 * 1024, config: TVFileServerConfig) async throws -> Data {
        let cleanRel = TVNASMetadataParser.normalizeRelativePath(relativePath)
        switch config.protocolType {
        case .smb:
            return try await readBytes(relativePath: cleanRel, offset: 0, maxLength: maxBytes, config: config)
        case .webdav, .http:
            let url = try buildHTTPURL(relativePath: cleanRel, isDirectory: false, config: config)
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            applyHTTPAuth(&req, config: config)
            let (data, resp) = try await session.data(for: req)
            try validateHTTP(resp, path: cleanRel)
            return data.count > maxBytes ? data.prefix(maxBytes) : data
        }
    }

    func streamBytes(
        relativePath: String,
        start: Int64,
        endInclusive: Int64,
        config: TVFileServerConfig,
        onChunk: @Sendable (Data) async throws -> Void
    ) async throws {
        let cleanRel = TVNASMetadataParser.normalizeRelativePath(relativePath)
        guard endInclusive >= start else { return }

        switch config.protocolType {
        case .smb:
            let mgr = try await ensureSMBShareConnected(config: config)
            let smbPath = smbSharePath(relativePath: cleanRel, config: config)
            let totalWanted = endInclusive - start + 1
            let state = SMBStreamState(remaining: totalWanted)

            let stream = AsyncThrowingStream<Data, Error> { continuation in
                continuation.onTermination = { _ in
                    state.cancel()
                }
                mgr.contents(
                    atPath: smbPath,
                    offset: start,
                    fetchedData: { _, _, chunk in
                        guard let slice = state.consume(chunk) else {
                            return false
                        }
                        if !slice.isEmpty {
                            continuation.yield(slice)
                        }
                        return state.shouldContinue
                    },
                    completionHandler: { error in
                        if let error, !state.isCancelled {
                            continuation.finish(throwing: error)
                        } else {
                            continuation.finish()
                        }
                    }
                )
            }

            for try await chunk in stream {
                try Task.checkCancellation()
                try await onChunk(chunk)
            }

        case .webdav, .http:
            let url = try buildHTTPURL(relativePath: cleanRel, isDirectory: false, config: config)
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.setValue("bytes=\(start)-\(endInclusive)", forHTTPHeaderField: "Range")
            applyHTTPAuth(&req, config: config)

            let (asyncBytes, resp) = try await session.bytes(for: req)
            try validateHTTP(resp, path: cleanRel)

            let expectedLen = endInclusive - start + 1
            let http = resp as? HTTPURLResponse
            let serverReturnedFullFile = (http?.statusCode == 200 && start > 0)

            var skipRemaining: Int64 = serverReturnedFullFile ? start : 0
            var bytesRemaining: Int64 = expectedLen
            var buffer = Data()
            buffer.reserveCapacity(65_536)

            for try await byte in asyncBytes {
                try Task.checkCancellation()
                if skipRemaining > 0 {
                    skipRemaining -= 1
                    continue
                }
                if bytesRemaining <= 0 { break }
                buffer.append(byte)
                bytesRemaining -= 1
                if buffer.count >= 65_536 {
                    try await onChunk(buffer)
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            if !buffer.isEmpty {
                try await onChunk(buffer)
            }
        }
    }

    // MARK: - Artwork Extraction (Folder Cover Art, `.myecho/artwork`, or Embedded Tags)

    func loadArtworkData(
        artworkPath: String?,
        embeddedTrackPath: String?,
        config: TVFileServerConfig
    ) async -> (data: Data, mimeType: String)? {
        if let artPath = artworkPath, !artPath.isEmpty {
            if let data = try? await readEntireFile(relativePath: artPath, maxBytes: 8 * 1024 * 1024, config: config),
               !data.isEmpty {
                let ext = (artPath as NSString).pathExtension.lowercased()
                let mime = TVNASMetadataParser.mimeType(forExtension: ext.isEmpty ? "jpg" : ext)
                return (data, mime)
            }
        }

        if let trackPath = embeddedTrackPath, !trackPath.isEmpty {
            if let headerData = try? await readBytes(relativePath: trackPath, offset: 0, maxLength: 1_500_000, config: config),
               !headerData.isEmpty {
                let ext = (trackPath as NSString).pathExtension.lowercased()
                let parsed = TVNASMetadataParser.parseHeader(data: headerData, fileExtension: ext, extractArtwork: true)
                if let art = parsed.artworkData, !art.isEmpty {
                    let isPNG = art.count >= 8 && art[0] == 0x89 && art[1] == 0x50 && art[2] == 0x4E && art[3] == 0x47
                    return (art, isPNG ? "image/png" : "image/jpeg")
                }
            }
        }
        return nil
    }

    // MARK: - Fast `.myecho` Index Loader & Recursive Library Scanner

    func scanLibrary(
        config: TVFileServerConfig,
        onProgress: @escaping @Sendable (_ tracksFound: Int, _ foldersScanned: Int, _ status: String) -> Void
    ) async throws -> (tracks: [TVNASTrack], indexSource: String, myEchoRevision: Int?) {
        // 1. Check for prebuilt `.myecho/manifest.json` index on the share first (instant load!)
        if let fast = await loadDotMyEchoIndexIfAvailable(config: config, onProgress: onProgress) {
            return (fast.tracks, ".myecho", fast.revision)
        }

        // 2. Otherwise walk folders breadth-first across the share / HTTP root
        var folderQueue: [String] = [""]
        var visitedFolders: Set<String> = [""]
        var discoveredFiles: [(entry: TVFileServerEntry, folderArt: String?)] = []
        var foldersScanned = 0
        let maxFolders = 6_000

        while !folderQueue.isEmpty && foldersScanned < maxFolders {
            try Task.checkCancellation()
            let currentFolder = folderQueue.removeFirst()
            foldersScanned += 1

            let folderLabel = currentFolder.isEmpty ? "/" : currentFolder
            onProgress(discoveredFiles.count, foldersScanned, "Scanning \(folderLabel)...")

            guard let entries = try? await listDirectory(relativePath: currentFolder, config: config) else {
                continue
            }

            let folderArtworkPath = Self.pickBestFolderArtwork(in: entries)

            for entry in entries {
                if entry.isDirectory {
                    let lower = entry.name.lowercased()
                    if Self.ignoredDirectoryNames.contains(lower) || lower.hasPrefix(".") {
                        continue
                    }
                    let norm = TVNASMetadataParser.normalizeRelativePath(entry.relativePath)
                    if !visitedFolders.contains(norm) {
                        visitedFolders.insert(norm)
                        folderQueue.append(norm)
                    }
                } else if entry.isAudioFile {
                    if !entry.name.hasPrefix("._") && !entry.name.hasPrefix(".") {
                        discoveredFiles.append((entry, folderArtworkPath))
                    }
                }
            }
        }

        // 3. Parse compact audio headers (or instant path-only inference if disabled)
        let readTags = config.readEmbeddedTagsOnScan
        var tracks: [TVNASTrack] = []
        tracks.reserveCapacity(discoveredFiles.count)

        if !readTags || discoveredFiles.isEmpty {
            for item in discoveredFiles {
                tracks.append(TVNASMetadataParser.buildTrack(
                    entry: item.entry,
                    parsed: nil,
                    folderArtworkPath: item.folderArt
                ))
            }
            onProgress(tracks.count, foldersScanned, "Indexed \(tracks.count) tracks")
            return (tracks, "scan", nil)
        }

        let batchSize = 12
        var processed = 0
        for batchStart in stride(from: 0, to: discoveredFiles.count, by: batchSize) {
            try Task.checkCancellation()
            let batchEnd = min(batchStart + batchSize, discoveredFiles.count)
            let slice = Array(discoveredFiles[batchStart..<batchEnd])

            onProgress(processed, foldersScanned, "Reading tags (\(processed)/\(discoveredFiles.count))...")

            for item in slice {
                try Task.checkCancellation()
                let headerBytes = try? await readBytes(
                    relativePath: item.entry.relativePath,
                    offset: 0,
                    maxLength: 65_536,
                    config: config
                )
                let parsed = headerBytes.map {
                    TVNASMetadataParser.parseHeader(data: $0, fileExtension: item.entry.fileExtension, extractArtwork: false)
                }
                tracks.append(TVNASMetadataParser.buildTrack(
                    entry: item.entry,
                    parsed: parsed,
                    folderArtworkPath: item.folderArt
                ))
                processed += 1
            }
        }

        onProgress(tracks.count, foldersScanned, "Indexed \(tracks.count) tracks")
        return (tracks, "scan", nil)
    }

    private func loadDotMyEchoIndexIfAvailable(
        config: TVFileServerConfig,
        onProgress: @escaping @Sendable (Int, Int, String) -> Void
    ) async -> (tracks: [TVNASTrack], revision: Int)? {
        guard let manifestData = try? await readEntireFile(
            relativePath: ".myecho/manifest.json",
            maxBytes: 2 * 1024 * 1024,
            config: config
        ) else {
            return nil
        }

        let decoder = TVNASMetadataParser.makeISO8601Decoder()
        guard let manifest = try? decoder.decode(TVDotMyEchoManifest.self, from: manifestData),
              !manifest.shards.isEmpty else {
            return nil
        }

        onProgress(0, 0, "Found .myecho index (\(manifest.trackCount) tracks, rev #\(manifest.revision))...")

        var allTracks: [TVNASTrack] = []
        allTracks.reserveCapacity(manifest.trackCount)

        for shard in manifest.shards.sorted(by: { $0.shardId < $1.shardId }) {
            let shardRel = String(format: ".myecho/shards/shard-%03d.ndjson.gz", shard.shardId)
            onProgress(allTracks.count, shard.shardId + 1, "Loading .myecho shard \(shard.shardId + 1)/\(manifest.shardCount)...")
            guard let gzData = try? await readEntireFile(
                relativePath: shardRel,
                maxBytes: 16 * 1024 * 1024,
                config: config
            ),
                  let parsed = try? TVNASMetadataParser.parseDotMyEchoTracks(fromGzippedShard: gzData) else {
                return nil
            }
            allTracks.append(contentsOf: parsed)
        }

        guard !allTracks.isEmpty else { return nil }
        onProgress(allTracks.count, manifest.shardCount, "Loaded \(allTracks.count) tracks via .myecho rev #\(manifest.revision)")
        return (allTracks, manifest.revision)
    }

    static func pickBestFolderArtwork(in entries: [TVFileServerEntry]) -> String? {
        let images = entries.filter(\.isImageFile)
        guard !images.isEmpty else { return nil }
        let byLowerName = Dictionary(uniqueKeysWithValues: images.map { ($0.name.lowercased(), $0.relativePath) })
        for preferred in TVFileServerEntry.preferredArtworkFilenames {
            if let hit = byLowerName[preferred] {
                return hit
            }
        }
        return images.first?.relativePath
    }

    // MARK: - SMB Internals

    private func makeSMBManager(config: TVFileServerConfig) throws -> SMB2Manager {
        var host = config.cleanHost
        if host.lowercased().hasPrefix("smb://") {
            host = String(host.dropFirst(6))
        }
        if let slash = host.firstIndex(of: "/") {
            host = String(host[..<slash])
        }
        guard !host.isEmpty else { throw TVFileServerError.invalidAddress }

        var urlStr = "smb://\(host)"
        if let port = config.port, port > 0, port != 445, !host.contains(":") {
            urlStr += ":\(port)"
        }
        guard let url = URL(string: urlStr) else { throw TVFileServerError.invalidAddress }

        let user = config.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let credential: URLCredential? = user.isEmpty
            ? nil
            : URLCredential(user: user, password: config.password, persistence: .forSession)

        guard let mgr = SMB2Manager(url: url, domain: config.domain, credential: credential) else {
            throw TVFileServerError.smbInitFailed
        }
        mgr.timeout = 25
        return mgr
    }

    private func ensureSMBShareConnected(config: TVFileServerConfig) async throws -> SMB2Manager {
        let share = config.cleanShare
        guard !share.isEmpty else { throw TVFileServerError.missingShareName }

        let key = "\(config.cleanHost.lowercased())|\(config.port ?? 445)|\(share.lowercased())|\(config.username)|\(config.password)|\(config.domain)"
        if let existing = smbManager, smbConnectedKey == key {
            return existing
        }

        if let old = smbManager {
            try? await old.disconnectShare(gracefully: false)
        }
        let mgr = try makeSMBManager(config: config)
        try await mgr.connectShare(name: share)
        smbManager = mgr
        smbConnectedKey = key
        return mgr
    }

    private func smbSharePath(relativePath: String, config: TVFileServerConfig) -> String {
        let base = config.cleanBasePath
        let rel = TVNASMetadataParser.normalizeRelativePath(relativePath)
        if base.isEmpty { return rel }
        if rel.isEmpty { return base }
        return "\(base)/\(rel)"
    }

    private func listSMBDirectory(relativePath: String, config: TVFileServerConfig) async throws -> [TVFileServerEntry] {
        let mgr = try await ensureSMBShareConnected(config: config)
        let smbPath = smbSharePath(relativePath: relativePath, config: config)
        let rawItems = try await mgr.contentsOfDirectory(atPath: smbPath, recursive: false)

        var entries: [TVFileServerEntry] = []
        entries.reserveCapacity(rawItems.count)

        for dict in rawItems {
            guard let name = dict[.nameKey] as? String else { continue }
            if name == "." || name == ".." || name.hasPrefix("._") || name == ".DS_Store" {
                continue
            }
            let isDir = (dict[.isDirectoryKey] as? Bool) ?? false
            let size: Int64 = {
                if let i = dict[.fileSizeKey] as? Int64 { return i }
                if let n = dict[.fileSizeKey] as? NSNumber { return n.int64Value }
                return 0
            }()
            let modDate = dict[.contentModificationDateKey] as? Date
            let childRel = relativePath.isEmpty ? name : "\(relativePath)/\(name)"

            entries.append(TVFileServerEntry(
                name: name,
                relativePath: childRel,
                isDirectory: isDir,
                fileSize: size,
                modifiedAt: modDate
            ))
        }

        return Self.sortEntries(entries)
    }

    // MARK: - WebDAV & HTTP Internals

    private func buildHTTPURL(relativePath: String, isDirectory: Bool, config: TVFileServerConfig) throws -> URL {
        var raw = config.cleanHost
        guard !raw.isEmpty else { throw TVFileServerError.invalidAddress }
        if !raw.lowercased().hasPrefix("http://") && !raw.lowercased().hasPrefix("https://") {
            raw = "http://" + raw
        }
        while raw.hasSuffix("/") { raw.removeLast() }

        guard var comps = URLComponents(string: raw) else {
            throw TVFileServerError.invalidAddress
        }
        if comps.port == nil, let port = config.port, port > 0 {
            comps.port = port
        }

        var pathSegments = comps.path.split(separator: "/").map(String.init)
        if !config.cleanBasePath.isEmpty {
            pathSegments.append(contentsOf: config.cleanBasePath.split(separator: "/").map(String.init))
        }
        if !relativePath.isEmpty {
            pathSegments.append(contentsOf: relativePath.split(separator: "/").map(String.init))
        }

        var joinedPath = "/" + pathSegments.joined(separator: "/")
        if isDirectory && !joinedPath.hasSuffix("/") {
            joinedPath += "/"
        }
        comps.path = joinedPath

        guard let url = comps.url else { throw TVFileServerError.invalidAddress }
        return url
    }

    private func applyHTTPAuth(_ request: inout URLRequest, config: TVFileServerConfig) {
        let user = config.username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty || !config.password.isEmpty else { return }
        let token = Data("\(user):\(config.password)".utf8).base64EncodedString()
        request.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
    }

    private func validateHTTP(_ response: URLResponse, path: String) throws {
        guard let http = response as? HTTPURLResponse else {
            throw TVFileServerError.emptyResponse
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw TVFileServerError.authenticationFailed
        }
        if http.statusCode == 404 {
            throw TVFileServerError.notFound(path)
        }
        guard (200...299).contains(http.statusCode) else {
            throw TVFileServerError.httpError(http.statusCode)
        }
    }

    private func listWebDAVDirectory(relativePath: String, config: TVFileServerConfig) async throws -> [TVFileServerEntry] {
        let url = try buildHTTPURL(relativePath: relativePath, isDirectory: true, config: config)
        var req = URLRequest(url: url)
        req.httpMethod = "PROPFIND"
        req.setValue("1", forHTTPHeaderField: "Depth")
        req.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:">
          <d:prop>
            <d:displayname/>
            <d:resourcetype/>
            <d:getcontentlength/>
            <d:getlastmodified/>
          </d:prop>
        </d:propfind>
        """.utf8)
        applyHTTPAuth(&req, config: config)

        let (data, resp) = try await session.data(for: req)
        try validateHTTP(resp, path: relativePath)

        let parsed = TVWebDAVParser.parseMultiStatus(
            xmlData: data,
            requestURL: url,
            parentRelativePath: relativePath
        )
        return Self.sortEntries(parsed)
    }

    private func listHTTPDirectory(relativePath: String, config: TVFileServerConfig) async throws -> [TVFileServerEntry] {
        let url = try buildHTTPURL(relativePath: relativePath, isDirectory: true, config: config)
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        applyHTTPAuth(&req, config: config)

        let (data, resp) = try await session.data(for: req)
        try validateHTTP(resp, path: relativePath)

        let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        let parsed = TVHTTPDirectoryParser.parseHTML(
            html: html,
            directoryURL: url,
            parentRelativePath: relativePath
        )
        return Self.sortEntries(parsed)
    }

    private static func sortEntries(_ entries: [TVFileServerEntry]) -> [TVFileServerEntry] {
        entries.sorted { a, b in
            if a.isDirectory != b.isDirectory {
                return a.isDirectory
            }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
}

// MARK: - Thread-Safe Collector for Bounded SMB Reads

private final class SMBByteCollector: @unchecked Sendable {
    private let lock = NSLock()
    private let maxBytes: Int
    private var buffer = Data()

    init(maxBytes: Int) {
        self.maxBytes = maxBytes
        self.buffer.reserveCapacity(min(maxBytes, 131_072))
    }

    func append(_ chunk: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let remaining = maxBytes - buffer.count
        guard remaining > 0 else { return false }
        if chunk.count >= remaining {
            buffer.append(chunk.prefix(remaining))
            return false
        } else {
            buffer.append(chunk)
            return true
        }
    }

    func result() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return buffer
    }
}

private final class SMBStreamState: @unchecked Sendable {
    private let lock = NSLock()
    private var remaining: Int64
    private var cancelled: Bool = false

    init(remaining: Int64) {
        self.remaining = max(0, remaining)
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    var shouldContinue: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !cancelled && remaining > 0
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func consume(_ chunk: Data) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled, remaining > 0 else { return nil }
        let take = Int(min(Int64(chunk.count), remaining))
        remaining -= Int64(take)
        return take == chunk.count ? chunk : chunk.prefix(take)
    }
}

// MARK: - WebDAV Multi-Status XML Parser

enum TVWebDAVParser {
    static func parseMultiStatus(
        xmlData: Data,
        requestURL: URL,
        parentRelativePath: String
    ) -> [TVFileServerEntry] {
        let delegate = Delegate(requestURL: requestURL, parentRelativePath: parentRelativePath)
        let parser = XMLParser(data: xmlData)
        parser.delegate = delegate
        parser.parse()
        return delegate.entries
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        let requestPathNormalized: String
        let parentRelativePath: String
        var entries: [TVFileServerEntry] = []

        private var inResponse = false
        private var currentElement = ""
        private var currentHref = ""
        private var currentDisplayName = ""
        private var currentContentLength = ""
        private var currentLastModified = ""
        private var currentIsCollection = false

        private static let rfc1123Formatter: DateFormatter = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(secondsFromGMT: 0)
            f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            return f
        }()

        init(requestURL: URL, parentRelativePath: String) {
            let decoded = requestURL.path.removingPercentEncoding ?? requestURL.path
            self.requestPathNormalized = Self.stripSlashes(decoded)
            self.parentRelativePath = parentRelativePath
        }

        private static func stripSlashes(_ p: String) -> String {
            p.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }

        private static func localName(_ qName: String) -> String {
            if let colon = qName.lastIndex(of: ":") {
                return String(qName[qName.index(after: colon)...]).lowercased()
            }
            return qName.lowercased()
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let name = Self.localName(elementName)
            currentElement = name
            if name == "response" {
                inResponse = true
                currentHref = ""
                currentDisplayName = ""
                currentContentLength = ""
                currentLastModified = ""
                currentIsCollection = false
            } else if name == "collection" && inResponse {
                currentIsCollection = true
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard inResponse else { return }
            switch currentElement {
            case "href": currentHref += string
            case "displayname": currentDisplayName += string
            case "getcontentlength": currentContentLength += string
            case "getlastmodified": currentLastModified += string
            default: break
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let name = Self.localName(elementName)
            if name == "response" && inResponse {
                inResponse = false
                finalizeResponse()
            }
            currentElement = ""
        }

        private func finalizeResponse() {
            let rawHref = currentHref.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawHref.isEmpty else { return }

            let rawPath: String
            if let parsedURL = URL(string: rawHref), parsedURL.scheme != nil {
                rawPath = parsedURL.path
            } else {
                rawPath = rawHref
            }
            let decodedPath = rawPath.removingPercentEncoding ?? rawPath
            let normPath = Self.stripSlashes(decodedPath)

            // Skip the queried directory itself
            if normPath == requestPathNormalized {
                return
            }

            let isDir = currentIsCollection || rawHref.hasSuffix("/")
            let lastSegment = normPath.split(separator: "/").last.map(String.init) ?? ""
            let display = currentDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = lastSegment.isEmpty ? display : lastSegment

            guard !name.isEmpty, name != ".", name != "..", !name.hasPrefix("._"), name != ".DS_Store" else {
                return
            }

            let childRel = parentRelativePath.isEmpty ? name : "\(parentRelativePath)/\(name)"
            let size = Int64(currentContentLength.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            let modDate = Self.rfc1123Formatter.date(from: currentLastModified.trimmingCharacters(in: .whitespacesAndNewlines))

            entries.append(TVFileServerEntry(
                name: name,
                relativePath: childRel,
                isDirectory: isDir,
                fileSize: size,
                modifiedAt: modDate
            ))
        }
    }
}

// MARK: - HTTP HTML Directory Listing Parser (Nginx / Apache / Caddy / Python http.server)

enum TVHTTPDirectoryParser {
    static func parseHTML(
        html: String,
        directoryURL: URL,
        parentRelativePath: String
    ) -> [TVFileServerEntry] {
        guard let regex = try? NSRegularExpression(
            pattern: #"<a\s+[^>]*href\s*=\s*(?:"([^"]+)"|'([^']+)'|([^\s>]+))"#,
            options: [.caseInsensitive]
        ) else {
            return []
        }

        let dirPathNorm = directoryURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let nsHTML = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length))
        var seen: Set<String> = []
        var entries: [TVFileServerEntry] = []

        for match in matches {
            var rawHref = ""
            for group in 1...3 {
                let r = match.range(at: group)
                if r.location != NSNotFound {
                    rawHref = nsHTML.substring(with: r)
                    break
                }
            }
            rawHref = rawHref
                .replacingOccurrences(of: "&amp;", with: "&")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            if rawHref.isEmpty || rawHref.hasPrefix("?") || rawHref.hasPrefix("#") || rawHref.hasPrefix("javascript:") || rawHref.hasPrefix("mailto:") {
                continue
            }
            if rawHref == "/" || rawHref == "./" || rawHref == "../" || rawHref == ".." || rawHref == "." {
                continue
            }

            guard let resolved = URL(string: rawHref, relativeTo: directoryURL)?.absoluteURL else { continue }
            // Keep links on the same host & inside the current directory
            if resolved.host?.lowercased() != directoryURL.host?.lowercased() { continue }

            let resolvedPath = (resolved.path.removingPercentEncoding ?? resolved.path)
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

            // Must be a direct child of current directory
            if resolvedPath == dirPathNorm || resolvedPath.isEmpty { continue }
            let relativeSegment: String
            if dirPathNorm.isEmpty {
                relativeSegment = resolvedPath
            } else if resolvedPath.hasPrefix(dirPathNorm + "/") {
                relativeSegment = String(resolvedPath.dropFirst(dirPathNorm.count + 1))
            } else {
                continue
            }

            if relativeSegment.isEmpty || relativeSegment.contains("/") { continue }
            if relativeSegment == "." || relativeSegment == ".." || relativeSegment.hasPrefix("._") || relativeSegment == ".DS_Store" {
                continue
            }
            guard !seen.contains(relativeSegment) else { continue }
            seen.insert(relativeSegment)

            let isDir = rawHref.hasSuffix("/")
            let childRel = parentRelativePath.isEmpty ? relativeSegment : "\(parentRelativePath)/\(relativeSegment)"
            entries.append(TVFileServerEntry(
                name: relativeSegment,
                relativePath: childRel,
                isDirectory: isDir,
                fileSize: 0,
                modifiedAt: nil
            ))
        }
        return entries
    }
}
