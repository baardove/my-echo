import Foundation
import SwiftUI

// MARK: - Retro Hi-Fi Theme (Matches My Echo macOS)

enum EchoiOSTheme {
    static let canvas = Color(red: 0.047, green: 0.055, blue: 0.075)
    static let surface = Color(red: 0.082, green: 0.094, blue: 0.129)
    static let surfaceElevated = Color(red: 0.118, green: 0.135, blue: 0.180)
    static let neoMint = Color(red: 0.00, green: 0.94, blue: 0.60)
    static let neoCyan = Color(red: 0.00, green: 0.83, blue: 1.00)
    static let hiResGold = Color(red: 1.00, green: 0.72, blue: 0.00)
    static let dangerCoral = Color(red: 1.00, green: 0.34, blue: 0.38)
    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.70)
    static let textMuted = Color.white.opacity(0.45)
    static let border = Color.white.opacity(0.10)
    static let borderStrong = Color.white.opacity(0.20)
    static let radiusCard: CGFloat = 8
    static let radiusControl: CGFloat = 6
    static let radiusSmall: CGFloat = 4
}

// MARK: - Library Search Sources (Selectable via Library Gear Menu)

enum LibrarySearchSource: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case onDevice = "onDevice"
    case server = "server"
    case macLibrary = "macLibrary"
    case navidrome = "navidrome"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .onDevice: return "On Device"
        case .server: return "Server"
        case .macLibrary: return "Mac Library"
        case .navidrome: return "Navidrome"
        }
    }

    var subtitle: String {
        switch self {
        case .onDevice: return "Offline albums & tracks on this device"
        case .server: return "My Echo Server catalog"
        case .macLibrary: return "Search full Mac library"
        case .navidrome: return "Navidrome streaming server"
        }
    }

    var icon: String {
        switch self {
        case .onDevice: return "iphone"
        case .server: return "server.rack"
        case .macLibrary: return "desktopcomputer"
        case .navidrome: return "antenna.radiowaves.left.and.right"
        }
    }
}

// MARK: - Sync Source Selection (My Echo Server Primary + Optional Mac Wi-Fi Sync)

enum iOSSyncSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case echoServer = "echoServer"
    case macWiFi = "macWiFi"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .echoServer: return "My Echo Server"
        case .macWiFi: return "My Echo on Mac"
        }
    }

    var shortName: String {
        switch self {
        case .echoServer: return "Echo Server"
        case .macWiFi: return "Mac Wi-Fi"
        }
    }

    var icon: String {
        switch self {
        case .echoServer: return "server.rack"
        case .macWiFi: return "desktopcomputer"
        }
    }

    var subtitle: String {
        switch self {
        case .echoServer: return "Unraid / Docker server · works without Mac running"
        case .macWiFi: return "Direct Mac Wi-Fi / Tailscale sync · no server required"
        }
    }
}

enum EchoServerAudioQuality: String, Codable, CaseIterable, Identifiable, Sendable {
    case original = "original"
    case mp3320 = "mp3_320"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .original: return "Original Lossless (FLAC / Raw)"
        case .mp3320: return "High · 320 kbps MP3"
        }
    }

    var transcodeMP3: Bool {
        self == .mp3320
    }
}

struct EchoServerOfflineSelection: Codable, Hashable, Sendable {
    var pinnedAlbumKeys: Set<String> = []
    var pinnedPlaylistIDs: Set<String> = []
    var pinnedTrackIDs: Set<String> = []

    var isEmpty: Bool {
        pinnedAlbumKeys.isEmpty && pinnedPlaylistIDs.isEmpty && pinnedTrackIDs.isEmpty
    }
}

struct EchoServerPingPayload: Codable, Sendable {
    var app: String
    var serverKind: String
    var serverName: String
    var manifestVersion: String
    var trackCount: Int
    var playlistCount: Int
    var totalBytes: Int64

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        app = try c.decodeIfPresent(String.self, forKey: .app) ?? "My Echo Server"
        serverKind = try c.decodeIfPresent(String.self, forKey: .serverKind) ?? "echo-server"
        serverName = try c.decodeIfPresent(String.self, forKey: .serverName) ?? "My Echo Server"
        manifestVersion = try c.decodeIfPresent(String.self, forKey: .manifestVersion) ?? ""
        trackCount = try c.decodeIfPresent(Int.self, forKey: .trackCount) ?? 0
        playlistCount = try c.decodeIfPresent(Int.self, forKey: .playlistCount) ?? 0
        totalBytes = try c.decodeIfPresent(Int64.self, forKey: .totalBytes) ?? 0
    }
}

