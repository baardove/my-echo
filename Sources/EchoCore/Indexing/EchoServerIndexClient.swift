import Foundation
import CryptoKit
import Compression
import Darwin

// MARK: - Auto-Detection & Share `.myecho` Models

public struct ShareDotMyEchoBeacon: Codable, Hashable, Sendable {
    public var serverName: String
    public var serverKind: String?
    public var libraryId: String
    public var libraryName: String
    public var lanURL: String
    public var partyURL: String?
    public var apiPort: Int?
    public var partyPort: Int?
}

public struct DetectedEchoServerForSource: Hashable, Sendable {
    public var sourceID: UUID
    public var serverName: String
    public var baseURL: String
    public var libraryID: String
    public var hasDotMyEchoIndex: Bool
    public var dotMyEchoRevision: Int?
    public var dotMyEchoTrackCount: Int?
    public var detectionMethod: String // ".myecho" or "smb-probe"
}

// MARK: - Echo Server V2 Wire Models (Partitioned Compressed Shards + Delta Sync + Shared State)

public struct EchoServerInfo: Codable, Sendable {
    public var app: String
    public var serverKind: String?
    public var serverName: String
    public var trackCount: Int
    public var playlistCount: Int
    public var totalBytes: Int64
    public var capabilities: [String]?
    public var partyPort: Int?
    public var partyHTTPSPort: Int?
    public var advertiseHost: String?
}

public struct EchoServerLibraryMeta: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var rootPath: String
    public var shardCount: Int
    public var currentRevision: Int
    public var minDeltaRevision: Int
    public var trackCount: Int
    public var totalBytes: Int64
    public var lastScannedAt: Date?
}

public struct EchoServerLibrariesResponse: Codable, Sendable {
    public var serverName: String
    public var libraries: [EchoServerLibraryMeta]
}

public struct EchoServerShardMeta: Codable, Hashable, Sendable {
    public var libraryId: String
    public var shardId: Int
    public var sha256: String
    public var trackCount: Int
    public var compressedBytes: Int64
    public var uncompressedBytes: Int64
    public var updatedAtRevision: Int
}

public struct EchoServerIndexManifest: Codable, Sendable {
    public var serverName: String
    public var libraryId: String
    public var libraryName: String
    public var revision: Int
    public var minDeltaRevision: Int?
    public var shardCount: Int
    public var trackCount: Int
    public var totalAudioBytes: Int64
    public var compressedBytes: Int64
    public var uncompressedBytes: Int64
    public var lastScannedAt: Date?
    public var compression: String
    public var shards: [EchoServerShardMeta]
    public var editorialSha256: String?
    public var editorialCompressedBytes: Int64?
    public var editorialAlbumCount: Int?
    public var editorialArtistCount: Int?
}

public struct EchoServerEditorialBundle: Codable, Sendable {
    public var generatedAt: Date?
    public var albumEditorial: [AlbumEditorialInfo]
    public var artistEditorial: [ArtistEditorialInfo]
}

public struct EchoServerTrackRecord: Codable, Sendable {
    public var trackKey: String
    public var legacyId: String?
    public var libraryId: String
    public var relativePath: String
    public var fileName: String
    public var fileSize: Int64
    public var modifiedAt: Date
    public var addedAt: Date?
    public var format: String
    public var fileExtension: String
    public var title: String
    public var artist: String
    public var albumArtist: String
    public var album: String
    public var trackNumber: Int?
    public var discNumber: Int?
    public var year: Int?
    public var genre: String?
    public var artistNationality: String?
    public var audience: [String]?
    public var duration: TimeInterval
    public var sampleRate: Int?
    public var bitDepth: Int?
    public var bitrate: Int?
    public var artworkHash: String?
    public var hasEmbeddedArtwork: Bool
    public var lyricsRelativePath: String?
    public var shardId: Int

