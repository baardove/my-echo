import Foundation
import Observation

enum TVLibrarySource: String, CaseIterable, Identifiable {
    case mac = "My Echo Mac"
    case navidrome = "Navidrome"
    case nas = "NAS / Files"
    var id: String { rawValue }
}

enum TVLibraryTapMode: String, CaseIterable, Identifiable {
    case playNow = "Play Now"
    case addToQueue = "Add to Queue"
    var id: String { rawValue }
}

enum TVPartyAudioOutput: String, CaseIterable, Identifiable {
    case mac = "Mac"
    case tv = "TV"
    case both = "Both"
    var id: String { rawValue }
}

enum TVTab: Hashable {
    case home
    case library
    case nowPlaying
    case partyTV
    case podcasts
    case macRemote
    case search
    case servers
}

@MainActor
@Observable
final class TVEchoStore {
    static let presetMacTailscaleURL = "http://100.86.21.27:48721"
    static let presetUnraidEchoServerTailscaleURL = "http://100.92.217.88:48721"
    static let presetUnraidTailscaleNavidromeURL = "http://100.92.217.88:4533"

    let macClient = MacCatalogClient()
    let navidromeClient = TVNavidromeClient()
    let fileServerClient = TVFileServerClient()
    let nasProxy: TVLocalNASProxyServer
    let podcastService = TVPodcastService()
    let bonjourBrowser = TVBonjourMacBrowser()
    let nasBonjourBrowser = TVBonjourFileServerBrowser()
    let player = TVAudioPlayer()
    private let partyRendererID: String = "apple-tv-\(UUID().uuidString.prefix(8))"

    // Navigation
    var selectedTab: TVTab = .home
    var activeSource: TVLibrarySource = .mac {
        didSet { defaults.set(activeSource.rawValue, forKey: "tv.activeSource") }
    }
    var isNowPlayingPresented: Bool = false
    var libraryTapMode: TVLibraryTapMode = .playNow {
        didSet { defaults.set(libraryTapMode.rawValue, forKey: "tv.libraryTapMode") }
    }

    func openNowPlaying() {
        if selectedTab != .nowPlaying {
            isNowPlayingPresented = true
        }
    }

    // Echo Server / Mac Connection & Full Library Catalog
    var macServerURL: String = ""
    var macTailscaleURL: String = presetMacTailscaleURL
    var pairingPIN: String = ""
    var discoveredMacs: [TVDiscoveredMacServer] = []
    var macServerName: String = ""
    var connectedServerKind: String = "mac" // "echo-server" (Unraid Docker) or "mac"
    var isConnectedToMac: Bool = false
    var isConnectedToEchoServer: Bool { isConnectedToMac && connectedServerKind == "echo-server" }
    var isLoadingMacCatalog: Bool = false
    var macStatusText: String = "Searching for My Echo Server or Mac..."
    var macError: String?

    var tracks: [TVTrack] = []
    var tracksByID: [String: TVTrack] = [:]
    var albums: [TVAlbumGroup] = []
    var recentAlbums: [TVAlbumGroup] = []
    var artists: [TVArtistGroup] = []
    var playlists: [TVPlaylist] = []
    var albumEditorialByKey: [String: TVAlbumEditorial] = [:]
    var artistEditorialByKey: [String: TVArtistEditorial] = [:]

    // Podcasts
    var podcastFeeds: [TVPodcastFeed] = []
    var episodesByShowID: [String: [TVPodcastEpisode]] = [:]
    var isRefreshingPodcasts: Bool = false
    var podcastStatusMessage: String?

    // Navidrome
    var navidromeConfig: TVNavidromeConfig = TVNavidromeConfig()
    var navidromeStatusText: String?
    var navidromeError: String?
    var isLoadingNavidrome: Bool = false
    var navidromeAlbumListType: String = "newest" {
        didSet { defaults.set(navidromeAlbumListType, forKey: "tv.navidromeAlbumListType") }
    }
    var navidromeAlbums: [TVNavidromeAlbum] = []
    var navidromeArtists: [TVNavidromeArtist] = []
    var navidromePlaylists: [TVNavidromePlaylist] = []

    // NAS / File Server (SMB2/3, WebDAV & HTTP File Server)
    var fileServerConfig: TVFileServerConfig = TVFileServerConfig()
    var discoveredFileServers: [TVDiscoveredFileServer] = []
    var availableSMBShares: [String] = []
    var isLoadingSMBShares: Bool = false
    var isConnectedToNAS: Bool = false
    var isScanningNAS: Bool = false
    var nasScanProgressText: String = ""
    var nasStatusText: String?
    var nasError: String?
    var nasIndexSource: String = ""
    var nasProxyPort: UInt16 = 0

    var nasTracks: [TVNASTrack] = []
    var nasAlbums: [TVNASAlbumGroup] = []
    var nasRecentAlbums: [TVNASAlbumGroup] = []
    var nasArtists: [TVNASArtistGroup] = []

    var nasBrowsePath: String = ""
    var nasBrowseEntries: [TVFileServerEntry] = []
    var isLoadingNASFolder: Bool = false
    var nasBrowseError: String?

    // Search (Unified across Mac + Navidrome + NAS)
    var searchQuery: String = ""
    var navidromeSearchArtists: [TVNavidromeArtist] = []
    var navidromeSearchAlbums: [TVNavidromeAlbum] = []
    var navidromeSearchSongs: [TVNavidromeSong] = []
    var isSearchingNavidrome: Bool = false

    // Mac Remote Control
    var remoteState: TVRemotePlaybackState?
    var remoteError: String?
    var isSendingRemoteCommand: Bool = false

    // Party Mode TV Display & Audio Output Routing
    var partyStatus: TVPartyStatus = TVPartyStatus()
    var partyState: TVPartyPlaylistState?
    var partyAudioOutput: TVPartyAudioOutput = .mac
    var standalonePartyURL: String = ""
    var partyError: String?
    private var macMutedByPartyTV: Bool = false

    // Toast feedback
    var toastMessage: String?

    private let defaults = UserDefaults.standard
    private var remotePollTask: Task<Void, Never>?
    private var partyPollTask: Task<Void, Never>?
    private var navSearchTask: Task<Void, Never>?
    private var nasScanTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?

    private var cachedMacCatalogVersion: String?