struct EchoServerFullCatalogPayload: Codable, Sendable {
    var serverName: String
    var serverKind: String
    var catalogVersion: String
    var generatedAt: Date
    var tracks: [SyncedTrack]
    var playlists: [SyncedPlaylist]
    var podcastFeeds: [SyncedPodcastFeed]
    var albumEditorial: [SyncedAlbumEditorial]
    var artistEditorial: [SyncedArtistEditorial]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        serverName = try c.decodeIfPresent(String.self, forKey: .serverName) ?? "My Echo Server"
        serverKind = try c.decodeIfPresent(String.self, forKey: .serverKind) ?? "echo-server"
        catalogVersion = try c.decodeIfPresent(String.self, forKey: .catalogVersion) ?? ""
        generatedAt = try c.decodeIfPresent(Date.self, forKey: .generatedAt) ?? Date()
        tracks = try c.decodeIfPresent([SyncedTrack].self, forKey: .tracks) ?? []
        playlists = try c.decodeIfPresent([SyncedPlaylist].self, forKey: .playlists) ?? []
        podcastFeeds = try c.decodeIfPresent([SyncedPodcastFeed].self, forKey: .podcastFeeds) ?? []
        albumEditorial = try c.decodeIfPresent([SyncedAlbumEditorial].self, forKey: .albumEditorial) ?? []
        artistEditorial = try c.decodeIfPresent([SyncedArtistEditorial].self, forKey: .artistEditorial) ?? []
    }
}

// MARK: - Wire Models (1:1 Compatible with macOS WirelessSyncServer & My Echo Server)

struct SyncedTrack: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var title: String
    var artist: String
    var albumArtist: String
    var album: String
    var trackNumber: Int?
    var discNumber: Int?
    var year: Int?
    var genre: String?
    var artistNationality: String?
    var audience: [String]?
    var duration: TimeInterval
    var format: String
    var fileExtension: String
    var sampleRate: Int?
    var bitDepth: Int?
    var bitrate: Int?
    var fileSize: Int64
    var modifiedAt: Date
    var artworkHash: String?

    init(
        id: String,
        title: String,
        artist: String,
        albumArtist: String,
        album: String,
        trackNumber: Int? = nil,
        discNumber: Int? = nil,
        year: Int? = nil,
        genre: String? = nil,
        artistNationality: String? = nil,
        audience: [String]? = nil,
        duration: TimeInterval,
        format: String,
        fileExtension: String,
        sampleRate: Int? = nil,
        bitDepth: Int? = nil,
        bitrate: Int? = nil,
        fileSize: Int64,
        modifiedAt: Date,
        artworkHash: String? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.albumArtist = albumArtist
        self.album = album
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.year = year
        self.genre = genre
        self.artistNationality = artistNationality
        self.audience = audience
        self.duration = duration
        self.format = format
        self.fileExtension = fileExtension
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
        self.bitrate = bitrate
        self.fileSize = fileSize
        self.modifiedAt = modifiedAt
        self.artworkHash = artworkHash
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        artist = try c.decodeIfPresent(String.self, forKey: .artist) ?? ""
        albumArtist = try c.decodeIfPresent(String.self, forKey: .albumArtist) ?? ""
        album = try c.decodeIfPresent(String.self, forKey: .album) ?? ""
        trackNumber = try c.decodeIfPresent(Int.self, forKey: .trackNumber)
        discNumber = try c.decodeIfPresent(Int.self, forKey: .discNumber)
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        genre = try c.decodeIfPresent(String.self, forKey: .genre)
        artistNationality = try c.decodeIfPresent(String.self, forKey: .artistNationality)
        audience = try c.decodeIfPresent([String].self, forKey: .audience)
        duration = try c.decodeIfPresent(TimeInterval.self, forKey: .duration) ?? 0
        format = try c.decodeIfPresent(String.self, forKey: .format) ?? "flac"
        let rawExt = try c.decodeIfPresent(String.self, forKey: .fileExtension) ?? ""
        fileExtension = rawExt.isEmpty ? format.lowercased() : rawExt
        sampleRate = try c.decodeIfPresent(Int.self, forKey: .sampleRate)
        bitDepth = try c.decodeIfPresent(Int.self, forKey: .bitDepth)
        bitrate = try c.decodeIfPresent(Int.self, forKey: .bitrate)
        fileSize = try c.decodeIfPresent(Int64.self, forKey: .fileSize) ?? 0
        modifiedAt = try c.decodeIfPresent(Date.self, forKey: .modifiedAt) ?? Date()
        artworkHash = try c.decodeIfPresent(String.self, forKey: .artworkHash)
    }

    var effectiveArtist: String {
        let aa = albumArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        if !aa.isEmpty { return aa }
        let a = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        return a.isEmpty ? "Unknown Artist" : a
    }

    var effectiveAlbum: String {
        let a = album.trimmingCharacters(in: .whitespacesAndNewlines)
        return a.isEmpty ? "Unknown Album" : a
    }

    /// Always group as one album instance per album title (never split by artist).
    var albumKey: String {
        effectiveAlbum.lowercased()
    }

    var formatPrimaryLabel: String {
        format.uppercased()
    }

    var formatDetailLabel: String? {
        if let bitDepth, let sampleRate, sampleRate > 0 {
            let khz = Double(sampleRate) / 1000.0
            let khzStr = khz.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(khz))" : String(format: "%.1f", khz)
            return "\(bitDepth)b/\(khzStr)kHz"
        }
        if let bitrate, bitrate > 0 {
            return "\(bitrate)k"
        }
        return nil
    }

    var isHiRes: Bool {
        (bitDepth ?? 0) >= 24 || (sampleRate ?? 0) >= 88_200
    }

    var isLossless: Bool {
        ["flac", "alac", "wav", "aiff"].contains(format.lowercased())
    }
}