    /// Computes the exact Echo Server `trackKey` (`sha256(libraryID + ":" + NFC(relativePath))[:16]`).
    public static func canonicalTrackKey(libraryID: String, relativePath: String) -> String {
        let cleanRel = relativePath.hasPrefix("/") ? String(relativePath.dropFirst()) : relativePath
        let nfcRel = cleanRel.precomposedStringWithCanonicalMapping
        let digest = SHA256.hash(data: Data("\(libraryID):\(nfcRel)".utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Reconstructs a macOS `Track` with deterministic legacy `Track.id = stableTrackID(forPath: localPath)`
    /// so all existing playlists, 1–5 star ratings, and FiiO/SD card sync manifests stay 100% intact.
    public func toLocalTrack(sourceID: UUID, localMountRoot: String) -> Track {
        let trimmedRoot = localMountRoot.hasSuffix("/") ? String(localMountRoot.dropLast()) : localMountRoot
        let cleanRel = relativePath.hasPrefix("/") ? String(relativePath.dropFirst()) : relativePath
        let fullPath = trimmedRoot.isEmpty ? cleanRel : "\(trimmedRoot)/\(cleanRel)"
        let fullLyricsPath: String? = lyricsRelativePath.map { rel in
            let r = rel.hasPrefix("/") ? String(rel.dropFirst()) : rel
            return trimmedRoot.isEmpty ? r : "\(trimmedRoot)/\(r)"
        }
        let localID = AudioMetadataReader.stableTrackID(forPath: fullPath)
        let audioFmt = AudioFormat(rawValue: format.lowercased()) ?? AudioFormat(fileExtension: fileExtension)
        let effectiveRemoteID = (legacyId?.isEmpty == false) ? legacyId! : trackKey
        return Track(
            id: localID,
            sourceID: sourceID,
            filePath: fullPath,
            fileName: fileName,
            fileSize: fileSize,
            modifiedAt: modifiedAt,
            addedAt: addedAt,
            format: audioFmt,
            title: title,
            artist: artist,
            albumArtist: albumArtist,
            album: album,
            trackNumber: trackNumber,
            discNumber: discNumber,
            year: year,
            genre: genre,
            artistNationality: artistNationality,
            audience: audience,
            duration: duration,
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            bitrate: bitrate,
            artworkHash: artworkHash,
            hasEmbeddedArtwork: hasEmbeddedArtwork,
            lyricsPath: fullLyricsPath,
            isAvailable: true,
            remoteTrackKey: trackKey,
            remoteEffectiveID: effectiveRemoteID
        )
    }
}

public struct EchoServerDeltaResponse: Codable, Sendable {
    public var libraryId: String
    public var fromRevision: Int
    public var toRevision: Int
    public var requiresShardSync: Bool
    public var reason: String?
    public var upserted: [EchoServerTrackRecord]?
    public var removedTrackKeys: [String]?
    public var removedRelativePaths: [String]?
}

public struct EchoServerSyncOutcome: Sendable {
    public var sourceID: UUID
    public var tracks: [Track]
    public var newRevision: Int
    public var shardChecksums: [String: String]
    public var addedCount: Int
    public var updatedCount: Int
    public var removedCount: Int
    public var downloadedShards: Int
    public var usedDelta: Bool
    public var artworkPrefetched: Int
    public var albumEditorial: [AlbumEditorialInfo] = []
    public var artistEditorial: [ArtistEditorialInfo] = []
}

// MARK: - Shared Library State Sync Payloads

public struct EchoServerSharedPlaylist: Codable, Sendable {
    public var id: String
    public var name: String
    public var description: String
    public var trackIDs: [String]
    public var missingTracks: [MissingPlaylistTrack]?
    public var spotifyPlaylistID: String?
    public var spotifySourceURL: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var deleted: Bool?

    public init(
        id: String,
        name: String,
        description: String = "",
        trackIDs: [String] = [],
        missingTracks: [MissingPlaylistTrack]? = nil,
        spotifyPlaylistID: String? = nil,
        spotifySourceURL: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        deleted: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.trackIDs = trackIDs
        self.missingTracks = missingTracks
        self.spotifyPlaylistID = spotifyPlaylistID
        self.spotifySourceURL = spotifySourceURL
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deleted = deleted
    }

    public init(from pl: Playlist, deleted: Bool = false, updatedAt: Date? = nil) {
        self.id = pl.id.uuidString
        self.name = pl.name
        self.description = pl.description
        self.trackIDs = deleted ? [] : pl.trackIDs
        self.missingTracks = (deleted || pl.missingTracks.isEmpty) ? nil : pl.missingTracks
        self.spotifyPlaylistID = deleted ? nil : pl.spotifyPlaylistID
        self.spotifySourceURL = deleted ? nil : pl.spotifySourceURL
        self.createdAt = pl.createdAt
        self.updatedAt = updatedAt ?? pl.updatedAt
        self.deleted = deleted ? true : nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, description, trackIDs, missingTracks, spotifyPlaylistID, spotifySourceURL
        case createdAt, updatedAt, deleted
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        trackIDs = try c.decodeIfPresent([String].self, forKey: .trackIDs) ?? []
        missingTracks = try c.decodeIfPresent([MissingPlaylistTrack].self, forKey: .missingTracks)
        let spID = try c.decodeIfPresent(String.self, forKey: .spotifyPlaylistID)
        spotifyPlaylistID = (spID?.isEmpty == false) ? spID : nil
        let spURL = try c.decodeIfPresent(String.self, forKey: .spotifySourceURL)
        spotifySourceURL = (spURL?.isEmpty == false) ? spURL : nil
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted)
    }
}

public struct EchoServerPlaylistMergeResult: Sendable {
    public var playlists: [Playlist]
    public var savedPlaylists: [Playlist]
    public var deletedPlaylistIDs: [UUID]
    public var remainingTombstones: [String: Date]
    public var tombstonesChanged: Bool

    public var didChange: Bool {
        !savedPlaylists.isEmpty || !deletedPlaylistIDs.isEmpty
    }
}

/// Deterministic last-write-wins bidirectional playlist merger between macOS local SQLite and Echo Server.
/// Preserves local-only Spotify missing-track placeholders & metadata when playable tracks haven't diverged,
/// and honors deletion tombstones using whole-second Unix timestamps matching Echo Server's SQLite schema.
public enum EchoServerPlaylistMerger {
    private static let tombstoneRetentionSeconds: TimeInterval = 90 * 24 * 60 * 60

    public static func outgoingPayload(
        syncablePlaylists: [Playlist],
        localTombstones: [String: Date]
    ) -> [EchoServerSharedPlaylist] {
        var out = syncablePlaylists.map { EchoServerSharedPlaylist(from: $0) }
        let liveIDs = Set(syncablePlaylists.map { $0.id.uuidString.uppercased() })
        for (rawID, deletedAt) in localTombstones {
            let normalized = UUID(uuidString: rawID)?.uuidString ?? rawID
            if liveIDs.contains(normalized.uppercased()) { continue }
            out.append(EchoServerSharedPlaylist(
                id: normalized,
                name: "",
                description: "",
                trackIDs: [],
                createdAt: deletedAt,
                updatedAt: deletedAt,
                deleted: true
            ))
        }
        return out
    }

    public static func merge(
        localPlaylists: [Playlist],
        remotePlaylists: [EchoServerSharedPlaylist],
        localTombstones: [String: Date],
        protectedPlaylistIDs: Set<UUID> = [],
        partyPlaylistName: String = "Partymode",
        now: Date = Date()
    ) -> EchoServerPlaylistMergeResult {
        var merged = localPlaylists
        var saved: [Playlist] = []
        var deletedIDs: [UUID] = []

        // Normalize tombstone keys to canonical uppercase UUID strings
        var tombstones: [String: Date] = [:]
        for (k, v) in localTombstones {
            let normKey = UUID(uuidString: k)?.uuidString ?? k
            if let existing = tombstones[normKey] {
                tombstones[normKey] = max(existing, v)
            } else {
                tombstones[normKey] = v
            }
        }
        let initialTombstones = tombstones

        for remote in remotePlaylists {
            guard let uuid = UUID(uuidString: remote.id) else { continue }
            let key = uuid.uuidString
            if protectedPlaylistIDs.contains(uuid) { continue }

            let remoteSec = Int64(remote.updatedAt.timeIntervalSince1970)
            let localIndex = merged.firstIndex(where: { $0.id == uuid })

            if let idx = localIndex,
               merged[idx].name.caseInsensitiveCompare(partyPlaylistName) == .orderedSame {
                continue
            }

            if remote.deleted == true {
                if let idx = localIndex {
                    let localSec = Int64(merged[idx].updatedAt.timeIntervalSince1970)
                    if remoteSec >= localSec {
                        merged.remove(at: idx)
                        deletedIDs.append(uuid)
                        if let existingTomb = tombstones[key], existingTomb <= remote.updatedAt {
                            tombstones.removeValue(forKey: key)
                        }
                    }
                } else if let existingTomb = tombstones[key] {
                    // Server already acknowledged this deletion tombstone
                    if Int64(remote.updatedAt.timeIntervalSince1970) >= Int64(existingTomb.timeIntervalSince1970) {
                        tombstones.removeValue(forKey: key)
                    }
                }
                continue
            }

            // Never import a remote playlist named Partymode
            if remote.name.caseInsensitiveCompare(partyPlaylistName) == .orderedSame {
                continue
            }

            // Respect local deletion tombstone unless remote is strictly newer
            if let tombDate = tombstones[key] {
                let tombSec = Int64(tombDate.timeIntervalSince1970)
                if tombSec >= remoteSec {
                    continue
                }
                tombstones.removeValue(forKey: key)
            }

            if let idx = localIndex {
                let local = merged[idx]
                let localSec = Int64(local.updatedAt.timeIntervalSince1970)
                if remoteSec > localSec {
                    var updated = local
                    updated.name = remote.name
                    updated.description = remote.description
                    updated.updatedAt = remote.updatedAt
                    let remoteCarriesMissing = (remote.missingTracks != nil)
                        || remote.trackIDs.contains(where: Playlist.isMissingTrackID)
                    if remoteCarriesMissing {
                        updated.trackIDs = remote.trackIDs
                        updated.missingTracks = remote.missingTracks ?? []
                    } else if local.playableTrackIDs != remote.trackIDs {
                        if local.missingTracks.isEmpty {
                            updated.trackIDs = remote.trackIDs
                        } else {
                            let activeMissing = local.trackIDs.filter { Playlist.isMissingTrackID($0) }
                            updated.trackIDs = remote.trackIDs + activeMissing
                        }
                    }
                    if let spID = remote.spotifyPlaylistID {
                        updated.spotifyPlaylistID = spID
                    }
                    if let spURL = remote.spotifySourceURL {
                        updated.spotifySourceURL = spURL
                    }
                    merged[idx] = updated
                    saved.append(updated)
                }
            } else {
                let created = Playlist(
                    id: uuid,
                    name: remote.name,
                    description: remote.description,
                    trackIDs: remote.trackIDs,
                    missingTracks: remote.missingTracks ?? [],
                    spotifyPlaylistID: remote.spotifyPlaylistID,
                    spotifySourceURL: remote.spotifySourceURL,
                    createdAt: remote.createdAt,
                    updatedAt: remote.updatedAt
                )
                merged.append(created)
                saved.append(created)
            }
        }

        // Prune expired tombstones older than 90 days
        let cutoff = now.addingTimeInterval(-tombstoneRetentionSeconds)
        tombstones = tombstones.filter { $0.value >= cutoff }

        let tombstonesChanged = tombstones.count != initialTombstones.count
            || tombstones.contains { k, v in initialTombstones[k] != v }

        return EchoServerPlaylistMergeResult(
            playlists: merged,
            savedPlaylists: saved,
            deletedPlaylistIDs: deletedIDs,
            remainingTombstones: tombstones,
            tombstonesChanged: tombstonesChanged
        )
    }
}

public struct EchoServerSharedTrackStats: Codable, Sendable {
    public var trackID: String
    public var userPlayCount: Int
    public var lastPlayedAt: Date?
    public var userRating: Int?
    public var ratingUpdatedAt: Date?
    public var onlinePopularity: Int?
    public var onlinePlayCount: Int?
    public var onlineListeners: Int?
    public var onlineSource: String?
    public var onlineFetchedAt: Date?
    public var artistNationality: String?
    public var audience: [String]?
    public var nationalityUpdatedAt: Date?
    public var updatedAt: Date

    public init(
        trackID: String,
        userPlayCount: Int = 0,
        lastPlayedAt: Date? = nil,
        userRating: Int? = nil,
        ratingUpdatedAt: Date? = nil,
        onlinePopularity: Int? = nil,
        onlinePlayCount: Int? = nil,
        onlineListeners: Int? = nil,
        onlineSource: String? = nil,
        onlineFetchedAt: Date? = nil,
        artistNationality: String? = nil,
        audience: [String]? = nil,
        nationalityUpdatedAt: Date? = nil,
        updatedAt: Date = Date(timeIntervalSince1970: 0)
    ) {
        self.trackID = trackID
        self.userPlayCount = max(0, userPlayCount)
        self.lastPlayedAt = lastPlayedAt
        self.userRating = userRating.flatMap { $0 >= 1 ? min(5, $0) : nil }
        self.ratingUpdatedAt = ratingUpdatedAt
        self.onlinePopularity = onlinePopularity
        self.onlinePlayCount = onlinePlayCount
        self.onlineListeners = onlineListeners
        self.onlineSource = onlineSource
        self.onlineFetchedAt = onlineFetchedAt
        self.artistNationality = artistNationality
        self.audience = audience
        self.nationalityUpdatedAt = nationalityUpdatedAt
        self.updatedAt = updatedAt
    }

    public init(from s: TrackStats, trackIDOverride: String? = nil, updatedAt: Date? = nil) {
        self.trackID = trackIDOverride ?? s.trackID
        self.userPlayCount = max(0, s.userPlayCount)
        self.lastPlayedAt = s.lastPlayedAt
        self.userRating = s.userRating.flatMap { $0 >= 1 ? min(5, $0) : nil }
        let effectiveRatingTime: Date? = s.ratingUpdatedAt ?? (self.userRating != nil ? Date(timeIntervalSince1970: 1) : nil)
        self.ratingUpdatedAt = effectiveRatingTime
        self.onlinePopularity = s.onlinePopularity
        self.onlinePlayCount = s.onlinePlayCount
        self.onlineListeners = s.onlineListeners
        self.onlineSource = s.onlineSource
        self.onlineFetchedAt = s.onlineFetchedAt
        self.artistNationality = s.artistNationality
        self.audience = s.audience
        self.nationalityUpdatedAt = s.nationalityUpdatedAt
        // Wire `updatedAt` carries the rating timestamp (or Unix epoch 0 when rating was never touched)
        // so both legacy and updated Echo Server instances never let play counts / popularity fetches clobber ratings.
        self.updatedAt = updatedAt ?? effectiveRatingTime ?? Date(timeIntervalSince1970: 0)
    }

    /// Whole-second effective timestamp for rating last-write-wins resolution (`nil` if rating was never set or cleared).
    public var effectiveRatingTimestamp: Date? {
        if let r = ratingUpdatedAt, Int64(r.timeIntervalSince1970) > 0 {
            return r
        }
        if Int64(updatedAt.timeIntervalSince1970) > 0 {
            return updatedAt
        }
        return nil
    }

    private enum CodingKeys: String, CodingKey {
        case trackID, userPlayCount, lastPlayedAt, userRating, ratingUpdatedAt, onlinePopularity
        case onlinePlayCount, onlineListeners, onlineSource, onlineFetchedAt
        case artistNationality, audience, nationalityUpdatedAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        trackID = try c.decode(String.self, forKey: .trackID)
        userPlayCount = max(0, try c.decodeIfPresent(Int.self, forKey: .userPlayCount) ?? 0)
        lastPlayedAt = try c.decodeIfPresent(Date.self, forKey: .lastPlayedAt)
        let rawRating = try c.decodeIfPresent(Int.self, forKey: .userRating)
        userRating = rawRating.flatMap { $0 >= 1 ? min(5, $0) : nil }
        ratingUpdatedAt = try c.decodeIfPresent(Date.self, forKey: .ratingUpdatedAt)
        onlinePopularity = try c.decodeIfPresent(Int.self, forKey: .onlinePopularity)
        onlinePlayCount = try c.decodeIfPresent(Int.self, forKey: .onlinePlayCount)
        onlineListeners = try c.decodeIfPresent(Int.self, forKey: .onlineListeners)
        let rawSource = try c.decodeIfPresent(String.self, forKey: .onlineSource)
        onlineSource = (rawSource?.isEmpty == false) ? rawSource : nil
        onlineFetchedAt = try c.decodeIfPresent(Date.self, forKey: .onlineFetchedAt)
        let rawNat = try c.decodeIfPresent(String.self, forKey: .artistNationality)
        artistNationality = (rawNat?.isEmpty == false) ? rawNat : nil
        audience = try c.decodeIfPresent([String].self, forKey: .audience)
        nationalityUpdatedAt = try c.decodeIfPresent(Date.self, forKey: .nationalityUpdatedAt)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date(timeIntervalSince1970: 0)
    }
}

public struct EchoServerSharedAlbumRating: Codable, Sendable {
    public var albumKey: String
    public var rating: Int
    public var updatedAt: Date
    public var deleted: Bool?

    public init(albumKey: String, rating: Int, updatedAt: Date = Date(), deleted: Bool? = nil) {
        self.albumKey = albumKey.lowercased()
        let isDeleted = (deleted == true) || rating <= 0
        self.rating = isDeleted ? 0 : min(5, max(1, rating))
        self.updatedAt = updatedAt
        self.deleted = isDeleted ? true : nil
    }

    public init(from r: AlbumUserRating, deleted: Bool = false) {
        self.albumKey = r.albumKey.lowercased()
        self.rating = deleted ? 0 : min(5, max(1, r.rating))
        self.updatedAt = r.updatedAt
        self.deleted = deleted ? true : nil
    }

    private enum CodingKeys: String, CodingKey {
        case albumKey, rating, updatedAt, deleted
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        albumKey = (try c.decode(String.self, forKey: .albumKey)).lowercased()
        rating = try c.decodeIfPresent(Int.self, forKey: .rating) ?? 0
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date(timeIntervalSince1970: 0)
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted)
    }
}

public struct EchoServerTrackStatsMergeResult: Sendable {
    public var trackStats: [String: TrackStats]
    public var savedStats: [TrackStats]

