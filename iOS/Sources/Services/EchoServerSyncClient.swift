import Foundation

/// HTTP & offline sync client for standalone My Echo Server (Unraid / Docker / LAN / Tailscale / Cloudflare).
/// Keeps cached full catalog metadata, selective offline downloads in `MyEchoLibrary/ServerTracks/`,
/// shared artwork cache, play reporting, and podcast feed sync-back.
actor EchoServerSyncClient {
    let libraryRootURL: URL
    let serverTracksDir: URL
    let serverCatalogDir: URL
    let artworkDir: URL
    let catalogFileURL: URL
    let selectionFileURL: URL

    private let session: URLSession
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        let frac = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let std = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
        d.dateDecodingStrategy = .custom { dec in
            let c = try dec.singleValueContainer()
            if let s = try? c.decode(String.self) {
                if let dt = try? frac.parse(s) { return dt }
                if let dt = try? std.parse(s) { return dt }
                return Date()
            }
            if let ts = try? c.decode(Double.self) {
                return Date(timeIntervalSince1970: ts)
            }
            return Date()
        }
        return d
    }()
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.libraryRootURL = docs.appendingPathComponent("MyEchoLibrary", isDirectory: true)
        self.serverTracksDir = libraryRootURL.appendingPathComponent("ServerTracks", isDirectory: true)
        self.serverCatalogDir = libraryRootURL.appendingPathComponent("ServerCatalog", isDirectory: true)
        self.artworkDir = libraryRootURL.appendingPathComponent("Artwork", isDirectory: true)
        self.catalogFileURL = serverCatalogDir.appendingPathComponent("catalog.json")
        self.selectionFileURL = serverCatalogDir.appendingPathComponent("offline-selection.json")

        let fm = FileManager.default
        try? fm.createDirectory(at: serverTracksDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: serverCatalogDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: artworkDir, withIntermediateDirectories: true)

        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 25
        cfg.timeoutIntervalForResource = 300
        self.session = URLSession(configuration: cfg)
    }

    // MARK: - URL Helpers

    nonisolated static func normalizeBase(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.lowercased().hasPrefix("http://") && !trimmed.lowercased().hasPrefix("https://") {
            trimmed = "http://" + trimmed
        }
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        return trimmed
    }

    nonisolated static func artworkURL(serverURL: String, pin: String, hash: String?, fullSize: Bool = false) -> URL? {
        guard let hash, !hash.isEmpty, let base = normalizeBase(serverURL) else { return nil }
        let cleanPin = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        var q = "token=\(cleanPin.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? cleanPin)"
        if fullSize { q += "&size=full" }
        return URL(string: "\(base)/api/v1/artwork/\(hash)?\(q)")
    }

    nonisolated static func trackStreamURL(serverURL: String, pin: String, trackID: String, transcodeMP3: Bool) -> URL? {
        guard !trackID.isEmpty, let base = normalizeBase(serverURL) else { return nil }
        let cleanPin = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        let encodedID = trackID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? trackID
        var q = "token=\(cleanPin.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? cleanPin)"
        if transcodeMP3 { q += "&transcode=1" }
        return URL(string: "\(base)/api/v1/catalog/track/\(encodedID)?\(q)")
    }

    // MARK: - Local Cache & Storage

    func loadCachedCatalog() -> EchoServerFullCatalogPayload? {
        guard let data = try? Data(contentsOf: catalogFileURL) else { return nil }
        return try? decoder.decode(EchoServerFullCatalogPayload.self, from: data)
    }

    func saveCachedCatalog(_ catalog: EchoServerFullCatalogPayload) {
        if let data = try? encoder.encode(catalog) {
            try? data.write(to: catalogFileURL, options: .atomic)
        }
    }

    func loadOfflineSelection() -> EchoServerOfflineSelection {
        guard let data = try? Data(contentsOf: selectionFileURL),
              let sel = try? decoder.decode(EchoServerOfflineSelection.self, from: data) else {
            return EchoServerOfflineSelection()
        }
        return sel
    }

    func saveOfflineSelection(_ selection: EchoServerOfflineSelection) {
        if let data = try? encoder.encode(selection) {
            try? data.write(to: selectionFileURL, options: .atomic)
        }
    }

    nonisolated static func safeFileComponent(_ id: String) -> String {
        id.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
    }

    func localTrackFileURL(for track: SyncedTrack, transcodeMP3: Bool = false) -> URL {
        let ext = transcodeMP3 ? "mp3" : (track.fileExtension.isEmpty ? "flac" : track.fileExtension.lowercased())
        return serverTracksDir.appendingPathComponent("\(Self.safeFileComponent(track.id)).\(ext)")
    }

    func existingLocalTrackURL(for track: SyncedTrack) -> URL? {
        let orig = localTrackFileURL(for: track, transcodeMP3: false)
        if FileManager.default.fileExists(atPath: orig.path) { return orig }
        let mp3 = localTrackFileURL(for: track, transcodeMP3: true)
        if FileManager.default.fileExists(atPath: mp3.path) { return mp3 }
        return nil
    }

    func downloadedTrackIDs(for tracks: [SyncedTrack]) -> Set<String> {
        var result: Set<String> = []
        for t in tracks where existingLocalTrackURL(for: t) != nil {
            result.insert(t.id)
        }
        return result
    }

    func offlineStorageBytes() -> Int64 {
        let fm = FileManager.default
        var total: Int64 = 0
        if let urls = try? fm.contentsOfDirectory(at: serverTracksDir, includingPropertiesForKeys: [.fileSizeKey]) {
            for u in urls {
                if let sz = (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
                    total += Int64(sz)
                }
            }
        }
        return total
    }

    // MARK: - Core Server Endpoints

    func ping(serverURL: String, pin: String, timeout: TimeInterval? = nil) async throws -> EchoServerPingPayload {
        var req = try buildRequest(serverURL: serverURL, path: "/api/v1/ping", pin: pin)
        if let timeout {
            req.timeoutInterval = timeout
        }
        let (data, resp) = try await session.data(for: req)
        try validateHTTP(resp)
        return try decoder.decode(EchoServerPingPayload.self, from: data)
    }

    func fetchFullCatalog(serverURL: String, pin: String) async throws -> EchoServerFullCatalogPayload {
        var req = try buildRequest(serverURL: serverURL, path: "/api/v1/catalog/full", pin: pin)
        req.setValue("gzip", forHTTPHeaderField: "Accept-Encoding")
        let (data, resp) = try await session.data(for: req)
        try validateHTTP(resp)
        let catalog = try decoder.decode(EchoServerFullCatalogPayload.self, from: data)
        saveCachedCatalog(catalog)
        return catalog
    }

    func downloadTrackOffline(
        track: SyncedTrack,
        serverURL: String,
        pin: String,
        transcodeMP3: Bool
    ) async throws -> URL {
        if let existing = existingLocalTrackURL(for: track) {
            return existing
        }
        let encodedID = track.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? track.id
        let path = "/api/v1/catalog/track/\(encodedID)" + (transcodeMP3 ? "?transcode=1" : "")
        let req = try buildRequest(serverURL: serverURL, path: path, pin: pin)
        let (tempURL, resp) = try await session.download(for: req)
        try validateHTTP(resp)

        let dest = localTrackFileURL(for: track, transcodeMP3: transcodeMP3)
        if FileManager.default.fileExists(atPath: dest.path) {
            try? FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.moveItem(at: tempURL, to: dest)

        if let hash = track.artworkHash, !hash.isEmpty {
            await cacheArtworkIfNeeded(hash: hash, serverURL: serverURL, pin: pin)
        }
        return dest
    }

    func cacheArtworkIfNeeded(hash: String, serverURL: String, pin: String) async {
        let dest = artworkDir.appendingPathComponent("\(hash).jpg")
        guard !FileManager.default.fileExists(atPath: dest.path) else { return }
        if let req = try? buildRequest(serverURL: serverURL, path: "/api/v1/artwork/\(hash)", pin: pin),
           let (artData, resp) = try? await session.data(for: req),
           let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode), !artData.isEmpty {
            try? artData.write(to: dest, options: .atomic)
        }
    }

    /// Computes all tracks that should be kept offline for the given Echo Server offline selection,
    /// downloads missing audio & artwork, and removes unpinned ServerTracks files.
    func syncPinnedOfflineContent(
        catalog: EchoServerFullCatalogPayload,
        selection: EchoServerOfflineSelection,
        serverURL: String,
        pin: String,
        transcodeMP3: Bool,
        onProgress: @escaping @Sendable (WiFiSyncEngine.SyncProgressUpdate) -> Void
    ) async throws -> Set<String> {
        let pinnedAlbumKeys = Set(selection.pinnedAlbumKeys.map { $0.lowercased() })
        let pinnedPlaylistIDs = Set(selection.pinnedPlaylistIDs.map { $0.lowercased() })
        var targetTrackIDs = selection.pinnedTrackIDs

        for pl in catalog.playlists where pinnedPlaylistIDs.contains(pl.id.lowercased()) {
            targetTrackIDs.formUnion(pl.trackIDs)
        }
        for tr in catalog.tracks where pinnedAlbumKeys.contains(tr.albumKey) {
            targetTrackIDs.insert(tr.id)
        }

        let targetTracks = catalog.tracks.filter { targetTrackIDs.contains($0.id) }
        let tracksToDownload = targetTracks.filter { existingLocalTrackURL(for: $0) == nil }

        // Cache artwork for pinned tracks, podcast feeds, and playlist cover art
        var artworkHashes = Set(targetTracks.compactMap(\.artworkHash))
        artworkHashes.formUnion(catalog.podcastFeeds.compactMap(\.artworkHash))
        let trackByID = Dictionary(uniqueKeysWithValues: catalog.tracks.map { ($0.id, $0) })
        for pl in catalog.playlists {
            if let firstID = pl.trackIDs.first, let h = trackByID[firstID]?.artworkHash {
                artworkHashes.insert(h)
            }
        }
        let neededArt = artworkHashes.filter {
            !FileManager.default.fileExists(atPath: artworkDir.appendingPathComponent("\($0).jpg").path)
        }

        let totalWork = max(1, tracksToDownload.count + neededArt.count)
        var done = 0

        for hash in neededArt {
            await cacheArtworkIfNeeded(hash: hash, serverURL: serverURL, pin: pin)
            done += 1
            onProgress(WiFiSyncEngine.SyncProgressUpdate(phase: "Syncing artwork", completed: done, total: totalWork, currentTitle: ""))
        }

        for tr in tracksToDownload {
            onProgress(WiFiSyncEngine.SyncProgressUpdate(phase: "Downloading offline music", completed: done, total: totalWork, currentTitle: "\(tr.artist) — \(tr.title)"))
            _ = try await downloadTrackOffline(track: tr, serverURL: serverURL, pin: pin, transcodeMP3: transcodeMP3)
            done += 1
            onProgress(WiFiSyncEngine.SyncProgressUpdate(phase: "Downloading offline music", completed: done, total: totalWork, currentTitle: tr.title))
        }

        // Remove ServerTracks files no longer pinned (never touches Mac Tracks/ or NavidromeOffline/)
        let keepFileNames = Set(targetTracks.flatMap { tr in
            [
                localTrackFileURL(for: tr, transcodeMP3: false).lastPathComponent,
                localTrackFileURL(for: tr, transcodeMP3: true).lastPathComponent
            ]
        })
        if let existing = try? FileManager.default.contentsOfDirectory(at: serverTracksDir, includingPropertiesForKeys: nil) {
            for file in existing where !keepFileNames.contains(file.lastPathComponent) {
                try? FileManager.default.removeItem(at: file)
            }
        }

        onProgress(WiFiSyncEngine.SyncProgressUpdate(phase: "Up to date", completed: totalWork, total: totalWork, currentTitle: ""))
        return downloadedTrackIDs(for: catalog.tracks)
    }

    func removeUnpinnedFiles(catalog: EchoServerFullCatalogPayload, selection: EchoServerOfflineSelection) {
        let pinnedAlbumKeys = Set(selection.pinnedAlbumKeys.map { $0.lowercased() })
        let pinnedPlaylistIDs = Set(selection.pinnedPlaylistIDs.map { $0.lowercased() })
        var targetTrackIDs = selection.pinnedTrackIDs
        for pl in catalog.playlists where pinnedPlaylistIDs.contains(pl.id.lowercased()) {
            targetTrackIDs.formUnion(pl.trackIDs)
        }
        for tr in catalog.tracks where pinnedAlbumKeys.contains(tr.albumKey) {
            targetTrackIDs.insert(tr.id)
        }
        let keepTracks = catalog.tracks.filter { targetTrackIDs.contains($0.id) }
        let keepNames = Set(keepTracks.flatMap { tr in
            [
                localTrackFileURL(for: tr, transcodeMP3: false).lastPathComponent,
                localTrackFileURL(for: tr, transcodeMP3: true).lastPathComponent
            ]
        })
        if let existing = try? FileManager.default.contentsOfDirectory(at: serverTracksDir, includingPropertiesForKeys: nil) {
            for file in existing where !keepNames.contains(file.lastPathComponent) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    // MARK: - Play Count & Podcast Sync-Back

    func reportPlayed(serverURL: String, pin: String, trackID: String) async {
        guard !trackID.isEmpty,
              var req = try? buildRequest(serverURL: serverURL, path: "/api/v2/web/played", pin: pin) else { return }
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["trackId": trackID])
        _ = try? await session.data(for: req)
    }

    func pushPodcastFeed(serverURL: String, pin: String, feed: SyncedPodcastFeed) async throws {
        var req = try buildRequest(serverURL: serverURL, path: "/api/v2/sync/state", pin: pin)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")

        struct OutgoingPodcast: Encodable {
            var id: String
            var title: String
            var author: String
            var description: String
            var feedURL: String
            var artworkURL: String?
            var artworkHash: String?
            var episodesToKeep: Int
            var isSelectedForAutoSync: Bool
            var updatedAt: Date
        }
        struct Payload: Encodable {
            var podcasts: [OutgoingPodcast]
        }
        let body = Payload(podcasts: [
            OutgoingPodcast(
                id: feed.id,
                title: feed.title,
                author: feed.author,
                description: feed.description,
                feedURL: feed.feedURL,
                artworkURL: feed.artworkURL,
                artworkHash: feed.artworkHash,
                episodesToKeep: feed.episodesToKeep,
                isSelectedForAutoSync: feed.isSelectedForAutoSync,
                updatedAt: Date()
            )
        ])
        req.httpBody = try encoder.encode(body)
        let (_, resp) = try await session.data(for: req)
        try validateHTTP(resp)
    }

    // MARK: - Internals

    private func buildRequest(serverURL: String, path: String, pin: String) throws -> URLRequest {
        guard let base = Self.normalizeBase(serverURL),
              let url = URL(string: base + path) else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url)
        req.setValue(pin.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "X-Echo-Token")
        return req
    }

    private func validateHTTP(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 401 {
            throw NSError(
                domain: "MyEchoiOS.EchoServer",
                code: 401,
                userInfo: [NSLocalizedDescriptionKey: "Invalid 6-digit Server PIN — check My Echo Server Settings."]
            )
        }
        if http.statusCode == 403 {
            throw NSError(
                domain: "MyEchoiOS.EchoServer",
                code: 403,
                userInfo: [NSLocalizedDescriptionKey: "Admin PIN required for this My Echo Server action."]
            )
        }
        guard (200...299).contains(http.statusCode) else {
            throw NSError(
                domain: "MyEchoiOS.EchoServer",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "My Echo Server returned HTTP \(http.statusCode)"]
            )
        }
    }
}