struct SyncedPlaylist: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var name: String
    var description: String
    var trackIDs: [String]

    init(id: String, name: String, description: String = "", trackIDs: [String] = []) {
        self.id = id
        self.name = name
        self.description = description
        self.trackIDs = trackIDs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        trackIDs = try c.decodeIfPresent([String].self, forKey: .trackIDs) ?? []
    }
}

struct SyncedPodcastFeed: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var title: String
    var author: String
    var description: String
    var feedURL: String
    var artworkURL: String?
    var artworkHash: String?
    var episodesToKeep: Int
    var isSelectedForAutoSync: Bool

    init(
        id: String,
        title: String,
        author: String = "",
        description: String = "",
        feedURL: String,
        artworkURL: String? = nil,
        artworkHash: String? = nil,
        episodesToKeep: Int = 3,
        isSelectedForAutoSync: Bool = true
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.description = description
        self.feedURL = feedURL
        self.artworkURL = artworkURL
        self.artworkHash = artworkHash
        self.episodesToKeep = episodesToKeep
        self.isSelectedForAutoSync = isSelectedForAutoSync
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        feedURL = try c.decodeIfPresent(String.self, forKey: .feedURL) ?? ""
        artworkURL = try c.decodeIfPresent(String.self, forKey: .artworkURL)
        artworkHash = try c.decodeIfPresent(String.self, forKey: .artworkHash)
        episodesToKeep = try c.decodeIfPresent(Int.self, forKey: .episodesToKeep) ?? 3
        isSelectedForAutoSync = try c.decodeIfPresent(Bool.self, forKey: .isSelectedForAutoSync) ?? false
    }
}

struct SyncedEpisode: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var showID: String
    var showTitle: String
    var title: String
    var summary: String
    var publishedAt: Date?
    var duration: TimeInterval
    var fileSize: Int64
    var artworkHash: String?
    var fileExtension: String
    var guid: String?
    var audioURL: String?
}

enum PodcastEpisodeDownloadOrigin: String, Codable, Hashable, Sendable {
    case none
    case syncedFromMac
    case downloadedOnDevice
}

struct iOSPodcastEpisode: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var showID: String
    var showTitle: String
    var title: String
    var summary: String
    var publishedAt: Date?
    var duration: TimeInterval
    var fileSize: Int64
    var artworkHash: String?
    var fileExtension: String
    var guid: String
    var audioURL: String
    var downloadOrigin: PodcastEpisodeDownloadOrigin

    var localFileName: String {
        let ext = fileExtension.isEmpty ? "mp3" : fileExtension
        return "\(id).\(ext)"
    }
}

struct iOSPodcastShow: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var title: String
    var author: String
    var description: String
    var feedURL: String
    var artworkURL: String?
    var artworkHash: String?
    var episodesToKeep: Int
    var isSelectedForAutoSync: Bool
    var lastRefreshedAt: Date?
    var episodes: [iOSPodcastEpisode]
}

