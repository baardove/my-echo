import Foundation
import UIKit
import Observation

@MainActor
@Observable
final class iOSEchoStore {
    // Preloaded Unraid LAN & Tailscale Presets (Editable in Sync & Servers)
    static let presetUnraidEchoServerLANURL = "http://192.168.0.12:48721"
    static let presetUnraidEchoServerTailscaleURL = "http://100.92.217.88:48721"
    static let presetMacTailscaleURL = "http://100.86.21.27:48721"
    static let presetUnraidTailscaleNavidromeURL = "http://100.92.217.88:4533"

    let echoServerClient = EchoServerSyncClient()
    let syncEngine = WiFiSyncEngine()
    let podcastManager = iOSPodcastManager()
    let navidromeClient = NavidromeClient()
    let bonjourBrowser = BonjourMacBrowser()
    let player = iOSAudioPlayer()

    // Library Search Sources Selection (Gear Picker in Library Tab)
    var selectedLibrarySources: Set<LibrarySearchSource> = [.onDevice]

    // Active Sync Source (My Echo Server is primary; Mac Wi-Fi Sync kept as full option)
    var syncSource: iOSSyncSource = .echoServer

    // My Echo Server (Primary: Unraid / Docker / LAN / Tailscale / Cloudflare)
    var echoServerURL: String = presetUnraidEchoServerLANURL
    var echoServerTailscaleURL: String = presetUnraidEchoServerTailscaleURL
    var echoServerPIN: String = ""
    var echoServerAudioQuality: EchoServerAudioQuality = .original
    var echoServerName: String = ""
    var activeEchoServerURL: String?
    var isTestingEchoServer: Bool = false
    var echoServerTestMessage: String?
    var serverCatalog: EchoServerFullCatalogPayload?
    var serverTracks: [SyncedTrack] = []
    var serverTracksByID: [String: SyncedTrack] = [:]
    var serverAlbums: [SyncedAlbumGroup] = []
    var serverPlaylists: [SyncedPlaylist] = []
    var serverOfflineSelection: EchoServerOfflineSelection = EchoServerOfflineSelection()
    var serverDownloadedTrackIDs: Set<String> = []
    var downloadingServerIDs: Set<String> = []
    var serverStorageBytes: Int64 = 0

    // Offline Synced Library State (Combined On-Device Offline Files)
    var localManifest: SyncManifestPayload?
    var tracks: [SyncedTrack] = []
    var albums: [SyncedAlbumGroup] = []
    var playlists: [SyncedPlaylist] = []
    var episodes: [SyncedEpisode] = []
    var albumEditorialByKey: [String: SyncedAlbumEditorial] = [:]
    var artistEditorialByKey: [String: SyncedArtistEditorial] = [:]
    var fetchingEditorialKeys: Set<String> = []
    var localStorageBytes: Int64 = 0

    // Standalone Podcasts State (Synced Feeds + Mac-Synced Episodes + Device RSS Downloads)
    var podcastShows: [iOSPodcastShow] = []
    var isRefreshingPodcasts: Bool = false
    var downloadingEpisodeIDs: Set<String> = []
    var podcastStatusText: String?
    var podcastError: String?
    var autoDownloadNewPodcasts: Bool = false

    // Podcasts Search + Offline/Online Directory Discovery & Mac Sync-Back
    var podcastSearchQuery: String = ""
    var podcastSearchIsOnline: Bool = false
    var podcastDirectory: iOSPodcastDirectory = .all
    var podcastCategory: iOSPodcastCategory? = .featured
    var podcastDirectoryResults: [iOSPodcastSearchResult] = iOSPodcastManager.curatedFeaturedShows
    var isSearchingPodcastDirectory: Bool = false
    var subscribingPodcastFeedURLs: Set<String> = []
    var pendingMacPodcastSubscriptions: [PendingMacPodcastSubscription] = []

    // Mac Wi-Fi / Tailscale Auto-Sync Config & Live Status
    var macServerURL: String = ""
    var macTailscaleURL: String = presetMacTailscaleURL
    var pairingPIN: String = ""
    var autoSyncEnabled: Bool = true
    var discoveredMacs: [DiscoveredMacServer] = []
    var isSyncing: Bool = false
    var syncStatusText: String = "Ready"
    var syncProgressFraction: Double = 0
    var syncCurrentItem: String = ""
    var lastSyncedAt: Date?
    var syncError: String?

    // Navidrome / Tailscale On-The-Go Streaming State
    var navidromeConfig: NavidromeConfig = NavidromeConfig()
    var navidromeStatusText: String?
    var navidromeError: String?
    var isTestingNavidrome: Bool = false
    var navidromeAlbums: [NavidromeAlbum] = []
    var navidromeArtists: [NavidromeArtist] = []
    var navidromePlaylists: [NavidromePlaylist] = []
    var navidromeAlbumListType: String = "newest"
    var navidromeSearchQuery: String = ""
    var navidromeSearchArtists: [NavidromeArtist] = []
    var navidromeSearchAlbums: [NavidromeAlbum] = []
    var navidromeSearchSongs: [NavidromeSong] = []
    var isSearchingNavidrome: Bool = false
    var isLoadingNavidrome: Bool = false
    var navidromeOfflineTracks: [NavidromeOfflineTrack] = []
    var downloadingNavidromeIDs: Set<String> = []

    // Mac Full Library Remote Search & Add-to-Sync State
    var macSearchAlbums: [MacLibrarySearchAlbum] = []
    var macSearchTracks: [MacLibrarySearchTrack] = []
    var isSearchingMacLibrary: Bool = false
    var macSearchError: String?
    var togglingMacSyncIDs: Set<String> = []

    private var navidromeSearchTask: Task<Void, Never>?
    private var macLibrarySearchTask: Task<Void, Never>?
    private var podcastDirectorySearchTask: Task<Void, Never>?
    private var autoSyncLoopTask: Task<Void, Never>?
    private let defaults = UserDefaults.standard

    init() {
        loadSavedSettings()
        player.onNavidromeStreamPlayed = { [weak self] songID in
            guard let self, self.navidromeConfig.isConfigured else { return }
            let cfg = self.navidromeConfig
            Task { await self.navidromeClient.scrobble(songID: songID, config: cfg) }
        }
        player.onEchoServerStreamPlayed = { [weak self] trackID in
            guard let self,
                  let base = self.activeEchoServerURL ?? self.echoServerCandidateURLs().first else { return }
            let pin = self.echoServerPIN.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pin.isEmpty else { return }
            Task { await self.echoServerClient.reportPlayed(serverURL: base, pin: pin, trackID: trackID) }
        }
        setupBonjour()
        Task {
            await reloadLocalLibrary()
            startAutoSyncPolling()
            if autoSyncEnabled && !isSyncing {
                await checkAndAutoSyncIfNeeded()
            }
            if navidromeConfig.isEnabled && navidromeConfig.isConfigured {
                await refreshNavidromeHome()
            }
        }
    }

    // MARK: - Settings Persistence