    init() {
        self.nasProxy = TVLocalNASProxyServer(client: fileServerClient)
        loadSettings()
        nasProxy.updateConfig(fileServerConfig)
        loadCachedMacCatalog()
        loadCachedNavidromeHome()
        loadCachedNASCatalog()
        player.onNavidromeStreamPlayed = { [weak self] songID in
            guard let self, self.navidromeConfig.isConfigured else { return }
            let cfg = self.navidromeConfig
            Task { await self.navidromeClient.scrobble(songID: songID, config: cfg) }
        }
        player.onPartyTrackEnded = { [weak self] trackID in
            guard let self, self.isConnectedToEchoServer else { return }
            Task { await self.notifyServerPartyTrackEnded(trackID: trackID) }
        }
        setupBonjour()

        let shouldLoadMac = !effectiveMacURL.isEmpty && !pairingPIN.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let shouldLoadNav = navidromeConfig.isConfigured && (navidromeConfig.isEnabled || activeSource == .navidrome)
        let shouldLoadNAS = fileServerConfig.isConfigured && (fileServerConfig.isEnabled || activeSource == .nas)

        Task {
            await ensureNASProxyStarted()
            if shouldLoadNAS {
                await browseNASFolder("")
            }
        }

        if shouldLoadMac {
            Task {
                await refreshMacCatalog(silent: true)
                if !isConnectedToMac && tracks.isEmpty {
                    if fileServerConfig.isEnabled && fileServerConfig.isConfigured {
                        activeSource = .nas
                    } else if navidromeConfig.isEnabled && navidromeConfig.isConfigured {
                        activeSource = .navidrome
                    }
                }
            }
        }
        if shouldLoadNav {
            Task {
                await refreshNavidromeHome()
            }
        }
    }

    // MARK: - Persistence

    private func loadSettings() {
        macServerURL = defaults.string(forKey: "tv.macServerURL") ?? ""
        macTailscaleURL = defaults.string(forKey: "tv.macTailscaleURL") ?? Self.presetMacTailscaleURL
        pairingPIN = defaults.string(forKey: "tv.pairingPIN") ?? ""
        standalonePartyURL = defaults.string(forKey: "tv.standalonePartyURL") ?? ""
        if let savedSource = defaults.string(forKey: "tv.activeSource"),
           let parsedSource = TVLibrarySource(rawValue: savedSource) {
            activeSource = parsedSource
        }
        if let savedTapMode = defaults.string(forKey: "tv.libraryTapMode"),
           let parsedTapMode = TVLibraryTapMode(rawValue: savedTapMode) {
            libraryTapMode = parsedTapMode
        }
        if let savedListType = defaults.string(forKey: "tv.navidromeAlbumListType"), !savedListType.isEmpty {
            navidromeAlbumListType = savedListType
        }
        if let savedOutput = defaults.string(forKey: "tv.partyAudioOutput"),
           let parsedOutput = TVPartyAudioOutput(rawValue: savedOutput) {
            partyAudioOutput = parsedOutput
        }

        if let data = defaults.data(forKey: "tv.navidromeConfig"),
           let decoded = try? JSONDecoder().decode(TVNavidromeConfig.self, from: data) {
            navidromeConfig = decoded
        } else {
            navidromeConfig = TVNavidromeConfig(
                isEnabled: false,
                serverURL: Self.presetUnraidTailscaleNavidromeURL,
                savedAddresses: [
                    TVNavidromeServerAddress(label: "Tailscale", url: Self.presetUnraidTailscaleNavidromeURL)
                ],
                username: "",
                password: "",
                streamQuality: .original
            )
        }

        if let data = defaults.data(forKey: "tv.fileServerConfig"),
           let decoded = try? JSONDecoder().decode(TVFileServerConfig.self, from: data) {
            fileServerConfig = decoded
        }
    }