struct SyncedAlbumEditorial: Identifiable, Codable, Hashable, Sendable {
    var albumKey: String
    var releaseDate: String?
    var label: String?
    var genres: [String]
    var albumFans: Int?
    var artistFans: Int?
    var artistAlbumCount: Int?
    var albumSummary: String?
    var artistSummary: String?
    var artistImageURL: String?
    var artistNationality: String?
    var audience: [String]?
    var fetchedAt: Date

    var id: String { albumKey }

    init(
        albumKey: String,
        releaseDate: String? = nil,
        label: String? = nil,
        genres: [String] = [],
        albumFans: Int? = nil,
        artistFans: Int? = nil,
        artistAlbumCount: Int? = nil,
        albumSummary: String? = nil,
        artistSummary: String? = nil,
        artistImageURL: String? = nil,
        artistNationality: String? = nil,
        audience: [String]? = nil,
        fetchedAt: Date = Date()
    ) {
        self.albumKey = albumKey
        self.releaseDate = releaseDate
        self.label = label
        self.genres = genres
        self.albumFans = albumFans
        self.artistFans = artistFans
        self.artistAlbumCount = artistAlbumCount
        self.albumSummary = albumSummary
        self.artistSummary = artistSummary
        self.artistImageURL = artistImageURL
        self.artistNationality = artistNationality
        self.audience = audience
        self.fetchedAt = fetchedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        albumKey = try c.decode(String.self, forKey: .albumKey)
        releaseDate = try c.decodeIfPresent(String.self, forKey: .releaseDate)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        genres = try c.decodeIfPresent([String].self, forKey: .genres) ?? []
        albumFans = try c.decodeIfPresent(Int.self, forKey: .albumFans)
        artistFans = try c.decodeIfPresent(Int.self, forKey: .artistFans)
        artistAlbumCount = try c.decodeIfPresent(Int.self, forKey: .artistAlbumCount)
        albumSummary = try c.decodeIfPresent(String.self, forKey: .albumSummary)
        artistSummary = try c.decodeIfPresent(String.self, forKey: .artistSummary)
        artistImageURL = try c.decodeIfPresent(String.self, forKey: .artistImageURL)
        artistNationality = try c.decodeIfPresent(String.self, forKey: .artistNationality)
        audience = try c.decodeIfPresent([String].self, forKey: .audience)
        fetchedAt = try c.decodeIfPresent(Date.self, forKey: .fetchedAt) ?? Date()
    }

    var hasDisplayableContent: Bool {
        albumSummary != nil || artistSummary != nil || label != nil || releaseDate != nil || !genres.isEmpty || albumFans != nil || artistFans != nil || artistNationality != nil || !(audience ?? []).isEmpty
    }
}

struct SyncedArtistEditorial: Identifiable, Codable, Hashable, Sendable {
    var artistKey: String
    var summary: String?
    var fans: Int?
    var albumCount: Int?
    var imageURL: String?
    var artistNationality: String?
    var audience: [String]?
    var fetchedAt: Date

    var id: String { artistKey }

    init(
        artistKey: String,
        summary: String? = nil,
        fans: Int? = nil,
        albumCount: Int? = nil,
        imageURL: String? = nil,
        artistNationality: String? = nil,
        audience: [String]? = nil,
        fetchedAt: Date = Date()
    ) {
        self.artistKey = artistKey
        self.summary = summary
        self.fans = fans
        self.albumCount = albumCount
        self.imageURL = imageURL
        self.artistNationality = artistNationality
        self.audience = audience
        self.fetchedAt = fetchedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        artistKey = try c.decode(String.self, forKey: .artistKey)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        fans = try c.decodeIfPresent(Int.self, forKey: .fans)
        albumCount = try c.decodeIfPresent(Int.self, forKey: .albumCount)
        imageURL = try c.decodeIfPresent(String.self, forKey: .imageURL)
        artistNationality = try c.decodeIfPresent(String.self, forKey: .artistNationality)
        audience = try c.decodeIfPresent([String].self, forKey: .audience)
        fetchedAt = try c.decodeIfPresent(Date.self, forKey: .fetchedAt) ?? Date()
    }

    var hasDisplayableContent: Bool {
        summary != nil || fans != nil || albumCount != nil || artistNationality != nil || !(audience ?? []).isEmpty
    }
}