    private func loadSavedSettings() {
        if let savedSources = defaults.stringArray(forKey: "selectedLibrarySources") {
            let parsed = Set(savedSources.compactMap(LibrarySearchSource.init(rawValue:)))
            selectedLibrarySources = parsed.isEmpty ? [.onDevice] : parsed
        } else {
            selectedLibrarySources = [.onDevice]
        }

        if let rawSource = defaults.string(forKey: "syncSource"),
           let parsedSource = iOSSyncSource(rawValue: rawSource) {
            syncSource = parsedSource
        } else {
            syncSource = .echoServer
        }

        let savedEchoPrimary = defaults.string(forKey: "echoServerURL") ?? ""
        echoServerURL = savedEchoPrimary.isEmpty ? Self.presetUnraidEchoServerLANURL : savedEchoPrimary
        let savedEchoTS = defaults.string(forKey: "echoServerTailscaleURL") ?? ""
        echoServerTailscaleURL = savedEchoTS.isEmpty ? Self.presetUnraidEchoServerTailscaleURL : savedEchoTS
        echoServerPIN = defaults.string(forKey: "echoServerPIN") ?? ""
        if let rawQuality = defaults.string(forKey: "echoServerAudioQuality"),
           let q = EchoServerAudioQuality(rawValue: rawQuality) {
            echoServerAudioQuality = q
        }

        var savedURL = defaults.string(forKey: "macServerURL") ?? ""
        // Auto-clear any broken link-local IPv6 URL saved by an earlier build
        if savedURL.lowercased().contains("[fe80:") {
            savedURL = ""
            defaults.set("", forKey: "macServerURL")
        }
        macServerURL = savedURL
        let savedMacTS = defaults.string(forKey: "macTailscaleURL") ?? ""
        macTailscaleURL = savedMacTS.isEmpty ? Self.presetMacTailscaleURL : savedMacTS
        pairingPIN = defaults.string(forKey: "pairingPIN") ?? ""
        if defaults.object(forKey: "autoSyncEnabled") != nil {
            autoSyncEnabled = defaults.bool(forKey: "autoSyncEnabled")
        }
        if defaults.object(forKey: "autoDownloadNewPodcasts") != nil {
            autoDownloadNewPodcasts = defaults.bool(forKey: "autoDownloadNewPodcasts")
        }
        if defaults.object(forKey: "iosCrossfadeEnabled") != nil {
            player.crossfadeEnabled = defaults.bool(forKey: "iosCrossfadeEnabled")
        }
        let savedFade = defaults.double(forKey: "iosCrossfadeDuration")
        if savedFade >= 1.0 {
            player.crossfadeDuration = savedFade
        }
        if let ndData = defaults.data(forKey: "navidromeConfig"),
           let decoded = try? JSONDecoder().decode(NavidromeConfig.self, from: ndData) {
            navidromeConfig = decoded
        }
        if navidromeConfig.serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            navidromeConfig.serverURL = Self.presetUnraidTailscaleNavidromeURL
        }
        ensureDefaultNavidromeAddresses()
        if let pendingData = defaults.data(forKey: "pendingMacPodcastSubscriptions"),
           let decoded = try? JSONDecoder().decode([PendingMacPodcastSubscription].self, from: pendingData) {
            pendingMacPodcastSubscriptions = decoded
        }
    }

    private func savePendingMacPodcastSubscriptions() {
        if let data = try? JSONEncoder().encode(pendingMacPodcastSubscriptions) {
            defaults.set(data, forKey: "pendingMacPodcastSubscriptions")
        }
    }

    private func ensureDefaultNavidromeAddresses() {
        var list = navidromeConfig.savedAddresses
        let activeNorm = Self.normalizedURLString(navidromeConfig.serverURL)
        if !activeNorm.isEmpty && !list.contains(where: { Self.normalizedURLString($0.url) == activeNorm }) {
            let inferredLabel = activeNorm.contains("100.") || activeNorm.contains(".ts.net") ? "Tailscale" : "Home LAN"
            list.insert(NavidromeServerAddress(label: inferredLabel, url: activeNorm), at: 0)
        }
        let tsPreset = Self.normalizedURLString(Self.presetUnraidTailscaleNavidromeURL)
        if !list.contains(where: { Self.normalizedURLString($0.url) == tsPreset }) {
            list.append(NavidromeServerAddress(label: "Unraid Tailscale", url: tsPreset))
        }
        navidromeConfig.savedAddresses = list
    }

    private static func normalizedURLString(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") {
            s = "http://" + s
        }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    func saveSelectedLibrarySources() {
        let raw = LibrarySearchSource.allCases.filter { selectedLibrarySources.contains($0) }.map(\.rawValue)
        defaults.set(raw, forKey: "selectedLibrarySources")
    }

    func toggleLibrarySearchSource(_ source: LibrarySearchSource) {
        if selectedLibrarySources.contains(source) {
            guard selectedLibrarySources.count > 1 else { return }
            selectedLibrarySources.remove(source)
        } else {
            selectedLibrarySources.insert(source)
        }
        saveSelectedLibrarySources()
        if source == .navidrome && selectedLibrarySources.contains(.navidrome)
            && navidromeConfig.isConfigured && navidromeAlbums.isEmpty && !isLoadingNavidrome {
            Task { await refreshNavidromeHome() }
        }
    }

    func selectAllLibrarySources() {
        selectedLibrarySources = Set(LibrarySearchSource.allCases)
        saveSelectedLibrarySources()
        if navidromeConfig.isConfigured && navidromeAlbums.isEmpty && !isLoadingNavidrome {
            Task { await refreshNavidromeHome() }
        }
    }

    func setOnlyLibrarySearchSource(_ source: LibrarySearchSource) {
        selectedLibrarySources = [source]
        saveSelectedLibrarySources()
        if source == .navidrome && navidromeConfig.isConfigured && navidromeAlbums.isEmpty && !isLoadingNavidrome {
            Task { await refreshNavidromeHome() }
        }
    }

    func saveEchoServerSettings() {
        defaults.set(syncSource.rawValue, forKey: "syncSource")
        defaults.set(echoServerURL.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "echoServerURL")
        defaults.set(echoServerTailscaleURL.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "echoServerTailscaleURL")
        defaults.set(echoServerPIN.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "echoServerPIN")
        defaults.set(echoServerAudioQuality.rawValue, forKey: "echoServerAudioQuality")
        defaults.set(autoSyncEnabled, forKey: "autoSyncEnabled")
        defaults.set(autoDownloadNewPodcasts, forKey: "autoDownloadNewPodcasts")
    }

    func setSyncSource(_ source: iOSSyncSource) {
        guard syncSource != source else { return }
        syncSource = source
        syncError = nil
        saveEchoServerSettings()
        Task {
            await reloadLocalLibrary()
            if autoSyncEnabled && !isSyncing {
                await checkAndAutoSyncIfNeeded()
            }
        }
    }

    var isEchoServerConfigured: Bool {
        !echoServerPIN.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !echoServerCandidateURLs().isEmpty
    }

    var isMacSyncConfigured: Bool {
        !pairingPIN.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !macCandidateURLs().isEmpty
    }

    func applyUnraidEchoServerPreset() {
        echoServerURL = Self.presetUnraidEchoServerLANURL
        echoServerTailscaleURL = Self.presetUnraidEchoServerTailscaleURL
        activeEchoServerURL = nil
        echoServerTestMessage = nil
        syncError = nil
        saveEchoServerSettings()
    }

    func applyUnraidEchoServerLANPreset() {
        echoServerURL = Self.presetUnraidEchoServerLANURL
        activeEchoServerURL = nil
        echoServerTestMessage = nil
        syncError = nil
        saveEchoServerSettings()
    }

    func applyUnraidEchoServerTailscalePreset() {
        echoServerURL = Self.presetUnraidEchoServerTailscaleURL
        echoServerTailscaleURL = Self.presetUnraidEchoServerTailscaleURL
        activeEchoServerURL = nil
        echoServerTestMessage = nil
        syncError = nil
        saveEchoServerSettings()
    }

    func testEchoServerConnection() async {
        let pin = echoServerPIN.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = echoServerCandidateURLs()
        guard !candidates.isEmpty, !pin.isEmpty else {
            echoServerTestMessage = "Enter a Server URL and 6-digit Pairing PIN first."
            return
        }
        saveEchoServerSettings()
        isTestingEchoServer = true
        echoServerTestMessage = nil
        syncError = nil
        defer { isTestingEchoServer = false }

        var lastError: Error?
        for url in candidates {
            do {
                let ping = try await echoServerClient.ping(serverURL: url, pin: pin, timeout: 4.0)
                activeEchoServerURL = url
                echoServerName = ping.serverName
                echoServerTestMessage = "Connected to \(ping.serverName) (\(ping.trackCount) tracks) via \(url)"
                return
            } catch {
                lastError = error
                if (error as NSError).code == 401 {
                    echoServerTestMessage = error.localizedDescription
                    syncError = error.localizedDescription
                    return
                }
            }
        }
        let msg = "Unreachable: \(lastError?.localizedDescription ?? "Check LAN / Tailscale")"
        echoServerTestMessage = msg
        syncError = msg
    }

    func echoServerCandidateURLs() -> [String] {
        var candidates: [String] = []
        func appendNormalized(_ raw: String?) {
            guard let raw else { return }
            let norm = Self.normalizedURLString(raw)
            if !norm.isEmpty && !candidates.contains(norm) {
                candidates.append(norm)
            }
        }
        appendNormalized(activeEchoServerURL)
        appendNormalized(echoServerURL)
        appendNormalized(echoServerTailscaleURL)
        return candidates
    }

    func echoServerArtworkURL(for hash: String?, fullSize: Bool = false) -> URL? {
        guard let hash, !hash.isEmpty,
              let base = activeEchoServerURL ?? echoServerCandidateURLs().first else { return nil }
        let pin = echoServerPIN.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pin.isEmpty else { return nil }
        return EchoServerSyncClient.artworkURL(serverURL: base, pin: pin, hash: hash, fullSize: fullSize)
    }

    func saveWiFiSyncSettings() {
        defaults.set(syncSource.rawValue, forKey: "syncSource")
        defaults.set(macServerURL.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "macServerURL")
        defaults.set(macTailscaleURL.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "macTailscaleURL")
        defaults.set(pairingPIN.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "pairingPIN")
        defaults.set(autoSyncEnabled, forKey: "autoSyncEnabled")
        defaults.set(autoDownloadNewPodcasts, forKey: "autoDownloadNewPodcasts")
    }

    func saveCrossfadeSettings() {
        defaults.set(player.crossfadeEnabled, forKey: "iosCrossfadeEnabled")
        defaults.set(player.crossfadeDuration, forKey: "iosCrossfadeDuration")
    }

    func saveNavidromeConfig(_ cfg: NavidromeConfig) {
        var updated = cfg
        let activeNorm = Self.normalizedURLString(updated.serverURL)
        if !activeNorm.isEmpty {
            updated.serverURL = activeNorm
            if !updated.savedAddresses.contains(where: { Self.normalizedURLString($0.url) == activeNorm }) {
                let label = activeNorm.contains("100.") || activeNorm.contains(".ts.net") ? "Tailscale" : "Home LAN"
                updated.savedAddresses.append(NavidromeServerAddress(label: label, url: activeNorm))
            }
        }
        navidromeConfig = updated
        if let data = try? JSONEncoder().encode(updated) {
            defaults.set(data, forKey: "navidromeConfig")
        }
    }

    func switchNavidromeAddress(_ address: NavidromeServerAddress) {
        var cfg = navidromeConfig
        cfg.serverURL = Self.normalizedURLString(address.url)
        cfg.isEnabled = true
        saveNavidromeConfig(cfg)
        navidromeAlbums = []
        navidromeSearchAlbums = []
        navidromeSearchSongs = []
        navidromeError = nil
        if cfg.isConfigured {
            Task { await refreshNavidromeHome() }
        }
    }

    func addNavidromeAddress(label: String, url: String, selectImmediately: Bool = true) {
        let normURL = Self.normalizedURLString(url)
        guard !normURL.isEmpty else { return }
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalLabel = cleanLabel.isEmpty
            ? (normURL.contains("100.") || normURL.contains(".ts.net") ? "Tailscale" : "Home LAN")
            : cleanLabel

        var cfg = navidromeConfig
        if let idx = cfg.savedAddresses.firstIndex(where: { Self.normalizedURLString($0.url) == normURL }) {
            cfg.savedAddresses[idx].label = finalLabel
        } else {
            cfg.savedAddresses.append(NavidromeServerAddress(label: finalLabel, url: normURL))
        }
        if selectImmediately {
            cfg.serverURL = normURL
            cfg.isEnabled = true
        }
        saveNavidromeConfig(cfg)
        if selectImmediately && cfg.isConfigured {
            Task { await refreshNavidromeHome() }
        }
    }

    func removeNavidromeAddress(id: UUID) {
        var cfg = navidromeConfig
        cfg.savedAddresses.removeAll { $0.id == id }
        if !cfg.savedAddresses.contains(where: { Self.normalizedURLString($0.url) == Self.normalizedURLString(cfg.serverURL) }),
           let first = cfg.savedAddresses.first {
            cfg.serverURL = first.url
        }
        saveNavidromeConfig(cfg)
    }

    // MARK: - Bonjour Discovery & Automatic Wi-Fi Sync

    private func setupBonjour() {
        bonjourBrowser.onServersUpdated = { [weak self] servers in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.discoveredMacs = servers
                if let first = servers.first,
                   self.macServerURL.isEmpty || self.macServerURL.lowercased().contains("[fe80:") {
                    self.macServerURL = first.baseURLString
                    self.saveWiFiSyncSettings()
                }
                if self.syncSource == .macWiFi && self.autoSyncEnabled && !self.pairingPIN.isEmpty && !self.isSyncing {
                    await self.checkAndAutoSyncIfNeeded()
                }
            }
        }
        bonjourBrowser.start()
    }

    func startAutoSyncPolling() {
        autoSyncLoopTask?.cancel()
        autoSyncLoopTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                if self.autoSyncEnabled && !self.isSyncing {
                    let canSync = self.syncSource == .echoServer
                        ? self.isEchoServerConfigured
                        : (!self.macServerURL.isEmpty && !self.pairingPIN.isEmpty)
                    if canSync {
                        await self.checkAndAutoSyncIfNeeded()
                    }
                }
                try? await Task.sleep(for: .seconds(18))
            }
        }
    }

    func handleAppBecameActive() {
        bonjourBrowser.start()
        Task {
            if autoSyncEnabled && !isSyncing {
                await checkAndAutoSyncIfNeeded()
            }
        }
    }

    func selectDiscoveredMac(_ server: DiscoveredMacServer) {
        macServerURL = server.baseURLString
        saveWiFiSyncSettings()
        if syncSource == .macWiFi && !pairingPIN.isEmpty {
            Task { await syncWithMac() }
        }
    }

    func checkAndAutoSyncIfNeeded() async {
        guard !isSyncing else { return }
        switch syncSource {
        case .echoServer:
            let pin = echoServerPIN.trimmingCharacters(in: .whitespacesAndNewlines)
            let urls = echoServerCandidateURLs()
            guard !pin.isEmpty, !urls.isEmpty else { return }
            for url in urls {
                do {
                    let ping = try await echoServerClient.ping(serverURL: url, pin: pin)
                    activeEchoServerURL = url
                    echoServerName = ping.serverName
                    let needsInitial = serverCatalog == nil
                    let trackCountChanged = serverCatalog != nil && (serverCatalog?.tracks.count != ping.trackCount || serverCatalog?.playlists.count != ping.playlistCount)
                    let hasPendingPodcasts = !pendingMacPodcastSubscriptions.isEmpty
                    let hasMissingPinned = hasUndownloadedPinnedServerTracks
                    if needsInitial || trackCountChanged || hasPendingPodcasts || hasMissingPinned {
                        await syncWithEchoServer()
                    }
                    return
                } catch {
                    // Try next candidate or stay silent when offline
                }
            }
        case .macWiFi:
            guard !macServerURL.isEmpty, !pairingPIN.isEmpty else { return }
            do {
                let ping = try await syncEngine.ping(serverURL: macServerURL, pin: pairingPIN)
                if localManifest?.manifestVersion != ping.manifestVersion || !pendingMacPodcastSubscriptions.isEmpty {
                    await syncWithMac()
                }
            } catch {
                // Silent when off home Wi-Fi (e.g. away on Tailscale cellular)
            }
        }
    }

    private var hasUndownloadedPinnedServerTracks: Bool {
        guard !serverOfflineSelection.isEmpty, !serverTracks.isEmpty else { return false }
        let pinnedAlbumKeys = Set(serverOfflineSelection.pinnedAlbumKeys.map { $0.lowercased() })
        let pinnedPlaylistIDs = Set(serverOfflineSelection.pinnedPlaylistIDs.map { $0.lowercased() })
        var wanted = serverOfflineSelection.pinnedTrackIDs
        for pl in serverPlaylists where pinnedPlaylistIDs.contains(pl.id.lowercased()) {
            wanted.formUnion(pl.trackIDs)
        }
        for tr in serverTracks where pinnedAlbumKeys.contains(tr.albumKey) {
            wanted.insert(tr.id)
        }
        return wanted.contains { !serverDownloadedTrackIDs.contains($0) && serverTracksByID[$0] != nil }
    }

    func syncNow() async {
        switch syncSource {
        case .echoServer:
            await syncWithEchoServer()
        case .macWiFi:
            await syncWithMac()
        }
    }

    func syncWithEchoServer() async {
        let pin = echoServerPIN.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = echoServerCandidateURLs()
        guard !candidates.isEmpty, !pin.isEmpty else {
            syncError = "Enter your My Echo Server URL (LAN, Tailscale, or HTTPS) and 6-digit Server PIN first."
            return
        }
        guard !isSyncing else { return }

        saveEchoServerSettings()
        isSyncing = true
        syncError = nil
        syncProgressFraction = 0
        syncStatusText = "Connecting to My Echo Server..."
        syncCurrentItem = ""

        let transcodeMP3 = echoServerAudioQuality.transcodeMP3
        var fetchedCatalog: EchoServerFullCatalogPayload?
        var connectedURL: String?
        var lastError: Error?

        for (idx, candidate) in candidates.enumerated() {
            do {
                syncStatusText = idx == 0 ? "Connecting to \(candidate)..." : "Trying fallback \(candidate)..."
                _ = try await echoServerClient.ping(serverURL: candidate, pin: pin, timeout: 4.0)
                if !pendingMacPodcastSubscriptions.isEmpty {
                    syncStatusText = "Syncing \(pendingMacPodcastSubscriptions.count) podcast(s) to Echo Server..."
                    await flushPendingServerPodcastSubscriptions(using: candidate, pin: pin)
                }
                syncStatusText = "Fetching catalog from \(candidate)..."
                let catalog = try await echoServerClient.fetchFullCatalog(serverURL: candidate, pin: pin)
                fetchedCatalog = catalog
                connectedURL = candidate
                break
            } catch {
                lastError = error
                if (error as NSError).code == 401 {
                    break
                }
            }
        }

        guard let catalog = fetchedCatalog, let targetURL = connectedURL else {
            if let urlErr = lastError as? URLError, urlErr.code == .notConnectedToInternet {
                syncError = "Could not reach My Echo Server (\(lastError?.localizedDescription ?? "Offline")). Check Local Network / Tailscale / internet connection."
            } else {
                syncError = "Could not reach My Echo Server: \(lastError?.localizedDescription ?? "Connection failed")"
            }
            syncStatusText = "Server sync failed"
            isSyncing = false
            return
        }

        activeEchoServerURL = targetURL
        echoServerName = catalog.serverName
        serverCatalog = catalog

        do {
            let selection = await echoServerClient.loadOfflineSelection()
            serverOfflineSelection = selection
            syncStatusText = selection.isEmpty ? "Updating catalog & artwork..." : "Syncing pinned offline music..."
            let downloaded = try await echoServerClient.syncPinnedOfflineContent(
                catalog: catalog,
                selection: selection,
                serverURL: targetURL,
                pin: pin,
                transcodeMP3: transcodeMP3
            ) { [weak self] update in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.syncStatusText = update.phase
                    self.syncCurrentItem = update.currentTitle
                    self.syncProgressFraction = Double(update.completed) / Double(max(1, update.total))
                }
            }
            serverDownloadedTrackIDs = downloaded
            lastSyncedAt = Date()
            await reloadLocalLibrary()
            let offlineCount = tracks.count
            syncStatusText = "Server synced · \(serverTracks.count) catalog · \(offlineCount) offline"
            syncCurrentItem = ""
            syncProgressFraction = 1.0
            isSyncing = false
        } catch {
            syncError = "Catalog synced, but offline download failed: \(error.localizedDescription)"
            await reloadLocalLibrary()
            syncStatusText = "Sync incomplete"
            isSyncing = false
        }
    }

    func syncWithMac() async {
        var url = macServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if (url.isEmpty || url.lowercased().contains("[fe80:")), let discovered = discoveredMacs.first {
            url = discovered.baseURLString
            macServerURL = url
            saveWiFiSyncSettings()
        }
        if url.isEmpty {
            url = macTailscaleURL.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let pin = pairingPIN.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty, !pin.isEmpty else {
            syncError = "Select your Mac (or enter its Wi-Fi / Tailscale URL) and 6-digit Pairing PIN first."
            return
        }
        guard !isSyncing else { return }

        saveWiFiSyncSettings()
        isSyncing = true
        syncError = nil
        syncProgressFraction = 0
        syncStatusText = "Connecting to \(url)..."
        let deviceName = UIDevice.current.name
        let localPodcastIndex = await podcastManager.downloadIndex()

        func runAttempt(targetURL: String) async throws -> SyncManifestPayload {
            try await syncEngine.performSync(
                serverURL: targetURL,
                pin: pin,
                clientName: deviceName,
                localPodcastIndex: localPodcastIndex
            ) { [weak self] update in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.syncStatusText = update.phase
                    self.syncCurrentItem = update.currentTitle
                    self.syncProgressFraction = Double(update.completed) / Double(max(1, update.total))
                }
            }
        }

        do {
            var candidates: [String] = [url]
            if let bonjourURL = discoveredMacs.first?.baseURLString, !candidates.contains(bonjourURL) {
                candidates.append(bonjourURL)
            }
            let tsURL = macTailscaleURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tsURL.isEmpty && !candidates.contains(tsURL) {
                candidates.append(tsURL)
            }

            var updatedManifest: SyncManifestPayload?
            var lastError: Error?
            for (idx, candidate) in candidates.enumerated() {
                do {
                    if idx > 0 {
                        syncStatusText = "Retrying via \(candidate)..."
                    }
                    if !pendingMacPodcastSubscriptions.isEmpty {
                        syncStatusText = "Syncing \(pendingMacPodcastSubscriptions.count) new podcast(s) to Mac..."
                        await flushPendingMacPodcastSubscriptions(using: candidate, pin: pin)
                    }
                    let result = try await runAttempt(targetURL: candidate)
                    updatedManifest = result
                    if idx == 1 && discoveredMacs.first?.baseURLString == candidate {
                        macServerURL = candidate
                        saveWiFiSyncSettings()
                    }
                    break
                } catch {
                    lastError = error
                }
            }

            guard let updated = updatedManifest else {
                throw lastError ?? URLError(.cannotConnectToHost)
            }
            localManifest = updated
            lastSyncedAt = Date()
            await reloadLocalLibrary()
            syncStatusText = "Synced · \(tracks.count) tracks, \(podcastShows.count) feeds"
            isSyncing = false
        } catch {
            if let urlErr = error as? URLError, urlErr.code == .notConnectedToInternet {
                syncError = "Could not reach \(macServerURL) (\(error.localizedDescription)). On iPhone, enable Settings → Privacy & Security → Local Network → My Echo."
            } else {
                syncError = "Could not reach \(macServerURL): \(error.localizedDescription)"
            }
            syncStatusText = "Sync failed"
            isSyncing = false
        }
    }

    // MARK: - Local Offline Library & Echo Server Catalog Hydration

    private static func buildAlbumGroups(from tracks: [SyncedTrack]) -> [SyncedAlbumGroup] {
        let grouped = Dictionary(grouping: tracks, by: \.albumKey)
        return grouped.compactMap { key, list in
            let sorted = list.sorted {
                ($0.discNumber ?? 1, $0.trackNumber ?? 999, $0.title) < ($1.discNumber ?? 1, $1.trackNumber ?? 999, $1.title)
            }
            guard let first = sorted.first else { return nil }
            return SyncedAlbumGroup(
                id: key,
                title: first.effectiveAlbum,
                artist: SyncedAlbumGroup.resolveDisplayArtist(for: sorted),
                year: sorted.compactMap(\.year).first,
                artworkHash: sorted.first(where: { $0.artworkHash != nil })?.artworkHash,
                tracks: sorted
            )
        }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    private static func deduplicatedPlaylists(_ raw: [SyncedPlaylist]) -> [SyncedPlaylist] {
        var seen: [String: SyncedPlaylist] = [:]
        var order: [String] = []
        for pl in raw {
            let k = pl.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if seen[k] == nil {
                order.append(k)
                seen[k] = pl
            } else if let prev = seen[k], pl.trackIDs.count > prev.trackIDs.count {
                seen[k] = pl
            }
        }
        return order.compactMap { seen[$0] }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func reloadLocalLibrary() async {
        let manifest = await syncEngine.loadLocalManifest()
        let syncBytes = await syncEngine.localStorageBytes()
        let cachedServerCatalog = await echoServerClient.loadCachedCatalog()
        let selection = await echoServerClient.loadOfflineSelection()
        let srvBytes = await echoServerClient.offlineStorageBytes()
        let ndOffline = await navidromeClient.loadOfflineTracks()
        let ndBytes = await navidromeClient.offlineStorageBytes()

        localManifest = manifest
        serverCatalog = cachedServerCatalog
        serverOfflineSelection = selection
        serverStorageBytes = srvBytes
        navidromeOfflineTracks = ndOffline
        localStorageBytes = syncBytes + srvBytes + ndBytes

        // Hydrate full Echo Server catalog (cached locally for instant browsing & search)
        let srvTracks = cachedServerCatalog?.tracks ?? []
        serverTracks = srvTracks
        serverTracksByID = Dictionary(srvTracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        serverAlbums = Self.buildAlbumGroups(from: srvTracks)
        serverPlaylists = Self.deduplicatedPlaylists(cachedServerCatalog?.playlists ?? [])
        if let srvName = cachedServerCatalog?.serverName, !srvName.isEmpty {
            echoServerName = srvName
        }

        let srvDownloadedIDs = await echoServerClient.downloadedTrackIDs(for: srvTracks)
        serverDownloadedTrackIDs = srvDownloadedIDs

        // Combine all offline tracks available locally (Echo Server pinned + Mac Wi-Fi synced + Navidrome saved)
        let srvOfflineTracks = srvTracks.filter { srvDownloadedIDs.contains($0.id) }
        let macTracks = manifest?.tracks ?? []
        var combinedOffline: [SyncedTrack] = []
        var seenIDs: Set<String> = []
        var seenTitleArtist: Set<String> = []

        func appendOfflineIfNew(_ list: [SyncedTrack]) {
            for t in list {
                let ta = "\(t.title.lowercased())::\(t.artist.lowercased())"
                if seenIDs.contains(t.id) || seenTitleArtist.contains(ta) { continue }
                seenIDs.insert(t.id)
                seenTitleArtist.insert(ta)
                combinedOffline.append(t)
            }
        }
        if syncSource == .echoServer {
            appendOfflineIfNew(srvOfflineTracks)
            appendOfflineIfNew(macTracks)
        } else {
            appendOfflineIfNew(macTracks)
            appendOfflineIfNew(srvOfflineTracks)
        }
        appendOfflineIfNew(ndOffline.map { $0.asSyncedTrack() })
        tracks = combinedOffline

        // Active playlists view follows the chosen sync source (falling back gracefully)
        if syncSource == .echoServer {
            playlists = !serverPlaylists.isEmpty ? serverPlaylists : Self.deduplicatedPlaylists(manifest?.playlists ?? [])
        } else {
            let macPls = Self.deduplicatedPlaylists(manifest?.playlists ?? [])
            playlists = !macPls.isEmpty ? macPls : serverPlaylists
        }
        episodes = manifest?.episodes ?? []

        // Hydrate synced album & artist editorial info from Server & Mac (preserving locally cached device entries)
        loadDeviceEditorialCacheIfNeeded()
        var editorialUpdated = false
        if let manifest {
            for item in manifest.albumEditorial {
                albumEditorialByKey[item.albumKey.lowercased()] = item
                editorialUpdated = true
            }
            for item in manifest.artistEditorial {
                artistEditorialByKey[item.artistKey.lowercased()] = item
                editorialUpdated = true
            }
        }
        if let cachedServerCatalog {
            for item in cachedServerCatalog.albumEditorial {
                albumEditorialByKey[item.albumKey.lowercased()] = item
                editorialUpdated = true
            }
            for item in cachedServerCatalog.artistEditorial {
                artistEditorialByKey[item.artistKey.lowercased()] = item
                editorialUpdated = true
            }
        }
        if editorialUpdated {
            saveDeviceEditorialCache()
        }

        let pendingFeeds = Set(pendingMacPodcastSubscriptions.map { Self.normalizedFeedURL($0.feedURL) })
        let activeFeeds: [SyncedPodcastFeed] = {
            if syncSource == .echoServer, let sFeeds = cachedServerCatalog?.podcastFeeds, !sFeeds.isEmpty {
                return sFeeds
            }
            if let mFeeds = manifest?.podcastFeeds, !mFeeds.isEmpty {
                return mFeeds
            }
            return cachedServerCatalog?.podcastFeeds ?? []
        }()

        if !activeFeeds.isEmpty || !(manifest?.episodes.isEmpty ?? true) {
            podcastShows = await podcastManager.mergeFromMacManifest(
                feeds: activeFeeds,
                syncedEpisodes: manifest?.episodes ?? [],
                pendingFeedURLs: pendingFeeds
            )
        } else {
            podcastShows = await podcastManager.loadShows()
        }

        albums = Self.buildAlbumGroups(from: tracks)
    }

    // MARK: - Echo Server Selective Offline Pinning & Hybrid Playback

    func isServerTrackDownloaded(_ trackID: String) -> Bool {
        if serverDownloadedTrackIDs.contains(trackID) { return true }
        return localManifest?.tracks.contains(where: { $0.id == trackID }) ?? false
    }

    func isServerAlbumPinned(_ albumKey: String) -> Bool {
        serverOfflineSelection.pinnedAlbumKeys.contains(albumKey.lowercased())
    }

    func isServerPlaylistPinned(_ playlistID: String) -> Bool {
        let key = playlistID.lowercased()
        return serverOfflineSelection.pinnedPlaylistIDs.contains { $0.lowercased() == key }
    }

    func isServerTrackPinned(_ trackID: String) -> Bool {
        serverOfflineSelection.pinnedTrackIDs.contains(trackID)
    }

    func toggleServerAlbumOffline(_ album: SyncedAlbumGroup) async {
        let key = album.id.lowercased()
        guard !downloadingServerIDs.contains("alb:\(key)") else { return }
        downloadingServerIDs.insert("alb:\(key)")
        defer { downloadingServerIDs.remove("alb:\(key)") }

        var sel = serverOfflineSelection
        let pinning = !sel.pinnedAlbumKeys.contains(key)
        if pinning {
            sel.pinnedAlbumKeys.insert(key)
        } else {
            sel.pinnedAlbumKeys.remove(key)
        }
        serverOfflineSelection = sel
        await echoServerClient.saveOfflineSelection(sel)

        if pinning {
            await downloadServerTracksImmediately(album.tracks)
        } else if let cat = serverCatalog {
            await echoServerClient.removeUnpinnedFiles(catalog: cat, selection: sel)
            await reloadLocalLibrary()
        }
    }

    func toggleServerPlaylistOffline(_ playlist: SyncedPlaylist) async {
        let key = playlist.id.lowercased()
        guard !downloadingServerIDs.contains("pl:\(key)") else { return }
        downloadingServerIDs.insert("pl:\(key)")
        defer { downloadingServerIDs.remove("pl:\(key)") }

        var sel = serverOfflineSelection
        let wasPinned = sel.pinnedPlaylistIDs.contains { $0.lowercased() == key }
        if wasPinned {
            sel.pinnedPlaylistIDs = sel.pinnedPlaylistIDs.filter { $0.lowercased() != key }
        } else {
            sel.pinnedPlaylistIDs.insert(playlist.id)
        }
        serverOfflineSelection = sel
        await echoServerClient.saveOfflineSelection(sel)

        if !wasPinned {
            let plTracks = playlist.trackIDs.compactMap { serverTracksByID[$0] }
            await downloadServerTracksImmediately(plTracks)
        } else if let cat = serverCatalog {
            await echoServerClient.removeUnpinnedFiles(catalog: cat, selection: sel)
            await reloadLocalLibrary()
        }
    }

    func toggleServerTrackOffline(_ track: SyncedTrack) async {
        guard !downloadingServerIDs.contains(track.id) else { return }
        downloadingServerIDs.insert(track.id)
        defer { downloadingServerIDs.remove(track.id) }

        var sel = serverOfflineSelection
        let pinning = !sel.pinnedTrackIDs.contains(track.id)
        if pinning {
            sel.pinnedTrackIDs.insert(track.id)
        } else {
            sel.pinnedTrackIDs.remove(track.id)
        }
        serverOfflineSelection = sel
        await echoServerClient.saveOfflineSelection(sel)

        if pinning {
            await downloadServerTracksImmediately([track])
        } else if let cat = serverCatalog {
            await echoServerClient.removeUnpinnedFiles(catalog: cat, selection: sel)
            await reloadLocalLibrary()
        }
    }

    private func downloadServerTracksImmediately(_ list: [SyncedTrack]) async {
        let pin = echoServerPIN.trimmingCharacters(in: .whitespacesAndNewlines)
        let urls = echoServerCandidateURLs()
        guard !pin.isEmpty, !urls.isEmpty else {
            syncError = "Connect to My Echo Server first to download offline tracks."
            return
        }
        let transcodeMP3 = echoServerAudioQuality.transcodeMP3
        syncError = nil
        for tr in list where !serverDownloadedTrackIDs.contains(tr.id) {
            downloadingServerIDs.insert(tr.id)
            var downloaded = false
            for url in urls {
                if (try? await echoServerClient.downloadTrackOffline(track: tr, serverURL: url, pin: pin, transcodeMP3: transcodeMP3)) != nil {
                    activeEchoServerURL = url
                    downloaded = true
                    break
                }
            }
            downloadingServerIDs.remove(tr.id)
            if downloaded {
                serverDownloadedTrackIDs.insert(tr.id)
            }
        }
        await reloadLocalLibrary()
    }

    private func existingLocalAudioURL(for track: SyncedTrack) -> URL? {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        if track.id.hasPrefix("ndoff-") {
            let songID = String(track.id.dropFirst("ndoff-".count))
            let u = docs.appendingPathComponent("MyEchoLibrary/NavidromeOffline/Tracks/\(songID).\(track.fileExtension)")
            return FileManager.default.fileExists(atPath: u.path) ? u : nil
        }
        let safe = EchoServerSyncClient.safeFileComponent(track.id)
        let ext = track.fileExtension.isEmpty ? "flac" : track.fileExtension.lowercased()
        let srvOrig = docs.appendingPathComponent("MyEchoLibrary/ServerTracks/\(safe).\(ext)")
        if FileManager.default.fileExists(atPath: srvOrig.path) { return srvOrig }
        let srvMP3 = docs.appendingPathComponent("MyEchoLibrary/ServerTracks/\(safe).mp3")
        if FileManager.default.fileExists(atPath: srvMP3.path) { return srvMP3 }
        let macFile = docs.appendingPathComponent("MyEchoLibrary/Tracks/\(track.id).\(track.fileExtension)")
        if FileManager.default.fileExists(atPath: macFile.path) { return macFile }
        return nil
    }

    /// Plays Echo Server tracks using downloaded offline files when available, seamlessly streaming the rest.
    func playServerTracks(_ list: [SyncedTrack], startingAt index: Int = 0) {
        let baseURL = activeEchoServerURL ?? echoServerCandidateURLs().first ?? ""
        let pin = echoServerPIN.trimmingCharacters(in: .whitespacesAndNewlines)
        let transcode = echoServerAudioQuality.transcodeMP3

        let items: [PlayableItem] = list.compactMap { t in
            let localArt = artworkFileURL(for: t.artworkHash)
            let remoteArt = echoServerArtworkURL(for: t.artworkHash, fullSize: false)
            if let localFile = existingLocalAudioURL(for: t) {
                return PlayableItem(
                    id: t.id,
                    title: t.title,
                    artist: t.artist,
                    album: t.effectiveAlbum,
                    duration: t.duration,
                    formatPrimary: t.formatPrimaryLabel,
                    formatDetail: t.formatDetailLabel,
                    isHiRes: t.isHiRes,
                    isLossless: t.isLossless,
                    localArtworkURL: localArt,
                    remoteArtworkURL: remoteArt,
                    source: .localFile(localFile)
                )
            }
            guard !baseURL.isEmpty, !pin.isEmpty,
                  let streamURL = EchoServerSyncClient.trackStreamURL(serverURL: baseURL, pin: pin, trackID: t.id, transcodeMP3: transcode) else {
                return nil
            }
            return PlayableItem(
                id: t.id,
                title: t.title,
                artist: t.artist,
                album: t.effectiveAlbum,
                duration: t.duration,
                formatPrimary: transcode ? "MP3" : t.formatPrimaryLabel,
                formatDetail: transcode ? "320k" : t.formatDetailLabel,
                isHiRes: !transcode && t.isHiRes,
                isLossless: !transcode && t.isLossless,
                localArtworkURL: localArt,
                remoteArtworkURL: remoteArt,
                source: .echoServerStream(trackID: t.id, url: streamURL)
            )
        }
        guard !items.isEmpty else { return }
        let safeIndex = max(0, min(index, items.count - 1))
        player.play(items: items, startingAt: safeIndex)
    }

    // MARK: - Album & Artist Editorial Info (Synced from Mac + Local Cache + Online Fallback)

    private static var editorialCacheFileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("MyEchoiOS", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("editorial-cache.json")
    }

    private struct EditorialCacheFile: Codable {
        var albums: [String: SyncedAlbumEditorial]
        var artists: [String: SyncedArtistEditorial]
    }

    private var loadedEditorialCacheOnce = false

    private func loadDeviceEditorialCacheIfNeeded() {
        guard !loadedEditorialCacheOnce else { return }
        loadedEditorialCacheOnce = true
        guard let data = try? Data(contentsOf: Self.editorialCacheFileURL) else { return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        if let decoded = try? dec.decode(EditorialCacheFile.self, from: data) {
            albumEditorialByKey = decoded.albums
            artistEditorialByKey = decoded.artists
        }
    }

    private func saveDeviceEditorialCache() {
        let payload = EditorialCacheFile(albums: albumEditorialByKey, artists: artistEditorialByKey)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        if let data = try? enc.encode(payload) {
            try? data.write(to: Self.editorialCacheFileURL, options: .atomic)
        }
    }

    func albumEditorial(for albumTitle: String) -> SyncedAlbumEditorial? {
        let key = albumTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return albumEditorialByKey[key]
    }

    func artistEditorial(for artistName: String) -> SyncedArtistEditorial? {
        let key = artistName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return artistEditorialByKey[key]
    }

    func ensureEditorialLoaded(albumTitle: String, artist: String, force: Bool = false) async {
        let albumKey = albumTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !albumKey.isEmpty else { return }
        if !force, let cached = albumEditorialByKey[albumKey], cached.hasDisplayableContent,
           Date().timeIntervalSince(cached.fetchedAt) < 14 * 24 * 60 * 60 {
            return
        }
        guard !fetchingEditorialKeys.contains(albumKey) else { return }
        fetchingEditorialKeys.insert(albumKey)
        defer { fetchingEditorialKeys.remove(albumKey) }

        let primaryArtist = artist
            .components(separatedBy: CharacterSet(charactersIn: ",;&"))
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? artist
        let isVarious = primaryArtist.lowercased() == "various artists" || primaryArtist.lowercased() == "unknown artist"

        async let dz = fetchDeezerEditorial(artist: isVarious ? "" : primaryArtist, album: albumTitle)
        async let albumWiki = fetchWikipediaExtract(
            candidates: ["\(albumTitle) (\(primaryArtist) album)", "\(albumTitle) (album)", albumTitle],
            artistHint: isVarious ? nil : primaryArtist
        )
        async let artistWiki: String? = isVarious
            ? nil
            : fetchWikipediaExtract(
                candidates: ["\(primaryArtist) (band)", "\(primaryArtist) (musician)", "\(primaryArtist) (singer)", primaryArtist],
                artistHint: nil
            )

        let dzInfo = await dz
        let aSum = await albumWiki
        let arSum = await artistWiki
        let now = Date()

        let info = SyncedAlbumEditorial(
            albumKey: albumKey,
            releaseDate: dzInfo.releaseDate,
            label: dzInfo.label,
            genres: dzInfo.genres,
            albumFans: dzInfo.albumFans,
            artistFans: dzInfo.artistFans,
            artistAlbumCount: dzInfo.artistAlbumCount,
            albumSummary: aSum,
            artistSummary: arSum,
            artistImageURL: dzInfo.artistImageURL,
            fetchedAt: now
        )
        albumEditorialByKey[albumKey] = info
        if !isVarious {
            let arKey = primaryArtist.lowercased()
            artistEditorialByKey[arKey] = SyncedArtistEditorial(
                artistKey: arKey,
                summary: arSum,
                fans: dzInfo.artistFans,
                albumCount: dzInfo.artistAlbumCount,
                imageURL: dzInfo.artistImageURL,
                fetchedAt: now
            )
        }
        saveDeviceEditorialCache()
    }

    private struct DeezerFetchedInfo {
        var releaseDate: String?
        var label: String?
        var genres: [String] = []
        var albumFans: Int?
        var artistFans: Int?
        var artistAlbumCount: Int?
        var artistImageURL: String?
    }

    private func fetchDeezerEditorial(artist: String, album: String) async -> DeezerFetchedInfo {
        var out = DeezerFetchedInfo()
        let q = artist.isEmpty ? album : "\(artist) \(album)"
        guard let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://api.deezer.com/search/album?q=\(encoded)&limit=5") else { return out }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("MyEchoiOS/1.3", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]],
              let match = list.first,
              let albumID = match["id"] as? Int,
              let detailURL = URL(string: "https://api.deezer.com/album/\(albumID)") else { return out }

        var dReq = URLRequest(url: detailURL, timeoutInterval: 8)
        dReq.setValue("MyEchoiOS/1.3", forHTTPHeaderField: "User-Agent")
        if let (dData, dResp) = try? await URLSession.shared.data(for: dReq),
           (dResp as? HTTPURLResponse)?.statusCode == 200,
           let detail = try? JSONSerialization.jsonObject(with: dData) as? [String: Any] {
            if let rd = detail["release_date"] as? String, !rd.isEmpty, rd != "0000-00-00" { out.releaseDate = rd }
            if let lbl = detail["label"] as? String, !lbl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.label = lbl }
            if let fans = detail["fans"] as? Int, fans > 0 { out.albumFans = fans }
            if let gObj = detail["genres"] as? [String: Any], let gArr = gObj["data"] as? [[String: Any]] {
                out.genres = gArr.compactMap { $0["name"] as? String }.filter { !$0.isEmpty }
            }
            if let aObj = detail["artist"] as? [String: Any], let aID = aObj["id"] as? Int {
                out.artistImageURL = aObj["picture_medium"] as? String
                if let aURL = URL(string: "https://api.deezer.com/artist/\(aID)") {
                    var aReq = URLRequest(url: aURL, timeoutInterval: 8)
                    aReq.setValue("MyEchoiOS/1.3", forHTTPHeaderField: "User-Agent")
                    if let (aData, aResp) = try? await URLSession.shared.data(for: aReq),
                       (aResp as? HTTPURLResponse)?.statusCode == 200,
                       let aDetail = try? JSONSerialization.jsonObject(with: aData) as? [String: Any] {
                        if let f = aDetail["nb_fan"] as? Int, f > 0 { out.artistFans = f }
                        if let c = aDetail["nb_album"] as? Int, c > 0 { out.artistAlbumCount = c }
                    }
                }
            }
        }
        return out
    }

    private func fetchWikipediaExtract(candidates: [String], artistHint: String?) async -> String? {
        let keywords = ["album", "band", "singer", "musician", "music", "song", "record", "electronic", "rock", "pop", "hip hop", "jazz", "composer", "dj", "duo", "group", "rapper", "producer", "studio"]
        let normArtist = artistHint?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)

        for raw in candidates {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let slug = trimmed.replacingOccurrences(of: " ", with: "_")
            guard let enc = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                  let url = URL(string: "https://en.wikipedia.org/api/rest_v1/page/summary/\(enc)") else { continue }
            var req = URLRequest(url: url, timeoutInterval: 6)
            req.setValue("MyEchoiOS/1.3", forHTTPHeaderField: "User-Agent")
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (json["type"] as? String) != "disambiguation",
                  let extract = json["extract"] as? String else { continue }
            let clean = extract.trimmingCharacters(in: .whitespacesAndNewlines)
            guard clean.count >= 40 else { continue }
            let lower = clean.lowercased()
            guard keywords.contains(where: { lower.contains($0) }) else { continue }
            if let normArtist, !normArtist.isEmpty,
               !trimmed.lowercased().contains(normArtist) && !lower.contains(normArtist) {
                continue
            }
            return clean
        }
        return nil
    }

    // MARK: - Standalone Podcast RSS Refresh & Deduplicated Direct Downloads

    func refreshAllPodcastFeeds(downloadNew: Bool = false) async {
        guard !isRefreshingPodcasts else { return }
        isRefreshingPodcasts = true
        podcastError = nil
        podcastStatusText = "Refreshing \(podcastShows.count) podcast feeds..."
        var updatedShows = podcastShows
        var newDownloads = 0

        for show in updatedShows where !show.feedURL.isEmpty {
            do {
                updatedShows = try await podcastManager.refreshFeed(showID: show.id)
                podcastShows = updatedShows
                if downloadNew || autoDownloadNewPodcasts,
                   let freshShow = updatedShows.first(where: { $0.id == show.id }) {
                    let limit = freshShow.episodesToKeep > 0 ? freshShow.episodesToKeep : 3
                    let missing = freshShow.episodes.prefix(limit).filter { $0.downloadOrigin == .none && !$0.audioURL.isEmpty }
                    for ep in missing {
                        downloadingEpisodeIDs.insert(ep.id)
                        if let after = try? await podcastManager.downloadEpisode(showID: freshShow.id, episodeID: ep.id) {
                            updatedShows = after
                            podcastShows = after
                            newDownloads += 1
                        }
                        downloadingEpisodeIDs.remove(ep.id)
                    }
                }
            } catch {
                podcastError = "\(show.title): \(error.localizedDescription)"
            }
        }

        localStorageBytes = await syncEngine.localStorageBytes()
        podcastStatusText = newDownloads > 0
            ? "Updated feeds · downloaded \(newDownloads) new episode\(newDownloads == 1 ? "" : "s")"
            : "Feeds up to date"
        isRefreshingPodcasts = false
    }

    func refreshPodcastShow(_ show: iOSPodcastShow, downloadNew: Bool = false) async {
        isRefreshingPodcasts = true
        podcastError = nil
        do {
            var updated = try await podcastManager.refreshFeed(showID: show.id)
            podcastShows = updated
            if downloadNew, let freshShow = updated.first(where: { $0.id == show.id }) {
                let limit = freshShow.episodesToKeep > 0 ? freshShow.episodesToKeep : 3
                let missing = freshShow.episodes.prefix(limit).filter { $0.downloadOrigin == .none && !$0.audioURL.isEmpty }
                for ep in missing {
                    downloadingEpisodeIDs.insert(ep.id)
                    if let after = try? await podcastManager.downloadEpisode(showID: freshShow.id, episodeID: ep.id) {
                        updated = after
                        podcastShows = after
                    }
                    downloadingEpisodeIDs.remove(ep.id)
                }
            }
            localStorageBytes = await syncEngine.localStorageBytes()
            podcastStatusText = "Refreshed \(show.title)"
        } catch {
            podcastError = error.localizedDescription
        }
        isRefreshingPodcasts = false
    }

    func downloadPodcastEpisode(_ episode: iOSPodcastEpisode) async {
        guard !downloadingEpisodeIDs.contains(episode.id) else { return }
        downloadingEpisodeIDs.insert(episode.id)
        podcastError = nil
        do {
            podcastShows = try await podcastManager.downloadEpisode(showID: episode.showID, episodeID: episode.id)
            localStorageBytes = await syncEngine.localStorageBytes()
        } catch {
            podcastError = error.localizedDescription
        }
        downloadingEpisodeIDs.remove(episode.id)
    }

    func deletePodcastEpisodeDownload(_ episode: iOSPodcastEpisode) async {
        podcastShows = await podcastManager.deleteDownloadedEpisode(showID: episode.showID, episodeID: episode.id)
        localStorageBytes = await syncEngine.localStorageBytes()
    }

    // MARK: - Online Podcast Directory Search & Subscribe (Synced Back to Mac)

    static func normalizedFeedURL(_ raw: String) -> String {
        raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
    }

    func isPodcastSubscribed(feedURL: String) -> Bool {
        let target = Self.normalizedFeedURL(feedURL)
        guard !target.isEmpty else { return false }
        return podcastShows.contains { Self.normalizedFeedURL($0.feedURL) == target }
    }

    func selectPodcastCategory(_ category: iOSPodcastCategory) {
        if podcastCategory == category && category != .featured {
            podcastCategory = nil
        } else {
            podcastCategory = category
        }
        schedulePodcastDirectorySearch(immediate: true)
    }

    func schedulePodcastDirectorySearch(immediate: Bool = false) {
        podcastDirectorySearchTask?.cancel()
        let q = podcastSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard podcastSearchIsOnline else {
            isSearchingPodcastDirectory = false
            return
        }
        let activeCategory = podcastCategory
        if q.isEmpty && (activeCategory == nil || activeCategory == .featured) {
            podcastDirectoryResults = iOSPodcastManager.curatedFeaturedShows
            isSearchingPodcastDirectory = false
            return
        }
        isSearchingPodcastDirectory = true
        podcastError = nil
        let directory = podcastDirectory
        podcastDirectorySearchTask = Task { [weak self] in
            if !immediate {
                try? await Task.sleep(for: .milliseconds(280))
            }
            guard !Task.isCancelled, let self else { return }
            await self.searchPodcastDirectories(query: q, directory: directory, category: activeCategory)
        }
    }

    func searchPodcastDirectories(query: String, directory: iOSPodcastDirectory, category: iOSPodcastCategory?) async {
        isSearchingPodcastDirectory = true
        podcastError = nil
        do {
            let results = try await podcastManager.searchDirectories(query: query, directory: directory, category: category)
            guard !Task.isCancelled else { return }
            podcastDirectoryResults = results
            isSearchingPodcastDirectory = false
        } catch {
            guard !Task.isCancelled else { return }
            podcastError = error.localizedDescription
            isSearchingPodcastDirectory = false
        }
    }

    func subscribeToPodcastFromiOS(_ result: iOSPodcastSearchResult) async {
        let norm = Self.normalizedFeedURL(result.feedURL)
        guard !norm.isEmpty, !subscribingPodcastFeedURLs.contains(norm) else { return }
        if isPodcastSubscribed(feedURL: result.feedURL) {
            podcastStatusText = "Already subscribed to \(result.title)"
            return
        }

        subscribingPodcastFeedURLs.insert(norm)
        podcastError = nil
        podcastStatusText = "Subscribing to \(result.title)..."

        var macShowID: String?
        var syncedUpstream = false

        if syncSource == .echoServer {
            let pin = echoServerPIN.trimmingCharacters(in: .whitespacesAndNewlines)
            let urls = echoServerCandidateURLs()
            let newID = UUID().uuidString
            if !pin.isEmpty && !urls.isEmpty {
                let feed = SyncedPodcastFeed(
                    id: newID,
                    title: result.title,
                    author: result.author,
                    description: "",
                    feedURL: result.feedURL,
                    artworkURL: result.artworkURL,
                    artworkHash: nil,
                    episodesToKeep: 3,
                    isSelectedForAutoSync: true
                )
                for url in urls {
                    if (try? await echoServerClient.pushPodcastFeed(serverURL: url, pin: pin, feed: feed)) != nil {
                        activeEchoServerURL = url
                        macShowID = newID
                        syncedUpstream = true
                        break
                    }
                }
            }
        } else {
            let pin = pairingPIN.trimmingCharacters(in: .whitespacesAndNewlines)
            let urls = macCandidateURLs()
            if !pin.isEmpty && !urls.isEmpty {
                let req = MacPodcastSubscribeRequest(
                    feedURL: result.feedURL,
                    fallbackArtworkURL: result.artworkURL,
                    selectForSync: true
                )
                for url in urls {
                    if let res = try? await syncEngine.subscribePodcastOnMac(serverURL: url, pin: pin, request: req), res.ok {
                        macShowID = res.showID
                        syncedUpstream = true
                        break
                    }
                }
            }
        }

        let targetLabel = syncSource == .echoServer ? "Echo Server" : "Mac"
        do {
            podcastShows = try await podcastManager.subscribeLocally(result: result, preferredShowID: macShowID)
            if syncedUpstream {
                pendingMacPodcastSubscriptions.removeAll { Self.normalizedFeedURL($0.feedURL) == norm }
                savePendingMacPodcastSubscriptions()
                podcastStatusText = "Subscribed & added to \(targetLabel): \(result.title)"
                Task { [weak self] in
                    await self?.syncNow()
                }
            } else {
                if !pendingMacPodcastSubscriptions.contains(where: { Self.normalizedFeedURL($0.feedURL) == norm }) {
                    pendingMacPodcastSubscriptions.append(
                        PendingMacPodcastSubscription(feedURL: result.feedURL, fallbackArtworkURL: result.artworkURL)
                    )
                    savePendingMacPodcastSubscriptions()
                }
                podcastStatusText = "Subscribed on device · will sync to \(targetLabel) on next sync"
            }
        } catch {
            podcastError = "Failed to subscribe to \(result.title): \(error.localizedDescription)"
        }

        subscribingPodcastFeedURLs.remove(norm)
    }

    private func flushPendingServerPodcastSubscriptions(using url: String, pin: String) async {
        guard !pendingMacPodcastSubscriptions.isEmpty else { return }
        var remaining: [PendingMacPodcastSubscription] = []
        var pushedCount = 0

        for item in pendingMacPodcastSubscriptions {
            let norm = Self.normalizedFeedURL(item.feedURL)
            let localShow = podcastShows.first { Self.normalizedFeedURL($0.feedURL) == norm }
            let feed = SyncedPodcastFeed(
                id: localShow?.id ?? UUID().uuidString,
                title: localShow?.title ?? item.feedURL,
                author: localShow?.author ?? "",
                description: localShow?.description ?? "",
                feedURL: item.feedURL,
                artworkURL: localShow?.artworkURL ?? item.fallbackArtworkURL,
                artworkHash: localShow?.artworkHash,
                episodesToKeep: localShow?.episodesToKeep ?? 3,
                isSelectedForAutoSync: true
            )
            if (try? await echoServerClient.pushPodcastFeed(serverURL: url, pin: pin, feed: feed)) != nil {
                pushedCount += 1
            } else {
                remaining.append(item)
            }
        }

        if pushedCount > 0 {
            pendingMacPodcastSubscriptions = remaining
            savePendingMacPodcastSubscriptions()
            podcastStatusText = "Synced \(pushedCount) queued podcast\(pushedCount == 1 ? "" : "s") to Echo Server"
        }
    }

    private func flushPendingMacPodcastSubscriptions(using url: String, pin: String) async {
        guard !pendingMacPodcastSubscriptions.isEmpty else { return }
        var remaining: [PendingMacPodcastSubscription] = []
        var pushedCount = 0

        for item in pendingMacPodcastSubscriptions {
            let req = MacPodcastSubscribeRequest(
                feedURL: item.feedURL,
                fallbackArtworkURL: item.fallbackArtworkURL,
                selectForSync: true
            )
            if let res = try? await syncEngine.subscribePodcastOnMac(serverURL: url, pin: pin, request: req), res.ok {
                pushedCount += 1
            } else {
                remaining.append(item)
            }
        }

        if pushedCount > 0 {
            pendingMacPodcastSubscriptions = remaining
            savePendingMacPodcastSubscriptions()
            podcastStatusText = "Added \(pushedCount) queued podcast\(pushedCount == 1 ? "" : "s") to Mac"
        }
    }

    func playPodcastEpisode(_ episode: iOSPodcastEpisode, in show: iOSPodcastShow) async {
        let localArt = artworkFileURL(for: episode.artworkHash ?? show.artworkHash)
        let remoteArt = show.artworkURL.flatMap(URL.init(string:))

        if let localURL = await podcastManager.localFileURL(for: episode) {
            let badge = episode.downloadOrigin == .downloadedOnDevice ? "DOWNLOADED" : "SYNCED"
            let item = PlayableItem(
                id: episode.id,
                title: episode.title,
                artist: show.title,
                album: show.author.isEmpty ? "Podcast" : show.author,
                duration: episode.duration,
                formatPrimary: episode.fileExtension.uppercased(),
                formatDetail: badge,
                isHiRes: false,
                isLossless: false,
                localArtworkURL: localArt,
                remoteArtworkURL: remoteArt,
                source: .localFile(localURL)
            )
            player.play(items: [item], startingAt: 0)
        } else if let streamURL = URL(string: episode.audioURL), !episode.audioURL.isEmpty {
            let item = PlayableItem(
                id: episode.id,
                title: episode.title,
                artist: show.title,
                album: show.author.isEmpty ? "Podcast" : show.author,
                duration: episode.duration,
                formatPrimary: episode.fileExtension.uppercased(),
                formatDetail: "STREAM",
                isHiRes: false,
                isLossless: false,
                localArtworkURL: localArt,
                remoteArtworkURL: remoteArt,
                source: .podcastStream(streamURL)
            )
            player.play(items: [item], startingAt: 0)
        }
    }

    func artworkFileURL(for hash: String?) -> URL? {
        guard let hash, !hash.isEmpty else { return nil }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        if hash.hasPrefix("ndart-") {
            let safe = String(hash.dropFirst("ndart-".count)).replacingOccurrences(of: "/", with: "_")
            let url = docs.appendingPathComponent("MyEchoLibrary/NavidromeOffline/Artwork/\(safe).jpg")
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        let url = docs.appendingPathComponent("MyEchoLibrary/Artwork/\(hash).jpg")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func playLocalTracks(_ list: [SyncedTrack], startingAt index: Int = 0) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let items: [PlayableItem] = list.map { t in
            let fileURL: URL
            if let existing = existingLocalAudioURL(for: t) {
                fileURL = existing
            } else if t.id.hasPrefix("ndoff-") {
                let songID = String(t.id.dropFirst("ndoff-".count))
                fileURL = docs.appendingPathComponent("MyEchoLibrary/NavidromeOffline/Tracks/\(songID).\(t.fileExtension)")
            } else {
                fileURL = docs.appendingPathComponent("MyEchoLibrary/Tracks/\(t.id).\(t.fileExtension)")
            }
            return PlayableItem(
                id: t.id,
                title: t.title,
                artist: t.artist,
                album: t.effectiveAlbum,
                duration: t.duration,
                formatPrimary: t.formatPrimaryLabel,
                formatDetail: t.formatDetailLabel,
                isHiRes: t.isHiRes,
                isLossless: t.isLossless,
                localArtworkURL: artworkFileURL(for: t.artworkHash),
                remoteArtworkURL: echoServerArtworkURL(for: t.artworkHash),
                source: .localFile(fileURL)
            )
        }
        player.play(items: items, startingAt: index)
    }

    func playLocalEpisode(_ ep: SyncedEpisode) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let fileURL = docs.appendingPathComponent("MyEchoLibrary/Episodes/\(ep.id).\(ep.fileExtension)")
        let item = PlayableItem(
            id: ep.id,
            title: ep.title,
            artist: ep.showTitle,
            album: "Podcast",
            duration: ep.duration,
            formatPrimary: ep.fileExtension.uppercased(),
            formatDetail: "PODCAST",
            isHiRes: false,
            isLossless: false,
            localArtworkURL: artworkFileURL(for: ep.artworkHash),
            remoteArtworkURL: nil,
            source: .localFile(fileURL)
        )
        player.play(items: [item], startingAt: 0)
    }

    // MARK: - Navidrome (Tailscale) On-The-Go Streaming

    func testNavidromeConnection() async {
        isTestingNavidrome = true
        navidromeError = nil
        do {
            let version = try await navidromeClient.ping(config: navidromeConfig)
            navidromeStatusText = "Connected · \(version)"
            isTestingNavidrome = false
            await refreshNavidromeHome()
        } catch {
            navidromeStatusText = nil
            navidromeError = error.localizedDescription
            isTestingNavidrome = false
        }
    }

    func refreshNavidromeHome() async {
        guard navidromeConfig.isConfigured else { return }
        isLoadingNavidrome = true
        navidromeError = nil
        let cfg = navidromeConfig
        let listType = navidromeAlbumListType
        do {
            async let albumsTask = navidromeClient.fetchAlbums(type: listType, size: 36, config: cfg)
            async let playlistsTask = navidromeClient.fetchPlaylists(config: cfg)
            navidromeAlbums = try await albumsTask
            navidromePlaylists = (try? await playlistsTask) ?? []
            isLoadingNavidrome = false
        } catch {
            navidromeError = error.localizedDescription
            isLoadingNavidrome = false
        }
    }

    func scheduleNavidromeSearch(query: String? = nil, immediate: Bool = false) {
        if let query {
            navidromeSearchQuery = query
        }
        navidromeSearchTask?.cancel()
        let q = navidromeSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            navidromeSearchArtists = []
            navidromeSearchAlbums = []
            navidromeSearchSongs = []
            isSearchingNavidrome = false
            return
        }
        guard navidromeConfig.isConfigured else { return }

        isSearchingNavidrome = true
        navidromeSearchTask = Task { [weak self] in
            if !immediate {
                try? await Task.sleep(for: .milliseconds(280))
            }
            guard !Task.isCancelled, let self else { return }
            await self.searchNavidrome()
        }
    }

    func searchNavidrome() async {
        let q = navidromeSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, navidromeConfig.isConfigured else {
            navidromeSearchArtists = []
            navidromeSearchAlbums = []
            navidromeSearchSongs = []
            isSearchingNavidrome = false
            return
        }
        isSearchingNavidrome = true
        navidromeError = nil
        let cfg = navidromeConfig
        do {
            let res = try await navidromeClient.search(query: q, config: cfg)
            guard !Task.isCancelled, navidromeSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines) == q else {
                return
            }
            navidromeSearchArtists = res.artists
            navidromeSearchAlbums = res.albums
            navidromeSearchSongs = res.songs
            isSearchingNavidrome = false
        } catch {
            guard !Task.isCancelled else { return }
            navidromeError = error.localizedDescription
            isSearchingNavidrome = false
        }
    }

    var matchingNavidromePlaylists: [NavidromePlaylist] {
        let q = navidromeSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return navidromePlaylists }
        return navidromePlaylists.filter { $0.name.lowercased().contains(q) }
    }

    func isNavidromeSongOffline(_ songID: String) -> Bool {
        navidromeOfflineTracks.contains(where: { $0.id == songID })
    }

    func downloadNavidromeSongOffline(_ song: NavidromeSong) async {
        guard navidromeConfig.isConfigured, !downloadingNavidromeIDs.contains(song.id) else { return }
        downloadingNavidromeIDs.insert(song.id)
        navidromeError = nil
        do {
            _ = try await navidromeClient.downloadSongOffline(song, config: navidromeConfig)
            await reloadLocalLibrary()
        } catch {
            navidromeError = error.localizedDescription
        }
        downloadingNavidromeIDs.remove(song.id)
    }

    func downloadNavidromeAlbumOffline(songs: [NavidromeSong]) async {
        guard navidromeConfig.isConfigured else { return }
        for song in songs where !isNavidromeSongOffline(song.id) {
            await downloadNavidromeSongOffline(song)
        }
    }

    func removeNavidromeOfflineSong(_ songID: String) async {
        _ = await navidromeClient.removeOfflineSong(songID: songID)
        await reloadLocalLibrary()
    }

    func playNavidromeSongs(_ songs: [NavidromeSong], startingAt index: Int = 0) {
        let cfg = navidromeConfig
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let offlineByID = Dictionary(uniqueKeysWithValues: navidromeOfflineTracks.map { ($0.id, $0) })

        let items: [PlayableItem] = songs.compactMap { s in
            let primary = (s.suffix ?? "STREAM").uppercased()
            let detail = cfg.streamQuality == .original
                ? (s.bitRate.map { "\($0)k" } ?? "TAILSCALE")
                : "\(cfg.streamQuality.rawValue)k"

            // If already downloaded offline, play directly from local storage!
            if let offline = offlineByID[s.id] {
                let localURL = docs.appendingPathComponent("MyEchoLibrary/NavidromeOffline/Tracks/\(offline.localFileName)")
                if FileManager.default.fileExists(atPath: localURL.path) {
                    return PlayableItem(
                        id: "nd-\(s.id)",
                        title: s.title,
                        artist: s.artist,
                        album: s.album,
                        duration: TimeInterval(s.duration),
                        formatPrimary: offline.format.uppercased(),
                        formatDetail: offline.bitrate.map { "\($0)k" } ?? "OFFLINE",
                        isHiRes: false,
                        isLossless: ["FLAC", "ALAC", "WAV"].contains(offline.format.uppercased()),
                        localArtworkURL: artworkFileURL(for: offline.coverArtID.map { "ndart-\($0)" }),
                        remoteArtworkURL: NavidromeClient.coverArtURL(coverArtID: s.coverArt, size: 600, config: cfg),
                        source: .localFile(localURL)
                    )
                }
            }

            guard let url = NavidromeClient.streamURL(songID: s.id, config: cfg) else { return nil }
            return PlayableItem(
                id: "nd-\(s.id)",
                title: s.title,
                artist: s.artist,
                album: s.album,
                duration: TimeInterval(s.duration),
                formatPrimary: primary,
                formatDetail: detail,
                isHiRes: false,
                isLossless: primary == "FLAC" || primary == "ALAC" || primary == "WAV",
                localArtworkURL: nil,
                remoteArtworkURL: NavidromeClient.coverArtURL(coverArtID: s.coverArt, size: 600, config: cfg),
                source: .navidromeStream(songID: s.id, url: url)
            )
        }
        player.play(items: items, startingAt: index)
    }

    // MARK: - Mac Full Library Search & Remote Add-to-Sync

    private func macCandidateURLs() -> [String] {
        var candidates: [String] = []
        let primary = macServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !primary.isEmpty && !primary.lowercased().contains("[fe80:") {
            candidates.append(primary)
        }
        if let bonjour = discoveredMacs.first?.baseURLString, !candidates.contains(bonjour) {
            candidates.append(bonjour)
        }
        let ts = macTailscaleURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ts.isEmpty && !candidates.contains(ts) {
            candidates.append(ts)
        }
        return candidates
    }

    func macArtworkURL(for hash: String?) -> URL? {
        guard let hash, !hash.isEmpty, let base = macCandidateURLs().first else { return nil }
        var trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.lowercased().hasPrefix("http://") && !trimmed.lowercased().hasPrefix("https://") {
            trimmed = "http://" + trimmed
        }
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        let pin = pairingPIN.trimmingCharacters(in: .whitespacesAndNewlines)
        return URL(string: "\(trimmed)/api/v1/artwork/\(hash)?token=\(pin)")
    }

    func scheduleMacLibrarySearch(query: String, immediate: Bool = false) {
        macLibrarySearchTask?.cancel()
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            macSearchAlbums = []
            macSearchTracks = []
            macSearchError = nil
            isSearchingMacLibrary = false
            return
        }
        isSearchingMacLibrary = true
        macLibrarySearchTask = Task { [weak self] in
            if !immediate { try? await Task.sleep(for: .milliseconds(280)) }
            guard !Task.isCancelled, let self else { return }
            await self.searchMacLibrary(query: q)
        }
    }

    func searchMacLibrary(query: String) async {
        let pin = pairingPIN.trimmingCharacters(in: .whitespacesAndNewlines)
        let urls = macCandidateURLs()
        guard !pin.isEmpty, !urls.isEmpty else {
            macSearchError = "Pair with your Mac (enter 6-digit PIN in Sync tab) to search your full Mac library."
            isSearchingMacLibrary = false
            return
        }
        isSearchingMacLibrary = true
        macSearchError = nil
        var lastErr: Error?
        for url in urls {
            do {
                let res = try await syncEngine.searchMacLibrary(serverURL: url, pin: pin, query: query)
                guard !Task.isCancelled else { return }
                macSearchAlbums = res.albums
                macSearchTracks = res.tracks
                isSearchingMacLibrary = false
                return
            } catch {
                lastErr = error
            }
        }
        macSearchError = lastErr?.localizedDescription ?? "Could not reach My Echo on Mac."
        isSearchingMacLibrary = false
    }

    func toggleMacSyncTrack(_ track: MacLibrarySearchTrack) async {
        let pin = pairingPIN.trimmingCharacters(in: .whitespacesAndNewlines)
        let urls = macCandidateURLs()
        guard !pin.isEmpty, !urls.isEmpty, !togglingMacSyncIDs.contains(track.id) else { return }
        togglingMacSyncIDs.insert(track.id)
        let newSelected = !track.isSelectedForSync
        let req = MacRemoteSyncSelectRequest(deviceID: localManifest?.deviceID, trackID: track.id, albumKey: nil, selected: newSelected)
        for url in urls {
            if let res = try? await syncEngine.setMacSyncSelection(serverURL: url, pin: pin, request: req), res.ok {
                if let idx = macSearchTracks.firstIndex(where: { $0.id == track.id }) {
                    macSearchTracks[idx].isSelectedForSync = newSelected
                }
                togglingMacSyncIDs.remove(track.id)
                await syncNow()
                return
            }
        }
        macSearchError = "Could not update sync selection on Mac."
        togglingMacSyncIDs.remove(track.id)
    }

    func toggleMacSyncAlbum(_ album: MacLibrarySearchAlbum) async {
        let pin = pairingPIN.trimmingCharacters(in: .whitespacesAndNewlines)
        let urls = macCandidateURLs()
        guard !pin.isEmpty, !urls.isEmpty, !togglingMacSyncIDs.contains(album.albumKey) else { return }
        togglingMacSyncIDs.insert(album.albumKey)
        let newSelected = !album.isSelectedForSync
        let req = MacRemoteSyncSelectRequest(deviceID: localManifest?.deviceID, trackID: nil, albumKey: album.albumKey, selected: newSelected)
        for url in urls {
            if let res = try? await syncEngine.setMacSyncSelection(serverURL: url, pin: pin, request: req), res.ok {
                if let idx = macSearchAlbums.firstIndex(where: { $0.albumKey == album.albumKey }) {
                    macSearchAlbums[idx].isSelectedForSync = newSelected
                }
                for i in macSearchTracks.indices where macSearchTracks[i].albumKey == album.albumKey {
                    macSearchTracks[i].isSelectedForSync = newSelected
                }
                togglingMacSyncIDs.remove(album.albumKey)
                await syncNow()
                return
            }
        }
        macSearchError = "Could not update album sync selection on Mac."
        togglingMacSyncIDs.remove(album.albumKey)
    }
}