    public var didChange: Bool { !savedStats.isEmpty }
}

public struct EchoServerAlbumRatingMergeResult: Sendable {
    public var albumRatings: [String: AlbumUserRating]
    public var savedRatings: [AlbumUserRating]
    public var deletedAlbumKeys: [String]
    public var remainingTombstones: [String: Date]
    public var tombstonesChanged: Bool

    public var didChange: Bool { !savedRatings.isEmpty || !deletedAlbumKeys.isEmpty }
}

/// Deterministic bidirectional merger for per-track metadata (`TrackStats`: ratings, play counts,
/// last played, online popularity), album ratings (with deletion tombstones), and editorial metadata.
public enum EchoServerTrackMetadataMerger {
    private static let tombstoneRetentionSeconds: TimeInterval = 90 * 24 * 60 * 60

    public static func outgoingTrackStats(
        localStats: [String: TrackStats],
        localToWireTrackID: [String: String] = [:]
    ) -> [EchoServerSharedTrackStats] {
        var byWireID: [String: EchoServerSharedTrackStats] = [:]
        byWireID.reserveCapacity(localStats.count)
        for (localID, stats) in localStats {
            let wireID = localToWireTrackID[localID] ?? localID
            let candidate = EchoServerSharedTrackStats(from: stats, trackIDOverride: wireID)
            if let existing = byWireID[wireID] {
                byWireID[wireID] = combineWireTrackStats(existing, candidate)
            } else {
                byWireID[wireID] = candidate
            }
        }
        return Array(byWireID.values)
    }

    public static func mergeTrackStats(
        localStats: [String: TrackStats],
        remoteStats: [EchoServerSharedTrackStats],
        aliasToLocalTrackID: [String: String] = [:]
    ) -> EchoServerTrackStatsMergeResult {
        var merged = localStats
        var changedIDs = Set<String>()

        for remote in remoteStats {
            let resolvedID = aliasToLocalTrackID[remote.trackID] ?? remote.trackID
            guard !resolvedID.isEmpty else { continue }

            var local = merged[resolvedID] ?? TrackStats(trackID: resolvedID)
            let hadLocal = merged[resolvedID] != nil
            var changed = false

            // 1. Play count (monotonic max)
            if remote.userPlayCount > local.userPlayCount {
                local.userPlayCount = remote.userPlayCount
                changed = true
            }

            // 2. Last played timestamp (monotonic max, whole-second comparison)
            if let rLast = remote.lastPlayedAt {
                let rSec = Int64(rLast.timeIntervalSince1970)
                let lSec = local.lastPlayedAt.map { Int64($0.timeIntervalSince1970) } ?? Int64.min
                if rSec > lSec {
                    local.lastPlayedAt = rLast
                    changed = true
                }
            }

            // 3. Personal 1–5 star rating (independent whole-second LWW; supports explicit clear to nil)
            let remoteRatingDate = remote.effectiveRatingTimestamp
            let remoteRatingSec: Int64 = remoteRatingDate.map { Int64($0.timeIntervalSince1970) } ?? 0
            let localRatingSec: Int64 = {
                if let lDate = local.ratingUpdatedAt {
                    return Int64(lDate.timeIntervalSince1970)
                }
                // Pre-migration local rating without timestamp gets baseline 1 so it yields to real server timestamps
                return local.userRating != nil ? 1 : 0
            }()

            if remoteRatingSec > localRatingSec {
                if local.userRating != remote.userRating || local.ratingUpdatedAt != remoteRatingDate {
                    local.userRating = remote.userRating
                    local.ratingUpdatedAt = remoteRatingDate
                    changed = true
                }
            } else if remoteRatingSec == localRatingSec, remoteRatingSec > 0 {
                // Same-second tie-break: prefer non-nil rating if local is nil
                if local.userRating == nil, let rVal = remote.userRating {
                    local.userRating = rVal
                    local.ratingUpdatedAt = remoteRatingDate
                    changed = true
                }
            }

            // 4. Online popularity metadata (newest onlineFetchedAt wins; non-nil fills nil)
            if let rPop = remote.onlinePopularity {
                let rFetchSec = remote.onlineFetchedAt.map { Int64($0.timeIntervalSince1970) } ?? 0
                let lFetchSec = local.onlineFetchedAt.map { Int64($0.timeIntervalSince1970) } ?? 0
                if local.onlinePopularity == nil || rFetchSec > lFetchSec {
                    if local.onlinePopularity != rPop {
                        local.onlinePopularity = rPop
                        changed = true
                    }
                    if let v = remote.onlinePlayCount, local.onlinePlayCount != v {
                        local.onlinePlayCount = v
                        changed = true
                    }
                    if let v = remote.onlineListeners, local.onlineListeners != v {
                        local.onlineListeners = v
                        changed = true
                    }
                    if let v = remote.onlineSource, local.onlineSource != v {
                        local.onlineSource = v
                        changed = true
                    }
                    if let v = remote.onlineFetchedAt, local.onlineFetchedAt != v {
                        local.onlineFetchedAt = v
                        changed = true
                    }
                } else if rFetchSec == lFetchSec {
                    if local.onlinePlayCount == nil, let v = remote.onlinePlayCount {
                        local.onlinePlayCount = v
                        changed = true
                    }
                    if local.onlineListeners == nil, let v = remote.onlineListeners {
                        local.onlineListeners = v
                        changed = true
                    }
                    if local.onlineSource == nil, let v = remote.onlineSource {
                        local.onlineSource = v
                        changed = true
                    }
                    if local.onlineFetchedAt == nil, let v = remote.onlineFetchedAt {
                        local.onlineFetchedAt = v
                        changed = true
                    }
                }
            }

            // 5. Per-track ArtistNationality & Audience (independent whole-second LWW)
            let remoteNatSec: Int64 = remote.nationalityUpdatedAt.map { Int64($0.timeIntervalSince1970) } ?? 0
            let localNatSec: Int64 = local.nationalityUpdatedAt.map { Int64($0.timeIntervalSince1970) } ?? 0
            if remoteNatSec > localNatSec {
                if local.artistNationality != remote.artistNationality || local.audience != remote.audience || local.nationalityUpdatedAt != remote.nationalityUpdatedAt {
                    local.artistNationality = remote.artistNationality
                    local.audience = remote.audience
                    local.nationalityUpdatedAt = remote.nationalityUpdatedAt
                    changed = true
                }
            } else if remoteNatSec == localNatSec {
                if local.artistNationality == nil, let rn = remote.artistNationality {
                    local.artistNationality = rn
                    changed = true
                }
                if (local.audience ?? []).isEmpty, let ra = remote.audience, !ra.isEmpty {
                    local.audience = ra
                    changed = true
                }
            }

            if changed || (!hadLocal && (local.userPlayCount > 0 || local.userRating != nil || local.onlinePopularity != nil || local.ratingUpdatedAt != nil || local.artistNationality != nil || !(local.audience ?? []).isEmpty || local.nationalityUpdatedAt != nil)) {
                let bestUpdated = [local.updatedAt, local.ratingUpdatedAt, local.lastPlayedAt, local.onlineFetchedAt, local.nationalityUpdatedAt]
                    .compactMap { $0 }
                    .max()
                if let bestUpdated {
                    local.updatedAt = bestUpdated
                }
                merged[resolvedID] = local
                changedIDs.insert(resolvedID)
            }
        }

        let saved = changedIDs.compactMap { merged[$0] }
        return EchoServerTrackStatsMergeResult(trackStats: merged, savedStats: saved)
    }