struct SyncManifestPayload: Codable, Sendable {
    var deviceID: String
    var deviceName: String
    var serverName: String
    var manifestVersion: String
    var syncMode: String
    var generatedAt: Date
    var tracks: [SyncedTrack]
    var playlists: [SyncedPlaylist]
    var episodes: [SyncedEpisode]
    var podcastFeeds: [SyncedPodcastFeed]
    var albumEditorial: [SyncedAlbumEditorial]
    var artistEditorial: [SyncedArtistEditorial]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = try c.decode(String.self, forKey: .deviceID)
        deviceName = try c.decode(String.self, forKey: .deviceName)
        serverName = try c.decode(String.self, forKey: .serverName)
        manifestVersion = try c.decode(String.self, forKey: .manifestVersion)
        syncMode = try c.decode(String.self, forKey: .syncMode)
        generatedAt = try c.decode(Date.self, forKey: .generatedAt)
        tracks = try c.decodeIfPresent([SyncedTrack].self, forKey: .tracks) ?? []
        playlists = try c.decodeIfPresent([SyncedPlaylist].self, forKey: .playlists) ?? []
        episodes = try c.decodeIfPresent([SyncedEpisode].self, forKey: .episodes) ?? []
        podcastFeeds = try c.decodeIfPresent([SyncedPodcastFeed].self, forKey: .podcastFeeds) ?? []
        albumEditorial = try c.decodeIfPresent([SyncedAlbumEditorial].self, forKey: .albumEditorial) ?? []
        artistEditorial = try c.decodeIfPresent([SyncedArtistEditorial].self, forKey: .artistEditorial) ?? []
    }
}

struct SyncPingPayload: Codable, Sendable {
    var app: String
    var serverName: String
    var deviceID: String
    var deviceName: String
    var manifestVersion: String
    var syncMode: String
    var trackCount: Int
    var playlistCount: Int
    var episodeCount: Int
    var totalBytes: Int64
}

struct SyncReportPayload: Codable, Sendable {
    var deviceID: String
    var clientName: String?
    var syncedTrackIDs: [String]
    var syncedEpisodeIDs: [String]
    var completedAt: Date?
}

struct SyncedAlbumGroup: Identifiable, Hashable {
    var id: String
    var title: String
    var artist: String
    var year: Int?
    var artworkHash: String?
    var tracks: [SyncedTrack]

    /// Resolves display artist strictly from track artists (albumArtist is advisory only):
    /// - Shows `"Various Artists"` if more than half of tracks have different artists.
    /// - Otherwise shows only the single artist appearing on at least half of the tracks.
    static func resolveDisplayArtist(for tracks: [SyncedTrack]) -> String {
        let total = tracks.count
        guard total > 0 else { return "Unknown Artist" }

        func isVarious(_ s: String) -> Bool {
            s == "various artists" || s == "various" || s == "va" || s == "v.a."
        }

        // Advisory albumArtist preference (used only as fallback or to break an exact 50/50 tie)
        var advisoryCounts: [String: (name: String, count: Int)] = [:]
        for t in tracks {
            let raw = t.albumArtist.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { continue }
            let k = raw.lowercased()
            guard !isVarious(k) else { continue }
            if let existing = advisoryCounts[k] {
                advisoryCounts[k] = (existing.name, existing.count + 1)
            } else {
                advisoryCounts[k] = (raw, 1)
            }
        }
        let advisoryBestKey = advisoryCounts.values.max(by: { $0.count < $1.count })?.name.lowercased()

        func pickWinner(from qualifying: [(name: String, count: Int)]) -> String? {
            guard let top = qualifying.first else { return nil }
            let tied = qualifying.filter { $0.count == top.count }
            if tied.count == 1 { return top.name }
            if let advisoryBestKey, let match = tied.first(where: { $0.name.lowercased() == advisoryBestKey }) {
                return match.name
            }
            return nil
        }

        // Step 1: Exact per-track artist counts
        var exactCounts: [String: (name: String, count: Int)] = [:]
        for t in tracks {
            let raw = t.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            let effective = raw.isEmpty ? t.albumArtist.trimmingCharacters(in: .whitespacesAndNewlines) : raw
            guard !effective.isEmpty else { continue }
            let k = effective.lowercased()
            if let existing = exactCounts[k] {
                exactCounts[k] = (existing.name, existing.count + 1)
            } else {
                exactCounts[k] = (effective, 1)
            }
        }
        if exactCounts.isEmpty { return "Unknown Artist" }

        let exactQualifying = exactCounts.values
            .filter { $0.count * 2 >= total }
            .sorted { $0.count > $1.count }
        if let winner = pickWinner(from: exactQualifying) {
            return isVarious(winner.lowercased()) ? "Various Artists" : winner
        }

        // Step 2: Split multi-artist credits ("Main Artist feat. Guest", "A, B", "A; B")
        let pattern = #"(?i)(\s*;\s*|\s*,\s+|\s+(?:feat\.?|ft\.?|featuring|with|vs\.?|x)\s+|\s+\/\s+|\s+\+\s+(?!the\b)|\s+&\s+(?!the\b))"#
        let regex = try? NSRegularExpression(pattern: pattern, options: [])
        var splitCounts: [String: (name: String, count: Int)] = [:]
        for t in tracks {
            let raw = t.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            let effective = raw.isEmpty ? t.albumArtist.trimmingCharacters(in: .whitespacesAndNewlines) : raw
            guard !effective.isEmpty else { continue }
            var names: [String] = [effective]
            if let regex {
                let ns = effective as NSString
                let matches = regex.matches(in: effective, options: [], range: NSRange(location: 0, length: ns.length))
                if !matches.isEmpty {
                    var parts: [String] = []
                    var cursor = 0
                    for m in matches {
                        let s = ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if !s.isEmpty { parts.append(s) }
                        cursor = m.range.location + m.range.length
                    }
                    let tail = ns.substring(from: cursor).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !tail.isEmpty { parts.append(tail) }
                    if !parts.isEmpty { names = parts }
                }
            }
            var seenOnTrack: Set<String> = []
            for n in names {
                let k = n.lowercased()
                guard !isVarious(k) else { continue }
                if seenOnTrack.insert(k).inserted {
                    if let existing = splitCounts[k] {
                        splitCounts[k] = (existing.name, existing.count + 1)
                    } else {
                        splitCounts[k] = (n, 1)
                    }
                }
            }
        }

        let splitQualifying = splitCounts.values
            .filter { $0.count * 2 >= total }
            .sorted { $0.count > $1.count }
        if let winner = pickWinner(from: splitQualifying) {
            return winner
        }

        return "Various Artists"
    }
}