    private static var macCatalogCacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("mac_catalog_cache.json")
    }

    private static var navidromeHomeCacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("navidrome_home_cache.json")
    }

    private static var nasCatalogCacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("nas_catalog_cache.json")
    }

    private struct CachedNavidromeHome: Codable, Sendable {
        var albums: [TVNavidromeAlbum]
        var artists: [TVNavidromeArtist]
        var playlists: [TVNavidromePlaylist]
    }

    private func loadCachedMacCatalog() {
        guard let url = Self.macCatalogCacheURL,
              let data = try? Data(contentsOf: url) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let catalog = try? decoder.decode(TVFullCatalogPayload.self, from: data) {
            cachedMacCatalogVersion = catalog.catalogVersion
            applyMacCatalog(catalog)
            macStatusText = "Loaded \(catalog.serverName) · \(catalog.tracks.count) tracks (syncing...)"
        }
    }

    private func saveCachedMacCatalog(_ catalog: TVFullCatalogPayload) {
        guard let url = Self.macCatalogCacheURL else { return }
        Task.detached(priority: .utility) {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            if let data = try? encoder.encode(catalog) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private func loadCachedNavidromeHome() {
        guard let url = Self.navidromeHomeCacheURL,
              let data = try? Data(contentsOf: url),
              let cached = try? JSONDecoder().decode(CachedNavidromeHome.self, from: data) else { return }
        navidromeAlbums = cached.albums
        navidromeArtists = cached.artists
        navidromePlaylists = cached.playlists
        navidromeStatusText = "\(cached.albums.count) albums · \(cached.artists.count) artists (cached)"
    }

    private func saveCachedNavidromeHome(
        albums: [TVNavidromeAlbum],
        artists: [TVNavidromeArtist],
        playlists: [TVNavidromePlaylist]
    ) {
        guard let url = Self.navidromeHomeCacheURL else { return }
        let snapshot = CachedNavidromeHome(albums: albums, artists: artists, playlists: playlists)
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    func saveMacSettings() {
        defaults.set(macServerURL, forKey: "tv.macServerURL")
        defaults.set(macTailscaleURL, forKey: "tv.macTailscaleURL")
        defaults.set(pairingPIN, forKey: "tv.pairingPIN")
        defaults.set(standalonePartyURL, forKey: "tv.standalonePartyURL")
    }

    func saveNavidromeSettings() {
        if let data = try? JSONEncoder().encode(navidromeConfig) {
            defaults.set(data, forKey: "tv.navidromeConfig")
        }
    }

    func saveFileServerSettings() {
        if let data = try? JSONEncoder().encode(fileServerConfig) {
            defaults.set(data, forKey: "tv.fileServerConfig")
        }
        nasProxy.updateConfig(fileServerConfig)
    }

    private func loadCachedNASCatalog() {
        guard let url = Self.nasCatalogCacheURL,
              let data = try? Data(contentsOf: url) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let cached = try? decoder.decode(TVNASCatalogCache.self, from: data),
              cached.serverFingerprint == fileServerConfig.fingerprint else { return }
        nasIndexSource = cached.indexSource
        applyNASTracks(cached.tracks)
        nasStatusText = "\(cached.tracks.count) tracks · \(nasAlbums.count) albums (cached)"
    }

    private func saveCachedNASCatalog(tracks: [TVNASTrack], indexSource: String, revision: Int?) {
        guard let url = Self.nasCatalogCacheURL else { return }
        let snapshot = TVNASCatalogCache(
            serverFingerprint: fileServerConfig.fingerprint,
            indexSource: indexSource,
            myEchoRevision: revision,
            scannedAt: Date(),
            tracks: tracks
        )
        Task.detached(priority: .utility) {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            if let data = try? encoder.encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    func showToast(_ message: String) {
        toastMessage = message
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled else { return }
            toastMessage = nil
        }
    }

    // MARK: - Bonjour Discovery

    private func setupBonjour() {
        bonjourBrowser.onServersUpdated = { [weak self] servers in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.discoveredMacs = servers
                if let first = servers.first {
                    if self.macServerURL.isEmpty {
                        self.macServerURL = first.baseURLString
                        self.saveMacSettings()
                    }
                    if !self.isConnectedToMac && !self.pairingPIN.isEmpty {
                        await self.refreshMacCatalog(silent: true)
                    } else if !self.isConnectedToMac {
                        self.macStatusText = "Found \(first.name) — enter 6-digit PIN in Servers"
                    }
                }
            }
        }
        bonjourBrowser.start()

        nasBonjourBrowser.onServersUpdated = { [weak self] servers in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.discoveredFileServers = servers
            }
        }
        nasBonjourBrowser.start()
    }

    func selectDiscoveredMac(_ server: TVDiscoveredMacServer) {
        macServerURL = server.baseURLString
        saveMacSettings()
        showToast("Selected \(server.name) (\(server.host))")
        if !pairingPIN.isEmpty {
            Task { await refreshMacCatalog() }
        }
    }

    // MARK: - Mac Full Catalog Loading

    var effectiveMacURL: String {
        let primary = macServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !primary.isEmpty { return primary }
        if let first = discoveredMacs.first { return first.baseURLString }
        return macTailscaleURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func macArtworkURL(for hash: String?) -> URL? {
        guard !effectiveMacURL.isEmpty, !pairingPIN.isEmpty else { return nil }
        return MacCatalogClient.artworkURL(serverURL: effectiveMacURL, pin: pairingPIN, hash: hash)
    }

    func refreshMacCatalog(silent: Bool = false) async {
        let url = effectiveMacURL
        let pin = pairingPIN.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else {
            if !silent { macError = "Select a discovered Mac or enter your Mac's LAN/Tailscale URL." }
            return
        }
        guard !pin.isEmpty else {
            if !silent { macError = "Enter your 6-digit Pairing PIN from My Echo Settings on Mac." }
            return
        }

        isLoadingMacCatalog = true
        macError = nil
        defer { isLoadingMacCatalog = false }

        do {
            let catalog = try await macClient.fetchFullCatalog(serverURL: url, pin: pin)
            if macServerURL != url {
                macServerURL = url
            }
            saveMacSettings()
            if cachedMacCatalogVersion != catalog.catalogVersion || tracks.isEmpty {
                cachedMacCatalogVersion = catalog.catalogVersion
                applyMacCatalog(catalog)
                saveCachedMacCatalog(catalog)
            } else {
                partyStatus = catalog.partyStatus
            }
            isConnectedToMac = true
            macStatusText = "Connected to \(catalog.serverName) · \(catalog.tracks.count) tracks"
            if !silent {
                showToast("Connected to \(catalog.serverName)")
            }
        } catch {
            // Try Bonjour-discovered Mac or Tailscale URL as fallback if primary URL failed
            var fallbacks: [String] = []
            if let bonjourURL = discoveredMacs.first?.baseURLString, bonjourURL != url {
                fallbacks.append(bonjourURL)
            }
            let tsURL = macTailscaleURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tsURL.isEmpty && tsURL != url && !fallbacks.contains(tsURL) {
                fallbacks.append(tsURL)
            }
            for fallbackURL in fallbacks {
                if let catalog = try? await macClient.fetchFullCatalog(serverURL: fallbackURL, pin: pin) {
                    macServerURL = fallbackURL
                    saveMacSettings()
                    if cachedMacCatalogVersion != catalog.catalogVersion || tracks.isEmpty {
                        cachedMacCatalogVersion = catalog.catalogVersion
                        applyMacCatalog(catalog)
                        saveCachedMacCatalog(catalog)
                    } else {
                        partyStatus = catalog.partyStatus
                    }
                    isConnectedToMac = true
                    macStatusText = "Connected to \(catalog.serverName) · \(catalog.tracks.count) tracks"
                    return
                }
            }
            isConnectedToMac = false
            macError = error.localizedDescription
            macStatusText = tracks.isEmpty ? "Disconnected" : "Offline (showing cached \(tracks.count) tracks)"
        }
    }

    private func applyMacCatalog(_ catalog: TVFullCatalogPayload) {
        macServerName = catalog.serverName
        connectedServerKind = catalog.serverKind ?? "mac"
        if connectedServerKind == "echo-server" && partyAudioOutput == .mac {
            partyAudioOutput = .tv
        }
        tracks = catalog.tracks
        tracksByID = Dictionary(uniqueKeysWithValues: catalog.tracks.map { ($0.id, $0) })
        playlists = catalog.playlists
        podcastFeeds = catalog.podcastFeeds
        partyStatus = catalog.partyStatus

        var albumEd: [String: TVAlbumEditorial] = [:]
        for item in catalog.albumEditorial { albumEd[item.albumKey.lowercased()] = item }
        albumEditorialByKey = albumEd

        var artistEd: [String: TVArtistEditorial] = [:]
        for item in catalog.artistEditorial { artistEd[item.artistKey.lowercased()] = item }
        artistEditorialByKey = artistEd

        // Group tracks into albums
        let grouped = Dictionary(grouping: catalog.tracks, by: \.albumKey)
        var builtAlbums: [TVAlbumGroup] = []
        builtAlbums.reserveCapacity(grouped.count)
        for (key, albumTracks) in grouped {
            let sortedTracks = albumTracks.sorted {
                ($0.discNumber ?? 1, $0.trackNumber ?? 999, $0.title.lowercased())
                < ($1.discNumber ?? 1, $1.trackNumber ?? 999, $1.title.lowercased())
            }
            let first = sortedTracks[0]
            let artistName = first.effectiveArtist
            let art = sortedTracks.compactMap(\.artworkHash).first
            let year = sortedTracks.compactMap(\.year).first
            builtAlbums.append(TVAlbumGroup(
                id: key,
                title: first.effectiveAlbum,
                artist: artistName,
                year: year,
                artworkHash: art,
                tracks: sortedTracks
            ))
        }
        albums = builtAlbums.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        recentAlbums = builtAlbums.sorted {
            let aDate = $0.tracks.map(\.modifiedAt).max() ?? .distantPast
            let bDate = $1.tracks.map(\.modifiedAt).max() ?? .distantPast
            return aDate > bDate
        }

        // Group albums into artists
        let byArtist = Dictionary(grouping: builtAlbums) { $0.artist.lowercased() }
        artists = byArtist.values.map { list -> TVArtistGroup in
            let sorted = list.sorted { ($0.year ?? 0) > ($1.year ?? 0) }
            let name = sorted.first?.artist ?? "Unknown Artist"
            let count = sorted.reduce(0) { $0 + $1.tracks.count }
            return TVArtistGroup(
                id: name.lowercased(),
                name: name,
                albums: sorted,
                trackCount: count,
                artworkHash: sorted.compactMap(\.artworkHash).first
            )
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        // Group podcast episodes
        var epMap: [String: [TVPodcastEpisode]] = [:]
        for ep in catalog.episodes {
            epMap[ep.showID, default: []].append(ep)
        }
        for key in epMap.keys {
            epMap[key]?.sort { ($0.publishedAt ?? .distantPast) > ($1.publishedAt ?? .distantPast) }
        }
        episodesByShowID = epMap
    }

    func tracks(for playlist: TVPlaylist) -> [TVTrack] {
        playlist.trackIDs.compactMap { tracksByID[$0] }
    }

    // MARK: - Playback on Apple TV (Mac LAN Streams)

    func playableItem(from track: TVTrack) -> TVPlayableItem? {
        guard let streamURL = MacCatalogClient.catalogTrackStreamURL(
            serverURL: effectiveMacURL,
            pin: pairingPIN,
            trackID: track.id
        ) else { return nil }
        return TVPlayableItem(
            id: "mac-\(track.id)",
            title: track.title,
            artist: track.artist.isEmpty ? track.effectiveArtist : track.artist,
            album: track.effectiveAlbum,
            albumKey: track.albumKey,
            duration: track.duration,
            formatPrimary: track.formatPrimaryLabel,
            formatDetail: track.formatDetailLabel,
            isHiRes: track.isHiRes,
            isLossless: track.isLossless,
            artworkURL: macArtworkURL(for: track.artworkHash),
            source: .macStream(trackID: track.id, url: streamURL),
            sourceBadge: isConnectedToEchoServer ? "ECHO SERVER" : "MAC LAN"
        )
    }

    func playMacTracks(_ trackList: [TVTrack], startingAt index: Int = 0, openNowPlaying shouldOpenNowPlaying: Bool = true) {
        let items = trackList.compactMap(playableItem(from:))
        guard !items.isEmpty else { return }
        player.play(items: items, startingAt: min(index, items.count - 1))
        if shouldOpenNowPlaying {
            openNowPlaying()
        }
    }

    func enqueueMacTrack(_ track: TVTrack) {
        guard let item = playableItem(from: track) else { return }
        player.enqueue(item)
        showToast("Added \"\(track.title)\" to Queue (\(player.queue.count))")
    }

    func enqueueMacTracks(_ trackList: [TVTrack], label: String) {
        let items = trackList.compactMap(playableItem(from:))
        guard !items.isEmpty else { return }
        player.enqueueAll(items)
        showToast("Added \"\(label)\" (\(items.count) tracks) to Queue")
    }

    func handleMacTrackTap(in trackList: [TVTrack], at index: Int) {
        guard trackList.indices.contains(index) else { return }
        switch libraryTapMode {
        case .playNow:
            playMacTracks(trackList, startingAt: index)
        case .addToQueue:
            enqueueMacTrack(trackList[index])
        }
    }

    func playMacAlbum(_ album: TVAlbumGroup, startingAt index: Int = 0) {
        playMacTracks(album.tracks, startingAt: index)
    }

    func playMacPlaylist(_ playlist: TVPlaylist, startingAt index: Int = 0) {
        playMacTracks(tracks(for: playlist), startingAt: index)
    }

    func playMacPlaylistShuffled(_ playlist: TVPlaylist) {
        let list = tracks(for: playlist)
        guard !list.isEmpty else { return }
        player.isShuffled = true
        playMacTracks(list, startingAt: Int.random(in: 0..<list.count))
    }

    // MARK: - Podcasts (Refresh RSS & Stream on TV)

    func refreshPodcastShow(_ feed: TVPodcastFeed) async {
        guard !feed.feedURL.isEmpty else { return }
        isRefreshingPodcasts = true
        defer { isRefreshingPodcasts = false }
        do {
            let fresh = try await podcastService.fetchEpisodes(for: feed)
            if !fresh.isEmpty {
                var existing = episodesByShowID[feed.id] ?? []
                let existingIDs = Set(existing.map(\.id))
                for ep in fresh where !existingIDs.contains(ep.id) {
                    existing.append(ep)
                }
                existing.sort { ($0.publishedAt ?? .distantPast) > ($1.publishedAt ?? .distantPast) }
                episodesByShowID[feed.id] = existing
                podcastStatusMessage = "Updated \(feed.title) (\(existing.count) episodes)"
            }
        } catch {
            podcastStatusMessage = "RSS refresh failed: \(error.localizedDescription)"
        }
    }

    func playPodcastEpisode(_ episode: TVPodcastEpisode, show: TVPodcastFeed) {
        let streamURL: URL?
        if let raw = episode.audioURL, let direct = URL(string: raw), !raw.isEmpty {
            streamURL = direct
        } else {
            streamURL = MacCatalogClient.catalogEpisodeStreamURL(
                serverURL: effectiveMacURL,
                pin: pairingPIN,
                episodeID: episode.id
            )
        }
        guard let streamURL else {
            showToast("No audio stream URL available for this episode")
            return
        }

        let artURL: URL? = {
            if let hash = episode.artworkHash ?? show.artworkHash, let u = macArtworkURL(for: hash) {
                return u
            }
            if let raw = show.artworkURL { return URL(string: raw) }
            return nil
        }()

        let item = TVPlayableItem(
            id: "pod-\(episode.id)",
            title: episode.title,
            artist: show.title,
            album: show.author.isEmpty ? "Podcast" : show.author,
            albumKey: nil,
            duration: episode.duration,
            formatPrimary: episode.fileExtension.uppercased(),
            formatDetail: "PODCAST",
            isHiRes: false,
            isLossless: false,
            artworkURL: artURL,
            source: .podcastStream(episodeID: episode.id, url: streamURL),
            sourceBadge: "PODCAST"
        )
        player.play(items: [item], startingAt: 0)
        openNowPlaying()
    }

    // MARK: - Navidrome Streaming

    func navidromeArtworkURL(for coverArtID: String?) -> URL? {
        TVNavidromeClient.coverArtURL(coverArtID: coverArtID, size: 600, config: navidromeConfig)
    }

    func testNavidromeConnection() async {
        navidromeError = nil
        navidromeStatusText = "Testing..."
        do {
            let banner = try await navidromeClient.ping(config: navidromeConfig)
            navidromeConfig.isEnabled = true
            saveNavidromeSettings()
            navidromeStatusText = "Connected · \(banner)"
            showToast("Connected to \(banner)")
            await refreshNavidromeHome()
        } catch {
            navidromeError = error.localizedDescription
            navidromeStatusText = "Failed"
        }
    }

    func refreshNavidromeHome() async {
        guard navidromeConfig.isConfigured else { return }
        isLoadingNavidrome = true
        navidromeError = nil
        defer { isLoadingNavidrome = false }
        let cfg = navidromeConfig
        let listType = navidromeAlbumListType
        do {
            async let albs = navidromeClient.fetchAlbums(type: listType, size: 60, config: cfg)
            async let arts = navidromeClient.fetchArtists(config: cfg)
            async let pls = navidromeClient.fetchPlaylists(config: cfg)
            let (a, r, p) = try await (albs, arts, pls)
            navidromeAlbums = a
            navidromeArtists = r
            navidromePlaylists = p
            saveCachedNavidromeHome(albums: a, artists: r, playlists: p)
            navidromeStatusText = "\(a.count) albums · \(r.count) artists"
        } catch {
            navidromeError = error.localizedDescription
        }
    }

    func playableItem(from song: TVNavidromeSong) -> TVPlayableItem? {
        guard let url = TVNavidromeClient.streamURL(songID: song.id, config: navidromeConfig) else { return nil }
        let suffix = (song.suffix ?? "mp3").uppercased()
        let isLossless = navidromeConfig.streamQuality == .original && ["FLAC", "ALAC", "WAV", "AIFF"].contains(suffix)
        let detail: String? = {
            if navidromeConfig.streamQuality != .original { return "\(navidromeConfig.streamQuality.rawValue)k" }
            if let br = song.bitRate, br > 0 { return "\(br)k" }
            return nil
        }()
        return TVPlayableItem(
            id: "nd-\(song.id)",
            title: song.title,
            artist: song.artist,
            album: song.album,
            albumKey: song.album.lowercased(),
            duration: TimeInterval(song.duration),
            formatPrimary: navidromeConfig.streamQuality == .original ? suffix : "MP3",
            formatDetail: detail,
            isHiRes: false,
            isLossless: isLossless,
            artworkURL: navidromeArtworkURL(for: song.coverArt),
            source: .navidromeStream(songID: song.id, url: url),
            sourceBadge: "NAVIDROME"
        )
    }

    func playNavidromeSongs(_ songs: [TVNavidromeSong], startingAt index: Int = 0) {
        let items = songs.compactMap(playableItem(from:))
        guard !items.isEmpty else { return }
        player.play(items: items, startingAt: min(index, items.count - 1))
        openNowPlaying()
    }

    func enqueueNavidromeSong(_ song: TVNavidromeSong) {
        guard let item = playableItem(from: song) else { return }
        player.enqueue(item)
        showToast("Added \"\(song.title)\" to Queue (\(player.queue.count))")
    }

    func enqueueNavidromeSongs(_ songs: [TVNavidromeSong], label: String) {
        let items = songs.compactMap(playableItem(from:))
        guard !items.isEmpty else { return }
        player.enqueueAll(items)
        showToast("Added \"\(label)\" (\(items.count) tracks) to Queue")
    }

    func handleNavidromeSongTap(in songs: [TVNavidromeSong], at index: Int) {
        guard songs.indices.contains(index) else { return }
        switch libraryTapMode {
        case .playNow:
            playNavidromeSongs(songs, startingAt: index)
        case .addToQueue:
            enqueueNavidromeSong(songs[index])
        }
    }

    func playNavidromeAlbum(_ album: TVNavidromeAlbum) async {
        do {
            let songs = try await navidromeClient.fetchAlbumSongs(albumID: album.id, config: navidromeConfig)
            playNavidromeSongs(songs, startingAt: 0)
        } catch {
            showToast("Failed to load album: \(error.localizedDescription)")
        }
    }

    func playNavidromePlaylist(_ playlist: TVNavidromePlaylist) async {
        do {
            let songs = try await navidromeClient.fetchPlaylistSongs(playlistID: playlist.id, config: navidromeConfig)
            playNavidromeSongs(songs, startingAt: 0)
        } catch {
            showToast("Failed to load playlist: \(error.localizedDescription)")
        }
    }

    // MARK: - NAS / File Server (SMB2/3, WebDAV & HTTP File Server)

    func ensureNASProxyStarted() async {
        nasProxy.updateConfig(fileServerConfig)
        let p = await nasProxy.startIfNeeded()
        if p > 0 && nasProxyPort != p {
            nasProxyPort = p
        }
    }

    func selectDiscoveredFileServer(_ server: TVDiscoveredFileServer) {
        fileServerConfig.protocolType = server.protocolType
        fileServerConfig.serverName = server.name
        if server.protocolType == .smb {
            fileServerConfig.host = server.host
            fileServerConfig.port = server.port == 445 ? nil : Int(server.port)
        } else {
            let scheme = server.port == 443 ? "https" : "http"
            let portPart = (server.port == 80 || server.port == 443) ? "" : ":\(server.port)"
            fileServerConfig.host = "\(scheme)://\(server.host)\(portPart)"
            fileServerConfig.port = nil
        }
        saveFileServerSettings()
        showToast("Selected \(server.name) (\(server.protocolType.displayName))")
        if server.protocolType == .smb {
            Task { await loadSMBShares() }
        }
    }

    func loadSMBShares() async {
        guard fileServerConfig.canListShares else {
            nasError = "Enter an SMB server IP or hostname first."
            return
        }
        isLoadingSMBShares = true
        nasError = nil
        defer { isLoadingSMBShares = false }
        let cfg = fileServerConfig
        do {
            let shares = try await fileServerClient.listSMBShares(config: cfg)
            availableSMBShares = shares
            if shares.isEmpty {
                nasStatusText = "Connected to \(cfg.cleanHost), but no public shares were listed — type share name manually."
            } else {
                nasStatusText = "Found \(shares.count) shares on \(cfg.cleanHost)"
                if fileServerConfig.cleanShare.isEmpty, let preferred = shares.first(where: {
                    let l = $0.lowercased()
                    return l.contains("music") || l.contains("audio") || l.contains("media")
                }) ?? shares.first {
                    fileServerConfig.shareName = preferred
                    saveFileServerSettings()
                }
            }
        } catch {
            nasError = error.localizedDescription
        }
    }

    func testAndConnectNAS(autoScanIfEmpty: Bool = true) async {
        saveFileServerSettings()
        await ensureNASProxyStarted()
        await fileServerClient.resetConnection()
        nasError = nil
        nasStatusText = "Connecting to \(fileServerConfig.displayAddress)..."
        let cfg = fileServerConfig
        do {
            let banner = try await fileServerClient.testConnection(config: cfg)
            fileServerConfig.isEnabled = true
            saveFileServerSettings()
            isConnectedToNAS = true
            nasStatusText = banner
            showToast("Connected to \(fileServerConfig.effectiveTitle)")
            await browseNASFolder("")
            if autoScanIfEmpty && nasTracks.isEmpty {
                await scanNASLibrary()
            }
        } catch {
            isConnectedToNAS = false
            nasError = error.localizedDescription
            nasStatusText = "Connection failed"
        }
    }

    func browseNASFolder(_ relativePath: String) async {
        guard fileServerConfig.isConfigured else { return }
        await ensureNASProxyStarted()
        isLoadingNASFolder = true
        nasBrowseError = nil
        defer { isLoadingNASFolder = false }

        let norm = TVNASMetadataParser.normalizeRelativePath(relativePath)
        let cfg = fileServerConfig
        do {
            let entries = try await fileServerClient.listDirectory(relativePath: norm, config: cfg)
            nasBrowsePath = norm
            nasBrowseEntries = entries
            isConnectedToNAS = true
            if nasStatusText == nil {
                nasStatusText = "Connected · \(fileServerConfig.effectiveTitle)"
            }
        } catch {
            nasBrowseError = error.localizedDescription
        }
    }

    func navigateNASUp() async {
        guard !nasBrowsePath.isEmpty else { return }
        var comps = nasBrowsePath.split(separator: "/").map(String.init)
        comps.removeLast()
        await browseNASFolder(comps.joined(separator: "/"))
    }

    func scanNASLibrary() async {
        guard fileServerConfig.isConfigured else {
            nasError = "Configure your NAS / File Server address first."
            return
        }
        nasScanTask?.cancel()
        await ensureNASProxyStarted()
        saveFileServerSettings()
        isScanningNAS = true
        nasError = nil
        nasScanProgressText = "Starting scan..."

        let cfg = fileServerConfig
        let client = fileServerClient
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await client.scanLibrary(config: cfg) { found, folders, status in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.nasScanProgressText = "\(status) (\(found) tracks · \(folders) folders)"
                    }
                }
                guard !Task.isCancelled else { return }
                self.nasIndexSource = result.indexSource
                self.applyNASTracks(result.tracks)
                self.saveCachedNASCatalog(
                    tracks: result.tracks,
                    indexSource: result.indexSource,
                    revision: result.myEchoRevision
                )
                self.fileServerConfig.isEnabled = true
                self.saveFileServerSettings()
                self.isConnectedToNAS = true
                let sourceTag = result.indexSource == ".myecho" ? "via .myecho index" : "scanned"
                self.nasStatusText = "\(result.tracks.count) tracks · \(self.nasAlbums.count) albums (\(sourceTag))"
                self.nasScanProgressText = ""
                self.showToast("Loaded \(result.tracks.count) NAS tracks (\(self.nasAlbums.count) albums)")
            } catch is CancellationError {
                self.nasScanProgressText = "Scan cancelled"
            } catch {
                self.nasError = error.localizedDescription
                self.nasScanProgressText = ""
            }
            self.isScanningNAS = false
        }
        nasScanTask = task
        await task.value
    }

    func cancelNASScan() {
        nasScanTask?.cancel()
        nasScanTask = nil
        isScanningNAS = false
        nasScanProgressText = ""
    }

    private func applyNASTracks(_ newTracks: [TVNASTrack]) {
        nasTracks = newTracks

        let grouped = Dictionary(grouping: newTracks, by: \.albumKey)
        var builtAlbums: [TVNASAlbumGroup] = []
        builtAlbums.reserveCapacity(grouped.count)
        for (key, albumTracks) in grouped {
            let sortedTracks = albumTracks.sorted {
                ($0.discNumber ?? 1, $0.trackNumber ?? 999, $0.title.localizedStandardCompare($1.title) == .orderedAscending ? 0 : 1)
                < ($1.discNumber ?? 1, $1.trackNumber ?? 999, 1)
            }
            let first = sortedTracks[0]
            let artPath = sortedTracks.compactMap(\.folderArtworkPath).first
            let embPath = sortedTracks.first(where: \.hasEmbeddedArtwork)?.relativePath ?? sortedTracks.first?.relativePath
            let year = sortedTracks.compactMap(\.year).first
            builtAlbums.append(TVNASAlbumGroup(
                id: key,
                title: first.effectiveAlbum,
                artist: first.effectiveArtist,
                year: year,
                artworkPath: artPath,
                embeddedArtTrackPath: artPath == nil ? embPath : nil,
                tracks: sortedTracks
            ))
        }
        nasAlbums = builtAlbums.sorted {
            $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
        nasRecentAlbums = builtAlbums.sorted {
            let aDate = $0.tracks.map(\.modifiedAt).max() ?? .distantPast
            let bDate = $1.tracks.map(\.modifiedAt).max() ?? .distantPast
            return aDate > bDate
        }

        let byArtist = Dictionary(grouping: builtAlbums) { $0.artist.lowercased() }
        nasArtists = byArtist.values.map { list -> TVNASArtistGroup in
            let sorted = list.sorted { ($0.year ?? 0) > ($1.year ?? 0) }
            let name = sorted.first?.artist ?? "Unknown Artist"
            let count = sorted.reduce(0) { $0 + $1.tracks.count }
            return TVNASArtistGroup(
                id: name.lowercased(),
                name: name,
                albums: sorted,
                trackCount: count,
                artworkPath: sorted.compactMap(\.artworkPath).first,
                embeddedArtTrackPath: sorted.compactMap(\.embeddedArtTrackPath).first
            )
        }.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    func nasArtworkURL(artworkPath: String?, embeddedTrackPath: String? = nil) -> URL? {
        guard nasProxyPort > 0 else { return nil }
        return nasProxy.artworkURL(artworkPath: artworkPath, embeddedTrackPath: embeddedTrackPath)
    }

    func playableItem(from track: TVNASTrack) -> TVPlayableItem? {
        guard nasProxyPort > 0,
              let streamURL = nasProxy.streamURL(forRelativePath: track.relativePath) else {
            return nil
        }
        let badge: String
        switch fileServerConfig.protocolType {
        case .smb: badge = "SMB NAS"
        case .webdav: badge = "WEBDAV"
        case .http: badge = "HTTP NAS"
        }
        let artURL = nasArtworkURL(
            artworkPath: track.folderArtworkPath,
            embeddedTrackPath: track.folderArtworkPath == nil ? track.relativePath : nil
        )
        return TVPlayableItem(
            id: "nas-\(track.id)",
            title: track.title,
            artist: track.artist.isEmpty ? track.effectiveArtist : track.artist,
            album: track.effectiveAlbum,
            albumKey: track.albumKey,
            duration: track.duration,
            formatPrimary: track.formatPrimaryLabel,
            formatDetail: track.formatDetailLabel,
            isHiRes: track.isHiRes,
            isLossless: track.isLossless,
            artworkURL: artURL,
            source: .nasStream(trackID: track.id, url: streamURL),
            sourceBadge: badge
        )
    }

    func playNASTracks(_ trackList: [TVNASTrack], startingAt index: Int = 0, openNowPlaying shouldOpenNowPlaying: Bool = true) {
        Task {
            await ensureNASProxyStarted()
            let items = trackList.compactMap(playableItem(from:))
            guard !items.isEmpty else {
                showToast("NAS proxy is not ready yet — try again")
                return
            }
            player.play(items: items, startingAt: min(index, items.count - 1))
            if shouldOpenNowPlaying {
                openNowPlaying()
            }
        }
    }

    func enqueueNASTrack(_ track: TVNASTrack) {
        Task {
            await ensureNASProxyStarted()
            guard let item = playableItem(from: track) else { return }
            player.enqueue(item)
            showToast("Added \"\(track.title)\" to Queue (\(player.queue.count))")
        }
    }

    func enqueueNASTracks(_ trackList: [TVNASTrack], label: String) {
        Task {
            await ensureNASProxyStarted()
            let items = trackList.compactMap(playableItem(from:))
            guard !items.isEmpty else { return }
            player.enqueueAll(items)
            showToast("Added \"\(label)\" (\(items.count) tracks) to Queue")
        }
    }

    func handleNASTrackTap(in trackList: [TVNASTrack], at index: Int) {
        guard trackList.indices.contains(index) else { return }
        switch libraryTapMode {
        case .playNow:
            playNASTracks(trackList, startingAt: index)
        case .addToQueue:
            enqueueNASTrack(trackList[index])
        }
    }

    func playNASAlbum(_ album: TVNASAlbumGroup, startingAt index: Int = 0) {
        playNASTracks(album.tracks, startingAt: index)
    }

    func tracksFromCurrentNASFolder() -> [TVNASTrack] {
        let folderArt = TVFileServerClient.pickBestFolderArtwork(in: nasBrowseEntries)
        let indexedByPath = Dictionary(uniqueKeysWithValues: nasTracks.map { ($0.relativePath, $0) })
        return nasBrowseEntries.filter(\.isAudioFile).map { entry in
            if let existing = indexedByPath[entry.relativePath] {
                return existing
            }
            return TVNASMetadataParser.buildTrack(entry: entry, parsed: nil, folderArtworkPath: folderArt)
        }
    }

    func handleCurrentNASFolderAudioTap(at audioIndex: Int) {
        let folderTracks = tracksFromCurrentNASFolder()
        handleNASTrackTap(in: folderTracks, at: audioIndex)
    }

    func playCurrentNASFolder() {
        let folderTracks = tracksFromCurrentNASFolder()
        guard !folderTracks.isEmpty else { return }
        if libraryTapMode == .addToQueue {
            let label = nasBrowsePath.isEmpty ? fileServerConfig.effectiveTitle : (nasBrowsePath as NSString).lastPathComponent
            enqueueNASTracks(folderTracks, label: label)
        } else {
            playNASTracks(folderTracks, startingAt: 0)
        }
    }

    // MARK: - Unified Search

    func filteredNASAlbums(query: String) -> [TVNASAlbumGroup] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        return nasAlbums.filter {
            $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q)
        }
    }

    func filteredNASTracks(query: String) -> [TVNASTrack] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        return Array(nasTracks.filter {
            $0.title.lowercased().contains(q)
                || $0.artist.lowercased().contains(q)
                || $0.album.lowercased().contains(q)
                || $0.fileName.lowercased().contains(q)
        }.prefix(40))
    }

    func filteredMacAlbums(query: String) -> [TVAlbumGroup] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        return albums.filter {
            $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q)
        }
    }

    func filteredMacTracks(query: String) -> [TVTrack] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        return Array(tracks.filter {
            $0.title.lowercased().contains(q)
                || $0.artist.lowercased().contains(q)
                || $0.album.lowercased().contains(q)
        }.prefix(40))
    }

    func triggerNavidromeSearch(query: String) {
        navSearchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, navidromeConfig.isEnabled, navidromeConfig.isConfigured else {
            navidromeSearchArtists = []
            navidromeSearchAlbums = []
            navidromeSearchSongs = []
            return
        }
        let cfg = navidromeConfig
        navSearchTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            isSearchingNavidrome = true
            defer { isSearchingNavidrome = false }
            if let res = try? await navidromeClient.search(query: trimmed, config: cfg) {
                navidromeSearchArtists = res.artists
                navidromeSearchAlbums = res.albums
                navidromeSearchSongs = res.songs
            }
        }
    }

    // MARK: - Mac Remote Control

    func startRemotePolling() {
        stopRemotePolling()
        remotePollTask = Task {
            while !Task.isCancelled {
                await refreshRemoteStateOnce()
                try? await Task.sleep(for: .milliseconds(1200))
            }
        }
    }

    func stopRemotePolling() {
        remotePollTask?.cancel()
        remotePollTask = nil
    }

    func refreshRemoteStateOnce() async {
        let url = effectiveMacURL
        let pin = pairingPIN.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty, !pin.isEmpty else { return }
        do {
            let state = try await macClient.fetchRemoteState(serverURL: url, pin: pin)
            remoteState = state
            partyStatus = state.partyStatus
            remoteError = nil
        } catch {
            remoteError = error.localizedDescription
        }
    }

    func sendRemoteCommand(
        _ action: String,
        seconds: Double? = nil,
        volume: Double? = nil,
        queueIndex: Int? = nil,
        trackID: String? = nil,
        albumKey: String? = nil,
        playlistID: String? = nil
    ) async {
        let url = effectiveMacURL
        let pin = pairingPIN.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty, !pin.isEmpty else {
            showToast("Pair with My Echo on Mac first")
            return
        }
        isSendingRemoteCommand = true
        defer { isSendingRemoteCommand = false }
        let req = TVRemoteCommandRequest(
            action: action,
            seconds: seconds,
            volume: volume,
            queueIndex: queueIndex,
            trackID: trackID,
            albumKey: albumKey,
            playlistID: playlistID
        )
        do {
            let resp = try await macClient.sendRemoteCommand(serverURL: url, pin: pin, command: req)
            if let st = resp.state {
                remoteState = st
                partyStatus = st.partyStatus
            }
            if let msg = resp.message, !msg.isEmpty {
                showToast(msg)
            }
            remoteError = nil
        } catch {
            remoteError = error.localizedDescription
            showToast("Mac remote error: \(error.localizedDescription)")
        }
    }

    // MARK: - Party Mode Big-Screen Polling

    func startPartyPolling() {
        stopPartyPolling()
        partyPollTask = Task {
            while !Task.isCancelled {
                await refreshPartyStateOnce()
                try? await Task.sleep(for: .milliseconds(1500))
            }
        }
    }

    func stopPartyPolling() {
        partyPollTask?.cancel()
        partyPollTask = nil
    }

    func setPartyAudioOutput(_ mode: TVPartyAudioOutput) {
        partyAudioOutput = mode
        defaults.set(mode.rawValue, forKey: "tv.partyAudioOutput")
        showToast("Party Audio: \(mode.rawValue)")

        Task {
            // Coordinate Mac mute cleanly so TV-only mode doesn't double-play on Mac speakers
            if isConnectedToMac {
                await refreshRemoteStateOnce()
                let macCurrentlyMuted = remoteState?.isMuted ?? false
                switch mode {
                case .tv:
                    if !macCurrentlyMuted {
                        await sendRemoteCommand("toggleMute")
                        macMutedByPartyTV = true
                    }
                case .mac, .both:
                    if macMutedByPartyTV && macCurrentlyMuted {
                        await sendRemoteCommand("toggleMute")
                        macMutedByPartyTV = false
                    }
                }
            }

            if mode == .mac {
                player.stopPartyStream()
            } else if let state = partyState, partyStatus.isLive {
                syncPartyAudioToState(state)
            }
        }
    }

    func partyStreamURL(for trackID: String?) -> URL? {
        guard let trackID, !trackID.isEmpty else { return nil }
        if let join = partyStatus.joinURL ?? (standalonePartyURL.isEmpty ? nil : standalonePartyURL),
           let u = MacCatalogClient.partyStreamURL(partyBaseURL: join, trackID: trackID) {
            return u
        }
        return MacCatalogClient.catalogTrackStreamURL(serverURL: effectiveMacURL, pin: pairingPIN, trackID: trackID)
    }

    func partyVoiceIntroURL(for trackID: String?) -> URL? {
        guard let trackID, !trackID.isEmpty else { return nil }
        if let join = partyStatus.joinURL ?? (standalonePartyURL.isEmpty ? nil : standalonePartyURL) {
            return MacCatalogClient.partyVoiceIntroURL(partyBaseURL: join, trackID: trackID)
        }
        return MacCatalogClient.partyVoiceIntroURL(partyBaseURL: effectiveMacURL, trackID: trackID)
    }

    func startPartyMode() async {
        let url = effectiveMacURL
        let pin = pairingPIN.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty, !pin.isEmpty else { return }
        if isConnectedToEchoServer {
            do {
                let env = try await macClient.startServerPartySession(
                    serverURL: url,
                    pin: pin,
                    rendererID: partyRendererID,
                    rendererName: "Apple TV"
                )
                partyAudioOutput = .tv
                partyStatus = env.status
                partyState = env.state
                partyError = nil
                syncPartyAudioToState(env.state)
                showToast("Party Mode started on \(macServerName)")
            } catch {
                partyError = error.localizedDescription
                showToast("Failed to start Party Mode: \(error.localizedDescription)")
            }
        } else {
            await sendRemoteCommand("startPartyMode")
            await refreshPartyStateOnce()
        }
    }

    func sendPartyTransportCommand(_ action: String) async {
        if isConnectedToEchoServer {
            let url = effectiveMacURL
            let pin = pairingPIN.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.isEmpty, !pin.isEmpty else { return }
            do {
                try await macClient.sendPartyHostCommand(serverURL: url, pin: pin, action: action)
                await refreshPartyStateOnce()
            } catch {
                showToast("Party control error: \(error.localizedDescription)")
            }
        } else {
            await sendRemoteCommand(action)
            await refreshPartyStateOnce()
        }
    }

    private func notifyServerPartyTrackEnded(trackID: String) async {
        let url = effectiveMacURL
        let pin = pairingPIN.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isConnectedToEchoServer, !url.isEmpty, !pin.isEmpty else { return }
        if let updated = try? await macClient.notifyPartyRendererEnded(
            serverURL: url,
            pin: pin,
            rendererID: partyRendererID,
            trackID: trackID
        ) {
            partyState = updated
            syncPartyAudioToState(updated)
        }
    }

    private func syncPartyAudioToState(_ state: TVPartyPlaylistState?) {
        let shouldPlayOnTV = isConnectedToEchoServer || partyAudioOutput == .tv || partyAudioOutput == .both
        guard shouldPlayOnTV,
              partyStatus.isLive,
              let state,
              let trackID = state.currentTrackID, !trackID.isEmpty else {
            player.stopPartyStream()
            return
        }
        let url = partyStreamURL(for: trackID)
        let curEntry = state.tracks.first(where: { $0.isCurrent })
        let introURL = (curEntry?.hasVoiceIntro == true) ? partyVoiceIntroURL(for: trackID) : nil
        player.syncPartyStream(
            url: url,
            trackID: trackID,
            isPlaying: state.isPlaying,
            targetTime: state.currentTime,
            voiceIntroURL: introURL,
            isAuthoritativeRenderer: isConnectedToEchoServer
        )
    }

    func refreshPartyStateOnce() async {
        // 1. Prefer authenticated Echo Server / Mac Companion endpoint when paired
        let url = effectiveMacURL
        let pin = pairingPIN.trimmingCharacters(in: .whitespacesAndNewlines)
        if !url.isEmpty && !pin.isEmpty {
            do {
                // Report live TV playback progress back to Unraid Echo Server when acting as authoritative renderer
                if isConnectedToEchoServer,
                   partyStatus.isLive,
                   player.isPartyStreamActive,
                   let curTrackID = partyState?.currentTrackID {
                    _ = try? await macClient.sendPartyRendererHeartbeat(
                        serverURL: url,
                        pin: pin,
                        rendererID: partyRendererID,
                        rendererName: "Apple TV",
                        trackID: curTrackID,
                        currentTime: player.partyPlaybackCurrentTime,
                        isPlaying: player.partyPlaybackIsPlaying,
                        isPlayingVoiceIntro: player.isPlayingPartyVoiceIntro
                    )
                }
                let env = try await macClient.fetchPartyEnvelope(serverURL: url, pin: pin)
                partyStatus = env.status
                partyState = env.state
                partyError = nil
                syncPartyAudioToState(env.state)
                return
            } catch {
                partyError = error.localizedDescription
            }
        }

        // 2. Fallback: Standalone direct Party Mode URL (no PIN required)
        let direct = standalonePartyURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !direct.isEmpty {
            do {
                let st = try await macClient.fetchDirectPartyState(partyURL: direct)
                partyState = st
                partyStatus = TVPartyStatus(isLive: true, port: nil, lanIP: nil, joinURL: MacCatalogClient.normalizeBase(direct), playlistName: st.playlistName)
                partyError = nil
                syncPartyAudioToState(st)
            } catch {
                partyError = error.localizedDescription
            }
        }
    }

    func partyArtworkURL(for hash: String?) -> URL? {
        if let u = macArtworkURL(for: hash) {
            return u
        }
        if let join = partyStatus.joinURL ?? (standalonePartyURL.isEmpty ? nil : standalonePartyURL) {
            return MacCatalogClient.partyArtworkURL(partyBaseURL: join, hash: hash)
        }
        return nil
    }
}