    public static func outgoingAlbumRatings(
        localRatings: [String: AlbumUserRating],
        localTombstones: [String: Date]
    ) -> [EchoServerSharedAlbumRating] {
        var out: [EchoServerSharedAlbumRating] = []
        var liveKeys = Set<String>()
        for (_, r) in localRatings {
            let key = r.albumKey.lowercased()
            liveKeys.insert(key)
            out.append(EchoServerSharedAlbumRating(from: r, deleted: false))
        }
        for (rawKey, deletedAt) in localTombstones {
            let key = rawKey.lowercased()
            if liveKeys.contains(key) { continue }
            out.append(EchoServerSharedAlbumRating(albumKey: key, rating: 0, updatedAt: deletedAt, deleted: true))
        }
        return out
    }

    public static func mergeAlbumRatings(
        localRatings: [String: AlbumUserRating],
        remoteRatings: [EchoServerSharedAlbumRating],
        localTombstones: [String: Date],
        now: Date = Date()
    ) -> EchoServerAlbumRatingMergeResult {
        // Normalize local dictionary keys to lowercase
        var merged: [String: AlbumUserRating] = [:]
        merged.reserveCapacity(localRatings.count)
        for (_, entry) in localRatings {
            let key = entry.albumKey.lowercased()
            var normalized = entry
            normalized.albumKey = key
            if let existing = merged[key] {
                if Int64(normalized.updatedAt.timeIntervalSince1970) > Int64(existing.updatedAt.timeIntervalSince1970) {
                    merged[key] = normalized
                }
            } else {
                merged[key] = normalized
            }
        }

        var tombstones: [String: Date] = [:]
        for (k, v) in localTombstones {
            let key = k.lowercased()
            if let existing = tombstones[key] {
                tombstones[key] = max(existing, v)
            } else {
                tombstones[key] = v
            }
        }
        let initialTombstones = tombstones

        var savedKeys = Set<String>()
        var deletedKeys = Set<String>()

        for remote in remoteRatings {
            let key = remote.albumKey.lowercased()
            guard !key.isEmpty else { continue }
            let remoteSec = Int64(remote.updatedAt.timeIntervalSince1970)
            let isDeleted = (remote.deleted == true) || remote.rating <= 0

            if isDeleted {
                if let existing = merged[key] {
                    let localSec = Int64(existing.updatedAt.timeIntervalSince1970)
                    if remoteSec >= localSec {
                        merged.removeValue(forKey: key)
                        savedKeys.remove(key)
                        deletedKeys.insert(key)
                        if let existingTomb = tombstones[key],
                           Int64(remote.updatedAt.timeIntervalSince1970) >= Int64(existingTomb.timeIntervalSince1970) {
                            tombstones.removeValue(forKey: key)
                        }
                    }
                } else if let existingTomb = tombstones[key],
                          remoteSec >= Int64(existingTomb.timeIntervalSince1970) {
                    // Server acknowledged local deletion tombstone
                    tombstones.removeValue(forKey: key)
                }
                continue
            }

            // Respect local deletion tombstone unless remote is strictly newer
            if let tombDate = tombstones[key] {
                let tombSec = Int64(tombDate.timeIntervalSince1970)
                if tombSec >= remoteSec {
                    continue
                }
                tombstones.removeValue(forKey: key)
            }

            let clamped = min(5, max(1, remote.rating))
            if let existing = merged[key] {
                let localSec = Int64(existing.updatedAt.timeIntervalSince1970)
                if remoteSec > localSec {
                    let entry = AlbumUserRating(albumKey: key, rating: clamped, updatedAt: remote.updatedAt)
                    merged[key] = entry
                    savedKeys.insert(key)
                    deletedKeys.remove(key)
                }
            } else {
                let entry = AlbumUserRating(albumKey: key, rating: clamped, updatedAt: remote.updatedAt)
                merged[key] = entry
                savedKeys.insert(key)
                deletedKeys.remove(key)
            }
        }

        // Prune expired tombstones older than 90 days
        let cutoff = now.addingTimeInterval(-tombstoneRetentionSeconds)
        tombstones = tombstones.filter { $0.value >= cutoff }

        let tombstonesChanged = tombstones.count != initialTombstones.count
            || tombstones.contains { k, v in initialTombstones[k] != v }

        return EchoServerAlbumRatingMergeResult(
            albumRatings: merged,
            savedRatings: savedKeys.compactMap { merged[$0] },
            deletedAlbumKeys: Array(deletedKeys),
            remainingTombstones: tombstones,
            tombstonesChanged: tombstonesChanged
        )
    }

    public static func mergeAlbumEditorial(
        local: [String: AlbumEditorialInfo],
        remote: [AlbumEditorialInfo]
    ) -> (merged: [String: AlbumEditorialInfo], saved: [AlbumEditorialInfo]) {
        var out = local
        var savedKeys = Set<String>()
        for raw in remote where raw.hasDisplayableContent {
            let key = raw.albumKey.lowercased()
            guard !key.isEmpty else { continue }
            var item = raw
            item.albumKey = key
            if let existing = out[key], existing.hasDisplayableContent {
                var merged = Int64(item.fetchedAt.timeIntervalSince1970) > Int64(existing.fetchedAt.timeIntervalSince1970) ? item : existing
                let exNatSec = existing.nationalityUpdatedAt.map { Int64($0.timeIntervalSince1970) } ?? 0
                let inNatSec = item.nationalityUpdatedAt.map { Int64($0.timeIntervalSince1970) } ?? 0
                if inNatSec > exNatSec {
                    merged.artistNationality = item.artistNationality
                    merged.audience = item.audience
                    merged.nationalityUpdatedAt = item.nationalityUpdatedAt
                } else if exNatSec > inNatSec {
                    merged.artistNationality = existing.artistNationality
                    merged.audience = existing.audience
                    merged.nationalityUpdatedAt = existing.nationalityUpdatedAt
                } else {
                    if merged.artistNationality == nil {
                        merged.artistNationality = item.artistNationality ?? existing.artistNationality
                    }
                    if merged.audience.isEmpty {
                        merged.audience = !item.audience.isEmpty ? item.audience : existing.audience
                    }
                }
                if merged != existing {
                    out[key] = merged
                    savedKeys.insert(key)
                }
                continue
            }
            out[key] = item
            savedKeys.insert(key)
        }
        return (out, savedKeys.compactMap { out[$0] })
    }

    public static func mergeArtistEditorial(
        local: [String: ArtistEditorialInfo],
        remote: [ArtistEditorialInfo]
    ) -> (merged: [String: ArtistEditorialInfo], saved: [ArtistEditorialInfo]) {
        var out = local
        var savedKeys = Set<String>()
        for raw in remote where raw.hasDisplayableContent {
            let key = raw.artistKey.lowercased()
            guard !key.isEmpty else { continue }
            var item = raw
            item.artistKey = key
            if let existing = out[key], existing.hasDisplayableContent {
                var merged = Int64(item.fetchedAt.timeIntervalSince1970) > Int64(existing.fetchedAt.timeIntervalSince1970) ? item : existing
                let exNatSec = existing.nationalityUpdatedAt.map { Int64($0.timeIntervalSince1970) } ?? 0
                let inNatSec = item.nationalityUpdatedAt.map { Int64($0.timeIntervalSince1970) } ?? 0
                if inNatSec > exNatSec {
                    merged.artistNationality = item.artistNationality
                    merged.audience = item.audience
                    merged.nationalityUpdatedAt = item.nationalityUpdatedAt
                } else if exNatSec > inNatSec {
                    merged.artistNationality = existing.artistNationality
                    merged.audience = existing.audience
                    merged.nationalityUpdatedAt = existing.nationalityUpdatedAt
                } else {
                    if merged.artistNationality == nil {
                        merged.artistNationality = item.artistNationality ?? existing.artistNationality
                    }
                    if merged.audience.isEmpty {
                        merged.audience = !item.audience.isEmpty ? item.audience : existing.audience
                    }
                }
                if merged != existing {
                    out[key] = merged
                    savedKeys.insert(key)
                }
                continue
            }
            out[key] = item
            savedKeys.insert(key)
        }
        return (out, savedKeys.compactMap { out[$0] })
    }