// MARK: - Unified Playable Queue Item (Offline Local File, Echo Server Stream, OR Navidrome Stream)

struct PlayableItem: Identifiable, Hashable, Sendable {
    enum SourceKind: Hashable, Sendable {
        case localFile(URL)
        case echoServerStream(trackID: String, url: URL)
        case navidromeStream(songID: String, url: URL)
        case podcastStream(URL)
    }

    var id: String
    var title: String
    var artist: String
    var album: String
    var duration: TimeInterval
    var formatPrimary: String
    var formatDetail: String?
    var isHiRes: Bool
    var isLossless: Bool
    var localArtworkURL: URL?
    var remoteArtworkURL: URL?
    var source: SourceKind

    var isStreaming: Bool {
        switch source {
        case .localFile: return false
        case .echoServerStream, .navidromeStream, .podcastStream: return true
        }
    }
}

// MARK: - Navidrome (Subsonic) Models

enum NavidromeStreamQuality: String, Codable, CaseIterable, Identifiable, Sendable {
    case original = "raw"
    case high320 = "320"
    case medium192 = "192"
    case saver128 = "128"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .original: return "Original Lossless (FLAC / Raw)"
        case .high320: return "High · 320 kbps"
        case .medium192: return "Balanced · 192 kbps"
        case .saver128: return "Data Saver · 128 kbps"
        }
    }

    var maxBitRateParam: String? {
        self == .original ? nil : rawValue
    }
}

struct NavidromeServerAddress: Identifiable, Codable, Hashable, Sendable {
    var id: UUID = UUID()
    var label: String
    var url: String
}

struct NavidromeConfig: Codable, Hashable, Sendable {
    var isEnabled: Bool = false
    var serverURL: String = ""     // Active URL (e.g. http://192.168.0.x:4533 or http://100.92.217.88:4533)
    var savedAddresses: [NavidromeServerAddress] = []
    var username: String = ""
    var password: String = ""
    var streamQuality: NavidromeStreamQuality = .original

    init(
        isEnabled: Bool = false,
        serverURL: String = "",
        savedAddresses: [NavidromeServerAddress] = [],
        username: String = "",
        password: String = "",
        streamQuality: NavidromeStreamQuality = .original
    ) {
        self.isEnabled = isEnabled
        self.serverURL = serverURL
        self.savedAddresses = savedAddresses
        self.username = username
        self.password = password
        self.streamQuality = streamQuality
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        serverURL = try c.decodeIfPresent(String.self, forKey: .serverURL) ?? ""
        savedAddresses = try c.decodeIfPresent([NavidromeServerAddress].self, forKey: .savedAddresses) ?? []
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        password = try c.decodeIfPresent(String.self, forKey: .password) ?? ""
        streamQuality = try c.decodeIfPresent(NavidromeStreamQuality.self, forKey: .streamQuality) ?? .original
    }

    var isConfigured: Bool {
        !serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
    }
}

struct NavidromeAlbum: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var artist: String
    var artistId: String?
    var coverArt: String?
    var songCount: Int
    var year: Int?
    var duration: Int
}

struct NavidromeArtist: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var albumCount: Int
    var coverArt: String?
}

struct NavidromeSong: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var artist: String
    var album: String
    var albumId: String?
    var track: Int?
    var year: Int?
    var duration: Int
    var bitRate: Int?
    var suffix: String?
    var coverArt: String?
    var size: Int64?
}

struct NavidromePlaylist: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var songCount: Int
    var duration: Int
    var coverArt: String?
}

// MARK: - Navidrome Offline Cached Track (Downloaded directly on iPhone/iPad)

struct NavidromeOfflineTrack: Identifiable, Codable, Hashable, Sendable {
    var id: String // Navidrome song ID
    var title: String
    var artist: String
    var album: String
    var trackNumber: Int?
    var year: Int?
    var duration: TimeInterval
    var format: String
    var bitrate: Int?
    var fileExtension: String
    var fileSize: Int64
    var coverArtID: String?
    var downloadedAt: Date

    var localFileName: String { "\(id).\(fileExtension)" }

    func asSyncedTrack() -> SyncedTrack {
        SyncedTrack(
            id: "ndoff-\(id)",
            title: title,
            artist: artist,
            albumArtist: artist,
            album: album,
            trackNumber: trackNumber,
            discNumber: nil,
            year: year,
            genre: nil,
            duration: duration,
            format: format,
            fileExtension: fileExtension,
            sampleRate: nil,
            bitDepth: nil,
            bitrate: bitrate,
            fileSize: fileSize,
            modifiedAt: downloadedAt,
            artworkHash: coverArtID.map { "ndart-\($0)" }
        )
    }
}

// MARK: - Mac Remote Library Search & Sync Toggle Models

struct MacLibrarySearchAlbum: Identifiable, Codable, Hashable, Sendable {
    var id: String { albumKey }
    var albumKey: String
    var title: String
    var artist: String
    var year: Int?
    var trackCount: Int
    var artworkHash: String?
    var isSelectedForSync: Bool
}

struct MacLibrarySearchTrack: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var title: String
    var artist: String
    var album: String
    var albumKey: String
    var duration: TimeInterval
    var format: String
    var sampleRate: Int?
    var bitDepth: Int?
    var bitrate: Int?
    var artworkHash: String?
    var isSelectedForSync: Bool

    var formatPrimaryLabel: String { format.uppercased() }
    var formatDetailLabel: String? {
        if let bitDepth, let sampleRate, sampleRate > 0 {
            let khz = Double(sampleRate) / 1000.0
            let khzStr = khz.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(khz))" : String(format: "%.1f", khz)
            return "\(bitDepth)b/\(khzStr)kHz"
        }
        return bitrate.map { "\($0)k" }
    }
    var isHiRes: Bool { (bitDepth ?? 0) >= 24 || (sampleRate ?? 0) >= 88_200 }
    var isLossless: Bool { ["flac", "alac", "wav", "aiff"].contains(format.lowercased()) }
}

struct MacLibrarySearchResponse: Codable, Sendable {
    var query: String
    var albums: [MacLibrarySearchAlbum]
    var tracks: [MacLibrarySearchTrack]
}

struct MacRemoteSyncSelectRequest: Codable, Sendable {
    var deviceID: String?
    var trackID: String?
    var albumKey: String?
    var selected: Bool
}

struct MacRemoteSyncSelectResponse: Codable, Sendable {
    var ok: Bool
    var manifestVersion: String
    var message: String
}

// MARK: - Online Podcast Directory Search & Sync-Back to Mac Models

enum iOSPodcastDirectory: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case apple = "Apple"
    case gpodder = "gPodder"
    case curated = "Featured"
    var id: String { rawValue }
}

enum iOSPodcastCategory: String, CaseIterable, Identifiable, Sendable {
    case featured = "Featured"
    case topCharts = "Top Charts"
    case news = "News"
    case technology = "Technology"
    case business = "Business"
    case musicAudio = "Music & Hi-Fi"
    case science = "Science"
    case history = "History"
    case comedy = "Comedy"
    case trueCrime = "True Crime"
    case societyCulture = "Society"
    case sports = "Sports"
    case healthFitness = "Health"
    case arts = "Arts"
    case tvFilm = "TV & Film"
    case education = "Education"
    case fiction = "Fiction"
    case nordic = "Nordic / NO"