    private static func combineWireTrackStats(
        _ a: EchoServerSharedTrackStats,
        _ b: EchoServerSharedTrackStats
    ) -> EchoServerSharedTrackStats {
        var out = a
        if b.userPlayCount > out.userPlayCount {
            out.userPlayCount = b.userPlayCount
        }
        if let bLast = b.lastPlayedAt, (out.lastPlayedAt == nil || bLast > out.lastPlayedAt!) {
            out.lastPlayedAt = bLast
        }
        let aSec = out.effectiveRatingTimestamp.map { Int64($0.timeIntervalSince1970) } ?? 0
        let bSec = b.effectiveRatingTimestamp.map { Int64($0.timeIntervalSince1970) } ?? 0
        if bSec > aSec {
            out.userRating = b.userRating
            out.ratingUpdatedAt = b.ratingUpdatedAt
            out.updatedAt = b.updatedAt
        }
        if let bPop = b.onlinePopularity {
            let aFetch = out.onlineFetchedAt.map { Int64($0.timeIntervalSince1970) } ?? 0
            let bFetch = b.onlineFetchedAt.map { Int64($0.timeIntervalSince1970) } ?? 0
            if out.onlinePopularity == nil || bFetch > aFetch {
                out.onlinePopularity = bPop
                out.onlinePlayCount = b.onlinePlayCount ?? out.onlinePlayCount
                out.onlineListeners = b.onlineListeners ?? out.onlineListeners
                out.onlineSource = b.onlineSource ?? out.onlineSource
                out.onlineFetchedAt = b.onlineFetchedAt ?? out.onlineFetchedAt
            }
        }
        let aNatSec = out.nationalityUpdatedAt.map { Int64($0.timeIntervalSince1970) } ?? 0
        let bNatSec = b.nationalityUpdatedAt.map { Int64($0.timeIntervalSince1970) } ?? 0
        if bNatSec > aNatSec {
            out.artistNationality = b.artistNationality
            out.audience = b.audience
            out.nationalityUpdatedAt = b.nationalityUpdatedAt
        } else if bNatSec == aNatSec {
            if out.artistNationality == nil { out.artistNationality = b.artistNationality }
            if (out.audience ?? []).isEmpty { out.audience = b.audience }
        }
        return out
    }
}

public struct EchoServerSharedPodcastFeed: Codable, Sendable {
    public var id: String
    public var title: String
    public var author: String
    public var description: String
    public var feedURL: String
    public var artworkURL: String?
    public var artworkHash: String?
    public var episodesToKeep: Int
    public var isSelectedForAutoSync: Bool
    public var updatedAt: Date
    public var deleted: Bool?

    public init(from show: PodcastShow, updatedAt: Date = Date()) {
        self.id = show.id.uuidString
        self.title = show.title
        self.author = show.author
        self.description = show.description
        self.feedURL = show.feedURL
        self.artworkURL = show.artworkURL
        self.artworkHash = show.artworkHash
        self.episodesToKeep = show.episodesToKeep
        self.isSelectedForAutoSync = true
        self.updatedAt = updatedAt
        self.deleted = nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, author, description, feedURL, artworkURL, artworkHash
        case episodesToKeep, isSelectedForAutoSync, updatedAt, deleted
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        feedURL = try c.decodeIfPresent(String.self, forKey: .feedURL) ?? ""
        artworkURL = try c.decodeIfPresent(String.self, forKey: .artworkURL)
        artworkHash = try c.decodeIfPresent(String.self, forKey: .artworkHash)
        episodesToKeep = try c.decodeIfPresent(Int.self, forKey: .episodesToKeep) ?? 5
        isSelectedForAutoSync = try c.decodeIfPresent(Bool.self, forKey: .isSelectedForAutoSync) ?? true
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted)
    }
}

public struct EchoServerSharedStatePayload: Codable, Sendable {
    public var playlists: [EchoServerSharedPlaylist]?
    public var trackStats: [EchoServerSharedTrackStats]?
    public var albumRatings: [EchoServerSharedAlbumRating]?
    public var podcasts: [EchoServerSharedPodcastFeed]?
    public var albumEditorial: [AlbumEditorialInfo]?
    public var artistEditorial: [ArtistEditorialInfo]?

    public init(
        playlists: [EchoServerSharedPlaylist]? = nil,
        trackStats: [EchoServerSharedTrackStats]? = nil,
        albumRatings: [EchoServerSharedAlbumRating]? = nil,
        podcasts: [EchoServerSharedPodcastFeed]? = nil,
        albumEditorial: [AlbumEditorialInfo]? = nil,
        artistEditorial: [ArtistEditorialInfo]? = nil
    ) {
        self.playlists = playlists
        self.trackStats = trackStats
        self.albumRatings = albumRatings
        self.podcasts = podcasts
        self.albumEditorial = albumEditorial
        self.artistEditorial = artistEditorial
    }
}

// MARK: - Echo Server Client Actor