    var id: String { rawValue }

    var appleGenreID: Int? {
        switch self {
        case .featured, .topCharts, .nordic: return nil
        case .news: return 1489
        case .technology: return 1318
        case .business: return 1321
        case .musicAudio: return 1310
        case .science: return 1533
        case .history: return 1487
        case .comedy: return 1303
        case .trueCrime: return 1488
        case .societyCulture: return 1324
        case .sports: return 1545
        case .healthFitness: return 1512
        case .arts: return 1301
        case .tvFilm: return 1309
        case .education: return 1304
        case .fiction: return 1483
        }
    }

    var gpodderTag: String? {
        switch self {
        case .featured, .topCharts, .nordic: return nil
        case .news: return "news"
        case .technology: return "technology"
        case .business: return "business"
        case .musicAudio: return "music"
        case .science: return "science"
        case .history: return "history"
        case .comedy: return "comedy"
        case .trueCrime: return "true-crime"
        case .societyCulture: return "society"
        case .sports: return "sports"
        case .healthFitness: return "health"
        case .arts: return "arts"
        case .tvFilm: return "tv-film"
        case .education: return "education"
        case .fiction: return "fiction"
        }
    }

    var countryCode: String {
        self == .nordic ? "NO" : "US"
    }

    var defaultBrowseTerm: String {
        switch self {
        case .featured, .topCharts: return "podcast"
        case .news: return "news"
        case .technology: return "technology"
        case .business: return "business"
        case .musicAudio: return "music"
        case .science: return "science"
        case .history: return "history"
        case .comedy: return "comedy"
        case .trueCrime: return "crime"
        case .societyCulture: return "culture"
        case .sports: return "sports"
        case .healthFitness: return "health"
        case .arts: return "arts"
        case .tvFilm: return "film"
        case .education: return "education"
        case .fiction: return "fiction"
        case .nordic: return "podkast"
        }
    }

    static func matchingGenre(for query: String) -> iOSPodcastCategory? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return nil }
        let aliases: [(iOSPodcastCategory, [String])] = [
            (.news, ["news", "nyheter", "politics", "politikk"]),
            (.technology, ["tech", "technology", "teknologi", "software", "ai"]),
            (.business, ["business", "finance", "finans", "økonomi", "investing"]),
            (.musicAudio, ["music", "musikk", "hi-fi", "hifi", "audiophile", "audio"]),
            (.science, ["science", "vitenskap", "physics", "space"]),
            (.history, ["history", "historie", "documentary", "dokumentar"]),
            (.comedy, ["comedy", "humor", "funny"]),
            (.trueCrime, ["true crime", "crime", "krim", "mystery"]),
            (.societyCulture, ["society", "culture", "kultur", "samfunn"]),
            (.sports, ["sports", "sport", "football", "fotball", "soccer", "f1"]),
            (.healthFitness, ["health", "fitness", "helse", "trening"]),
            (.arts, ["arts", "art", "kunst", "design", "books"]),
            (.tvFilm, ["tv", "film", "movies", "cinema"]),
            (.education, ["education", "learning", "utdanning"]),
            (.fiction, ["fiction", "storytelling", "sci-fi"]),
            (.nordic, ["nordic", "norway", "norwegian", "norsk", "norge", "nrk", "podkast"])
        ]
        for (cat, words) in aliases {
            if cat.rawValue.lowercased() == q || words.contains(q) {
                return cat
            }
        }
        return nil
    }
}

struct iOSPodcastSearchResult: Identifiable, Codable, Hashable, Sendable {
    var id: String { feedURL }
    var title: String
    var author: String
    var feedURL: String
    var artworkURL: String?
    var genre: String?
    var episodeCount: Int?
    var directorySource: String
}

struct PendingMacPodcastSubscription: Codable, Hashable, Sendable {
    var feedURL: String
    var fallbackArtworkURL: String?
}

struct MacPodcastSubscribeRequest: Codable, Sendable {
    var feedURL: String
    var fallbackArtworkURL: String?
    var selectForSync: Bool
}

struct MacPodcastSubscribeResponse: Codable, Sendable {
    var ok: Bool
    var showID: String?
    var title: String?
    var manifestVersion: String
    var message: String
}

enum iOSFormatters {
    static func duration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite && seconds > 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, count), countStyle: .file)
    }
}