public actor EchoServerIndexClient {
    private let session: URLSession
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        let frac = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let std = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
        d.dateDecodingStrategy = .custom { dec in
            let c = try dec.singleValueContainer()
            let str = try c.decode(String.self)
            if let dt = try? frac.parse(str) { return dt }
            if let dt = try? std.parse(str) { return dt }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid ISO8601 date: \(str)")
        }
        return d
    }()
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    public init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 120
        self.session = URLSession(configuration: cfg)
    }

    public func ping(config: EchoServerConfig) async throws -> (info: EchoServerInfo, activeBaseURL: String) {
        let (data, baseURL) = try await requestWithFailover(config: config, path: "/api/v1/ping")
        let info = try decoder.decode(EchoServerInfo.self, from: data)
        return (info, baseURL)
    }

    public func listLibraries(config: EchoServerConfig) async throws -> [EchoServerLibraryMeta] {
        let (data, _) = try await requestWithFailover(config: config, path: "/api/v2/libraries")
        let resp = try decoder.decode(EchoServerLibrariesResponse.self, from: data)
        return resp.libraries
    }

    // MARK: - Automatic Echo Server & `.myecho` Share Detection

    /// Extracts the SMB/NFS server host/IP from a mounted macOS volume path using POSIX `statfs`
    /// (e.g. `//bard@192.168.0.12/Media` -> `192.168.0.12`).
    public static func extractNetworkMountHost(forPath path: String) -> String? {
        var fs = statfs()
        guard statfs(path, &fs) == 0 else { return nil }
        let mntFrom = withUnsafePointer(to: &fs.f_mntfromname) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) {
                String(cString: $0)
            }
        }
        // SMB format: `//user@host/share` or `//host/share`
        if mntFrom.hasPrefix("//") {
            let withoutPrefix = String(mntFrom.dropFirst(2))
            let hostAndUser = withoutPrefix.components(separatedBy: "/").first ?? ""
            let hostPort = hostAndUser.components(separatedBy: "@").last ?? hostAndUser
            let host = hostPort.components(separatedBy: ":").first ?? hostPort
            let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        // NFS format: `host:/export/path`
        if let colon = mntFrom.firstIndex(of: ":") {
            let host = String(mntFrom[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
            return host.isEmpty ? nil : host
        }
        return nil
    }

    /// Auto-detects My Echo Server for a LibrarySource by:
    /// 1) Checking `<source.path>/.myecho/server.json` + `manifest.json` directly on the mounted share
    /// 2) Probing `http://<smb-mount-host>:48721/api/v1/info` extracted via `statfs`
    public func detectServer(for source: LibrarySource) async -> DetectedEchoServerForSource? {
        let fm = FileManager.default
        let rootURL = URL(fileURLWithPath: source.path, isDirectory: true)
        let dotMyEchoDir = rootURL.appendingPathComponent(".myecho", isDirectory: true)
        let beaconURL = dotMyEchoDir.appendingPathComponent("server.json")
        let manifestURL = dotMyEchoDir.appendingPathComponent("manifest.json")

        var shareManifest: EchoServerIndexManifest? = nil
        if fm.fileExists(atPath: manifestURL.path),
           let data = try? Data(contentsOf: manifestURL),
           let decoded = try? decoder.decode(EchoServerIndexManifest.self, from: data) {
            shareManifest = decoded
        }

        if fm.fileExists(atPath: beaconURL.path),
           let data = try? Data(contentsOf: beaconURL),
           let beacon = try? decoder.decode(ShareDotMyEchoBeacon.self, from: data) {
            return DetectedEchoServerForSource(
                sourceID: source.id,
                serverName: beacon.serverName,
                baseURL: EchoServerConfig.normalizeURL(beacon.lanURL),
                libraryID: beacon.libraryId,
                hasDotMyEchoIndex: shareManifest != nil,
                dotMyEchoRevision: shareManifest?.revision,
                dotMyEchoTrackCount: shareManifest?.trackCount,
                detectionMethod: ".myecho"
            )
        }

        if let man = shareManifest {
            return DetectedEchoServerForSource(
                sourceID: source.id,
                serverName: man.serverName,
                baseURL: "",
                libraryID: man.libraryId,
                hasDotMyEchoIndex: true,
                dotMyEchoRevision: man.revision,
                dotMyEchoTrackCount: man.trackCount,
                detectionMethod: ".myecho"
            )
        }

        // Fallback: probe the SMB/NFS server host directly on default port 48721
        if let host = Self.extractNetworkMountHost(forPath: source.path),
           let infoURL = URL(string: "http://\(host):48721/api/v1/info") {
            var req = URLRequest(url: infoURL)
            req.timeoutInterval = 2.5
            if let (data, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200...299).contains(http.statusCode),
               let info = try? decoder.decode(EchoServerInfo.self, from: data),
               info.serverKind == "echo-server" {
                return DetectedEchoServerForSource(
                    sourceID: source.id,
                    serverName: info.serverName,
                    baseURL: "http://\(host):48721",
                    libraryID: "music",
                    hasDotMyEchoIndex: false,
                    dotMyEchoRevision: nil,
                    dotMyEchoTrackCount: info.trackCount,
                    detectionMethod: "smb-probe"
                )
            }
        }
        return nil
    }

    /// Reads pre-built compressed `.myecho/shards/shard-XXX.ndjson.gz` directly from the mounted share root!
    /// Only reads changed shards (by SHA-256), verifies checksums, and maps exact legacy Track IDs.
    public func syncFromShareDotMyEcho(
        source: LibrarySource,
        existingTracks: [Track],
        onProgress: @escaping @Sendable (IndexProgress) -> Void
    ) async throws -> EchoServerSyncOutcome {
        let rootURL = URL(fileURLWithPath: source.path, isDirectory: true)
        let dotDir = rootURL.appendingPathComponent(".myecho", isDirectory: true)
        let manifestURL = dotDir.appendingPathComponent("manifest.json")
        guard let manifestData = try? Data(contentsOf: manifestURL) else {
            throw NSError(domain: "EchoServer.ShareIndex", code: 404, userInfo: [NSLocalizedDescriptionKey: "No .myecho/manifest.json found in \(source.path)"])
        }
        let manifest = try decoder.decode(EchoServerIndexManifest.self, from: manifestData)
        let serverChecksums = Dictionary(uniqueKeysWithValues: manifest.shards.map { (String($0.shardId), $0.sha256) })

        if let lastRev = source.lastSyncedRevision,
           lastRev == manifest.revision,
           !existingTracks.isEmpty {
            onProgress(IndexProgress(sourceName: source.name, scannedCount: existingTracks.count, totalFound: existingTracks.count, currentFile: ".myecho up to date (rev #\(manifest.revision))", isComplete: true))
            return EchoServerSyncOutcome(
                sourceID: source.id,
                tracks: existingTracks,
                newRevision: manifest.revision,
                shardChecksums: serverChecksums,
                addedCount: 0,
                updatedCount: 0,
                removedCount: 0,
                downloadedShards: 0,
                usedDelta: true,
                artworkPrefetched: 0
            )
        }

        let localChecksums = existingTracks.isEmpty ? [:] : (source.cachedShardChecksums ?? [:])
        let shardsToRead = manifest.shards.filter { localChecksums[String($0.shardId)] != $0.sha256 }
        let unchangedShardIDs = Set(manifest.shards.map(\.shardId)).subtracting(shardsToRead.map(\.shardId))

        var tracksByShard: [Int: [Track]] = [:]
        if !unchangedShardIDs.isEmpty {
            let trimmedRoot = source.path.hasSuffix("/") ? String(source.path.dropLast()) : source.path
            let prefix = trimmedRoot.isEmpty ? "" : trimmedRoot + "/"
            for t in existingTracks {
                let rel = (!prefix.isEmpty && t.filePath.hasPrefix(prefix)) ? String(t.filePath.dropFirst(prefix.count)) : t.filePath
                let sid = Self.shardForRelativePath(rel, shardCount: manifest.shardCount)
                if unchangedShardIDs.contains(sid) {
                    tracksByShard[sid, default: []].append(t)
                }
            }
        }

        let shardsDir = dotDir.appendingPathComponent("shards", isDirectory: true)
        var readCount = 0
        for shard in shardsToRead {
            onProgress(IndexProgress(
                sourceName: source.name,
                scannedCount: readCount,
                totalFound: shardsToRead.count,
                currentFile: "Reading .myecho shard \(shard.shardId + 1)/\(manifest.shardCount)..."
            ))
            let shardFile = shardsDir.appendingPathComponent(String(format: "shard-%03d.ndjson.gz", shard.shardId))
            let rawGZ = try Data(contentsOf: shardFile)
            let digest = SHA256.hash(data: rawGZ).map { String(format: "%02x", $0) }.joined()
            guard digest == shard.sha256 else {
                throw NSError(domain: "EchoServer.ShareIndex", code: 500, userInfo: [NSLocalizedDescriptionKey: ".myecho shard \(shard.shardId) checksum mismatch"])
            }
            let ndjsonData = try Self.gunzip(rawGZ)
            var shardTracks: [Track] = []
            shardTracks.reserveCapacity(shard.trackCount)
            for line in ndjsonData.split(separator: UInt8(ascii: "\n")) where !line.isEmpty {
                if let rec = try? decoder.decode(EchoServerTrackRecord.self, from: Data(line)) {
                    shardTracks.append(rec.toLocalTrack(sourceID: source.id, localMountRoot: source.path))
                }
            }
            tracksByShard[shard.shardId] = shardTracks
            readCount += 1
        }

        var allTracks: [Track] = []
        allTracks.reserveCapacity(manifest.trackCount)
        for sid in tracksByShard.keys.sorted() {
            if let list = tracksByShard[sid] { allTracks.append(contentsOf: list) }
        }

        let oldByPath = Dictionary(uniqueKeysWithValues: existingTracks.map { ($0.filePath, $0) })
        let newByPath = Dictionary(uniqueKeysWithValues: allTracks.map { ($0.filePath, $0) })
        var added = 0
        var updated = 0
        for (p, t) in newByPath {
            if let old = oldByPath[p] {
                if Self.trackMetadataDiffers(old, t) {
                    updated += 1
                }
            } else {
                added += 1
            }
        }
        let removed = oldByPath.keys.filter { newByPath[$0] == nil }.count

        let edBundle = loadShareEditorialBundle(dotDir: dotDir, expectedSHA256: manifest.editorialSha256)

        onProgress(IndexProgress(sourceName: source.name, scannedCount: allTracks.count, totalFound: allTracks.count, currentFile: "Synced .myecho rev #\(manifest.revision)", isComplete: true))
        return EchoServerSyncOutcome(
            sourceID: source.id,
            tracks: allTracks,
            newRevision: manifest.revision,
            shardChecksums: serverChecksums,
            addedCount: added,
            updatedCount: updated,
            removedCount: removed,
            downloadedShards: shardsToRead.count,
            usedDelta: false,
            artworkPrefetched: 0,
            albumEditorial: edBundle?.albumEditorial ?? [],
            artistEditorial: edBundle?.artistEditorial ?? []
        )
    }

    private func loadShareEditorialBundle(dotDir: URL, expectedSHA256: String?) -> EchoServerEditorialBundle? {
        let edFile = dotDir.appendingPathComponent("editorial.json.gz")
        guard let rawGZ = try? Data(contentsOf: edFile), !rawGZ.isEmpty else { return nil }
        if let expected = expectedSHA256, !expected.isEmpty {
            let digest = SHA256.hash(data: rawGZ).map { String(format: "%02x", $0) }.joined()
            guard digest == expected else { return nil }
        }
        guard let jsonData = try? Self.gunzip(rawGZ) else { return nil }
        return try? decoder.decode(EchoServerEditorialBundle.self, from: jsonData)
    }

    private func fetchRemoteEditorialBundle(baseURL: String, pin: String, expectedSHA256: String?) async -> EchoServerEditorialBundle? {
        guard let rawGZ = try? await requestSingleBase(baseURL: baseURL, pin: pin, path: "/api/v2/index/editorial?raw=1"), !rawGZ.isEmpty else {
            return nil
        }
        if let expected = expectedSHA256, !expected.isEmpty {
            let digest = SHA256.hash(data: rawGZ).map { String(format: "%02x", $0) }.joined()
            guard digest == expected else { return nil }
        }
        guard let jsonData = try? Self.gunzip(rawGZ) else { return nil }
        return try? decoder.decode(EchoServerEditorialBundle.self, from: jsonData)
    }

    public func triggerRemoteScan(config: EchoServerConfig, libraryID: String? = nil, sync: Bool = false) async throws {
        var body: [String: Any] = ["sync": sync]
        if let libraryID { body["libraryId"] = libraryID }
        let jsonData = try JSONSerialization.data(withJSONObject: body)
        _ = try await requestWithFailover(config: config, path: "/api/v2/admin/scan", method: "POST", body: jsonData)
    }

    /// Incrementally syncs a remote-indexed LibrarySource from My Echo Server using:
    /// 1) Fast revision check (0 bytes if unchanged)
    /// 2) Compressed delta patch if within delta retention window
    /// 3) SHA-256 verified parallel shard download (only changed shards) for cold starts or large jumps
    /// 4) Batch prefetch of missing 512px artwork thumbnails into local ArtworkCache
    public func syncLibraryIndex(
        source: LibrarySource,
        existingTracks: [Track],
        config: EchoServerConfig,
        artworkCache: ArtworkCache,
        onProgress: @escaping @Sendable (IndexProgress) -> Void
    ) async throws -> EchoServerSyncOutcome {
        let libID = source.remoteLibraryID ?? "music"
        onProgress(IndexProgress(sourceName: source.name, scannedCount: 0, totalFound: 0, currentFile: "Checking Echo Server manifest..."))

        let encodedLib = libID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? libID
        let (manifestData, activeBaseURL) = try await requestWithFailover(
            config: config,
            path: "/api/v2/index/manifest?libraryId=\(encodedLib)"
        )
        let manifest = try decoder.decode(EchoServerIndexManifest.self, from: manifestData)

        let serverChecksums = Dictionary(uniqueKeysWithValues: manifest.shards.map { (String($0.shardId), $0.sha256) })

        // Fast path: already at latest revision (still pull editorial bundle and heal any missing local artwork thumbnails!)
        if let lastRev = source.lastSyncedRevision,
           lastRev == manifest.revision,
           !existingTracks.isEmpty {
            let existingArtHashes = Set(existingTracks.compactMap(\.artworkHash))
            let prefetched = await prefetchMissingArtwork(
                hashes: existingArtHashes,
                artworkCache: artworkCache,
                baseURL: activeBaseURL,
                pin: config.pairingPIN
            )
            let edBundle = await fetchRemoteEditorialBundle(baseURL: activeBaseURL, pin: config.pairingPIN, expectedSHA256: manifest.editorialSha256)
            onProgress(IndexProgress(sourceName: source.name, scannedCount: existingTracks.count, totalFound: existingTracks.count, currentFile: "Up to date (rev #\(manifest.revision))", isComplete: true))
            return EchoServerSyncOutcome(
                sourceID: source.id,
                tracks: existingTracks,
                newRevision: manifest.revision,
                shardChecksums: serverChecksums,
                addedCount: 0,
                updatedCount: 0,
                removedCount: 0,
                downloadedShards: 0,
                usedDelta: true,
                artworkPrefetched: prefetched,
                albumEditorial: edBundle?.albumEditorial ?? [],
                artistEditorial: edBundle?.artistEditorial ?? []
            )
        }

        // Incremental delta path when client is within server's changelog retention window
        let minDelta = manifest.minDeltaRevision ?? 1
        if let lastRev = source.lastSyncedRevision,
           lastRev > 0,
           !existingTracks.isEmpty,
           (minDelta <= 1 || lastRev >= minDelta - 1) {
            let deltaData = try await requestSingleBase(
                baseURL: activeBaseURL,
                pin: config.pairingPIN,
                path: "/api/v2/index/delta?libraryId=\(encodedLib)&since=\(lastRev)"
            )
            let delta = try decoder.decode(EchoServerDeltaResponse.self, from: deltaData)
            if !delta.requiresShardSync {
                let trimmedRoot = source.path.hasSuffix("/") ? String(source.path.dropLast()) : source.path
                var byPath = Dictionary(uniqueKeysWithValues: existingTracks.map { ($0.filePath, $0) })
                var removed = 0
                for rel in delta.removedRelativePaths ?? [] {
                    let cleanRel = rel.hasPrefix("/") ? String(rel.dropFirst()) : rel
                    let fullPath = trimmedRoot.isEmpty ? cleanRel : "\(trimmedRoot)/\(cleanRel)"
                    if byPath.removeValue(forKey: fullPath) != nil {
                        removed += 1
                    }
                }
                var added = 0
                var updated = 0
                var newArtworkHashes = Set<String>()
                for rec in delta.upserted ?? [] {
                    let track = rec.toLocalTrack(sourceID: source.id, localMountRoot: source.path)
                    if byPath[track.filePath] != nil {
                        updated += 1
                    } else {
                        added += 1
                    }
                    byPath[track.filePath] = track
                    if let h = track.artworkHash, !h.isEmpty {
                        newArtworkHashes.insert(h)
                    }
                }
                let merged = Array(byPath.values)
                // Also include any previously-synced tracks whose thumbnail is still missing on disk!
                let allMissingCandidates = newArtworkHashes.union(merged.compactMap(\.artworkHash))
                let prefetched = await prefetchMissingArtwork(
                    hashes: allMissingCandidates,
                    artworkCache: artworkCache,
                    baseURL: activeBaseURL,
                    pin: config.pairingPIN
                )
                let edBundle = await fetchRemoteEditorialBundle(baseURL: activeBaseURL, pin: config.pairingPIN, expectedSHA256: manifest.editorialSha256)
                onProgress(IndexProgress(sourceName: source.name, scannedCount: merged.count, totalFound: merged.count, currentFile: "Delta synced rev #\(manifest.revision)", isComplete: true))
                return EchoServerSyncOutcome(
                    sourceID: source.id,
                    tracks: merged,
                    newRevision: manifest.revision,
                    shardChecksums: serverChecksums,
                    addedCount: added,
                    updatedCount: updated,
                    removedCount: removed,
                    downloadedShards: 0,
                    usedDelta: true,
                    artworkPrefetched: prefetched,
                    albumEditorial: edBundle?.albumEditorial ?? [],
                    artistEditorial: edBundle?.artistEditorial ?? []
                )
            }
        }

        // Sharded snapshot path: download only shards whose SHA-256 changed (or all shards on cold start)
        let localChecksums = existingTracks.isEmpty ? [:] : (source.cachedShardChecksums ?? [:])
        let shardsToFetch = manifest.shards.filter { localChecksums[String($0.shardId)] != $0.sha256 }
        let unchangedShardIDs = Set(manifest.shards.map(\.shardId)).subtracting(shardsToFetch.map(\.shardId))

        var tracksByShard: [Int: [Track]] = [:]
        // Preserve existing tracks that belong to unchanged shards using identical deterministic FNV-1a bucket
        if !unchangedShardIDs.isEmpty {
            let trimmedRoot = source.path.hasSuffix("/") ? String(source.path.dropLast()) : source.path
            let prefix = trimmedRoot.isEmpty ? "" : trimmedRoot + "/"
            for t in existingTracks {
                let rel = (!prefix.isEmpty && t.filePath.hasPrefix(prefix)) ? String(t.filePath.dropFirst(prefix.count)) : t.filePath
                let sid = Self.shardForRelativePath(rel, shardCount: manifest.shardCount)
                if unchangedShardIDs.contains(sid) {
                    tracksByShard[sid, default: []].append(t)
                }
            }
        }

        var fetchedCount = 0
        for shard in shardsToFetch {
            onProgress(IndexProgress(
                sourceName: source.name,
                scannedCount: fetchedCount,
                totalFound: shardsToFetch.count,
                currentFile: "Downloading shard \(shard.shardId + 1)/\(manifest.shardCount) (\(shard.compressedBytes / 1024) KB)..."
            ))
            let rawGZ = try await requestSingleBase(
                baseURL: activeBaseURL,
                pin: config.pairingPIN,
                path: "/api/v2/index/shards/\(encodedLib)/\(shard.shardId)?raw=1"
            )
            // Verify SHA-256 over compressed payload
            let digest = SHA256.hash(data: rawGZ).map { String(format: "%02x", $0) }.joined()
            guard digest == shard.sha256 else {
                throw NSError(domain: "EchoServer", code: 500, userInfo: [
                    NSLocalizedDescriptionKey: "Shard \(shard.shardId) checksum mismatch (expected \(shard.sha256.prefix(8)), got \(digest.prefix(8)))"
                ])
            }
            let ndjsonData = try Self.gunzip(rawGZ)
            var shardTracks: [Track] = []
            shardTracks.reserveCapacity(shard.trackCount)
            for line in ndjsonData.split(separator: UInt8(ascii: "\n")) where !line.isEmpty {
                if let rec = try? decoder.decode(EchoServerTrackRecord.self, from: Data(line)) {
                    shardTracks.append(rec.toLocalTrack(sourceID: source.id, localMountRoot: source.path))
                }
            }
            tracksByShard[shard.shardId] = shardTracks
            fetchedCount += 1
        }

        var allTracks: [Track] = []
        allTracks.reserveCapacity(manifest.trackCount)
        for sid in tracksByShard.keys.sorted() {
            if let list = tracksByShard[sid] {
                allTracks.append(contentsOf: list)
            }
        }

        let oldByPath = Dictionary(uniqueKeysWithValues: existingTracks.map { ($0.filePath, $0) })
        let newByPath = Dictionary(uniqueKeysWithValues: allTracks.map { ($0.filePath, $0) })
        var added = 0
        var updated = 0
        for (p, t) in newByPath {
            if let old = oldByPath[p] {
                if Self.trackMetadataDiffers(old, t) {
                    updated += 1
                }
            } else {
                added += 1
            }
        }
        let removed = oldByPath.keys.filter { newByPath[$0] == nil }.count

        let artHashes = Set(allTracks.compactMap(\.artworkHash))
        let prefetched = await prefetchMissingArtwork(
            hashes: artHashes,
            artworkCache: artworkCache,
            baseURL: activeBaseURL,
            pin: config.pairingPIN
        )

        let edBundle = await fetchRemoteEditorialBundle(baseURL: activeBaseURL, pin: config.pairingPIN, expectedSHA256: manifest.editorialSha256)

        onProgress(IndexProgress(sourceName: source.name, scannedCount: allTracks.count, totalFound: allTracks.count, currentFile: "Synced rev #\(manifest.revision)", isComplete: true))
        return EchoServerSyncOutcome(
            sourceID: source.id,
            tracks: allTracks,
            newRevision: manifest.revision,
            shardChecksums: serverChecksums,
            addedCount: added,
            updatedCount: updated,
            removedCount: removed,
            downloadedShards: shardsToFetch.count,
            usedDelta: false,
            artworkPrefetched: prefetched,
            albumEditorial: edBundle?.albumEditorial ?? [],
            artistEditorial: edBundle?.artistEditorial ?? []
        )
    }

    public func syncSharedState(config: EchoServerConfig, payload: EchoServerSharedStatePayload) async throws -> EchoServerSharedStatePayload {
        let body = try encoder.encode(payload)
        let (data, _) = try await requestWithFailover(config: config, path: "/api/v2/sync/state", method: "POST", body: body)
        return try decoder.decode(EchoServerSharedStatePayload.self, from: data)
    }

    public func fetchServerPartyEnvelope(config: EchoServerConfig) async throws -> WirelessPartyEnvelope {
        let (data, _) = try await requestWithFailover(config: config, path: "/api/v1/party/state")
        return try decoder.decode(WirelessPartyEnvelope.self, from: data)
    }

    public func setServerPartyActive(config: EchoServerConfig, active: Bool) async throws -> WirelessPartyEnvelope {
        let path = active ? "/api/party/session/start" : "/api/party/session/stop"
        let (data, _) = try await requestWithFailover(config: config, path: path, method: "POST", body: Data("{}".utf8))
        return try decoder.decode(WirelessPartyEnvelope.self, from: data)
    }

    public func sendServerPartyHostCommand(config: EchoServerConfig, command: [String: Any]) async throws {
        let body = try JSONSerialization.data(withJSONObject: command)
        _ = try await requestWithFailover(config: config, path: "/api/party/host/command", method: "POST", body: body)
    }

    public static func streamTrackURL(config: EchoServerConfig, trackID: String) -> URL? {
        guard let base = config.candidateBaseURLs.first else { return nil }
        let cleanPin = config.pairingPIN.trimmingCharacters(in: .whitespacesAndNewlines)
        let encoded = trackID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? trackID
        return URL(string: "\(base)/api/v1/catalog/track/\(encoded)?token=\(cleanPin)")
    }

    // MARK: - Batch Missing Artwork Prefetch (TAR pack) & Single On-Demand Fetch

    public func prefetchMissingArtwork(
        hashes: Set<String>,
        config: EchoServerConfig,
        artworkCache: ArtworkCache
    ) async -> Int {
        guard config.isConfigured, !hashes.isEmpty else { return 0 }
        let fm = FileManager.default
        let missing = hashes.filter { !$0.isEmpty && !fm.fileExists(atPath: artworkCache.thumbnailURL(for: $0).path) }
        guard !missing.isEmpty else { return 0 }
        for base in config.candidateBaseURLs {
            let saved = await prefetchMissingArtwork(
                hashes: missing,
                artworkCache: artworkCache,
                baseURL: base,
                pin: config.pairingPIN
            )
            if saved > 0 { return saved }
        }
        return 0
    }

    public func fetchSingleArtwork(
        hash: String,
        config: EchoServerConfig,
        artworkCache: ArtworkCache
    ) async -> Bool {
        guard config.isConfigured, !hash.isEmpty else { return false }
        let dst = artworkCache.thumbnailURL(for: hash)
        if FileManager.default.fileExists(atPath: dst.path) { return true }
        let encoded = hash.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? hash
        guard let (data, _) = try? await requestWithFailover(config: config, path: "/api/v1/artwork/\(encoded)"),
              !data.isEmpty else {
            return false
        }
        return (try? data.write(to: dst, options: .atomic)) != nil
    }

    private func prefetchMissingArtwork(
        hashes: Set<String>,
        artworkCache: ArtworkCache,
        baseURL: String,
        pin: String
    ) async -> Int {
        let fm = FileManager.default
        let missing = hashes.filter { !fm.fileExists(atPath: artworkCache.thumbnailURL(for: $0).path) }
        guard !missing.isEmpty else { return 0 }

        var saved = 0
        let list = Array(missing)
        let batchSize = 80
        var offset = 0
        while offset < list.count {
            let batch = Array(list[offset..<min(offset + batchSize, list.count)])
            offset += batchSize
            let reqBody = (try? JSONSerialization.data(withJSONObject: ["hashes": batch, "size": "thumb"])) ?? Data()
            if let tarData = try? await requestSingleBase(baseURL: baseURL, pin: pin, path: "/api/v2/artwork/batch", method: "POST", body: reqBody) {
                for (name, fileData) in Self.unpackTar(tarData) where name.hasSuffix("_thumb.jpg") {
                    let hash = String(name.dropLast("_thumb.jpg".count))
                    guard !hash.isEmpty else { continue }
                    let dst = artworkCache.thumbnailURL(for: hash)
                    if (try? fileData.write(to: dst, options: .atomic)) != nil {
                        saved += 1
                    }
                }
            }
        }
        return saved
    }

    // MARK: - Networking Internals

    private func requestWithFailover(
        config: EchoServerConfig,
        path: String,
        method: String = "GET",
        body: Data? = nil
    ) async throws -> (Data, String) {
        let bases = config.candidateBaseURLs
        guard !bases.isEmpty else {
            throw NSError(domain: "EchoServer", code: 400, userInfo: [NSLocalizedDescriptionKey: "No Echo Server URL configured"])
        }
        var lastError: Error = URLError(.cannotConnectToHost)
        for base in bases {
            do {
                let data = try await requestSingleBase(baseURL: base, pin: config.pairingPIN, path: path, method: method, body: body)
                return (data, base)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private func requestSingleBase(
        baseURL: String,
        pin: String,
        path: String,
        method: String = "GET",
        body: Data? = nil
    ) async throws -> Data {
        guard let url = URL(string: baseURL + path) else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue(pin.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "X-Echo-Token")
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 401 {
            throw NSError(domain: "EchoServer", code: 401, userInfo: [NSLocalizedDescriptionKey: "Invalid Echo Server Pairing PIN"])
        }
        guard (200...299).contains(http.statusCode) else {
            throw NSError(domain: "EchoServer", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "Echo Server returned HTTP \(http.statusCode)"])
        }
        return data
    }

    // MARK: - Deterministic Shard Hash + Pure-Swift Gzip Decompression & TAR Reader

    /// Returns true if any persisted audio tag, artwork, lyrics, or remote identity field changed between syncs.
    public static func trackMetadataDiffers(_ old: Track, _ new: Track) -> Bool {
        old.fileSize != new.fileSize
            || abs(old.modifiedAt.timeIntervalSince(new.modifiedAt)) >= 1.5
            || old.title != new.title
            || old.artist != new.artist
            || old.albumArtist != new.albumArtist
            || old.album != new.album
            || old.trackNumber != new.trackNumber
            || old.discNumber != new.discNumber
            || old.year != new.year
            || old.genre != new.genre
            || abs(old.duration - new.duration) >= 0.5
            || old.sampleRate != new.sampleRate
            || old.bitDepth != new.bitDepth
            || old.bitrate != new.bitrate
            || old.artworkHash != new.artworkHash
            || old.hasEmbeddedArtwork != new.hasEmbeddedArtwork
            || old.lyricsPath != new.lyricsPath
            || old.remoteTrackKey != new.remoteTrackKey
            || old.remoteEffectiveID != new.remoteEffectiveID
    }

    public static func shardForRelativePath(_ relPath: String, shardCount: Int) -> Int {
        guard shardCount > 1 else { return 0 }
        let nfc = relPath.precomposedStringWithCanonicalMapping
        var h: UInt64 = 14695981039346656037
        for b in nfc.utf8 {
            h ^= UInt64(b)
            h = h &* 1099511628211
        }
        return Int(h % UInt64(shardCount))
    }

    /// Decompresses RFC 1952 gzip payload using Apple's built-in `Compression` (raw DEFLATE) framework.
    public static func gunzip(_ data: Data) throws -> Data {
        guard data.count >= 18, data[0] == 0x1F, data[1] == 0x8B, data[2] == 0x08 else {
            throw NSError(domain: "EchoServer.Gzip", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid gzip header"])
        }
        let flags = data[3]
        var offset = 10
        if flags & 0x04 != 0 { // FEXTRA
            guard offset + 2 <= data.count else { throw URLError(.cannotDecodeContentData) }
            let xlen = Int(data[offset]) | (Int(data[offset + 1]) << 8)
            offset += 2 + xlen
        }
        if flags & 0x08 != 0 { // FNAME
            while offset < data.count && data[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 0x10 != 0 { // FCOMMENT
            while offset < data.count && data[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 0x02 != 0 { // FHCRC
            offset += 2
        }
        guard offset < data.count - 8 else {
            return Data()
        }

        let deflatePayload = data.subdata(in: offset..<(data.count - 8))
        var output = Data()
        let bufferSize = 65_536
        let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { dstBuffer.deallocate() }

        let streamPtr = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { streamPtr.deallocate() }
        var status = compression_stream_init(streamPtr, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        guard status != COMPRESSION_STATUS_ERROR else {
            throw NSError(domain: "EchoServer.Gzip", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to init DEFLATE stream"])
        }
        defer { compression_stream_destroy(streamPtr) }

        try deflatePayload.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
            streamPtr.pointee.src_ptr = base
            streamPtr.pointee.src_size = deflatePayload.count
            repeat {
                streamPtr.pointee.dst_ptr = dstBuffer
                streamPtr.pointee.dst_size = bufferSize
                status = compression_stream_process(streamPtr, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let written = bufferSize - streamPtr.pointee.dst_size
                if written > 0 {
                    output.append(dstBuffer, count: written)
                }
                if status == COMPRESSION_STATUS_ERROR {
                    throw NSError(domain: "EchoServer.Gzip", code: 3, userInfo: [NSLocalizedDescriptionKey: "Gzip decompression error"])
                }
            } while status == COMPRESSION_STATUS_OK
        }
        return output
    }

    /// Minimal POSIX ustar tar unpacker for batched artwork packs.
    public static func unpackTar(_ data: Data) -> [(name: String, data: Data)] {
        var out: [(String, Data)] = []
        var offset = 0
        while offset + 512 <= data.count {
            let header = data.subdata(in: offset..<(offset + 512))
            if header.allSatisfy({ $0 == 0 }) { break }
            let nameSlice = header[0..<100].prefix { $0 != 0 }
            let name = String(decoding: nameSlice, as: UTF8.self)
            let sizeSlice = header[124..<136].prefix { $0 != 0 && $0 != 32 }
            let sizeStr = String(decoding: sizeSlice, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let fileSize = Int(sizeStr, radix: 8) ?? 0
            offset += 512
            guard fileSize >= 0, offset + fileSize <= data.count else { break }
            if !name.isEmpty && fileSize > 0 {
                out.append((name, data.subdata(in: offset..<(offset + fileSize))))
            }
            let padded = ((fileSize + 511) / 512) * 512
            offset += padded
        }
        return out
    }
}
