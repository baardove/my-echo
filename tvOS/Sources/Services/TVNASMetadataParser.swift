import Foundation
import CryptoKit
import Compression

struct TVParsedNASHeader: Sendable {
    var title: String?
    var artist: String?
    var albumArtist: String?
    var album: String?
    var trackNumber: Int?
    var discNumber: Int?
    var year: Int?
    var genre: String?
    var duration: TimeInterval = 0
    var sampleRate: Int?
    var bitDepth: Int?
    var bitrate: Int?
    var hasEmbeddedArtwork: Bool = false
    var artworkData: Data?
}

struct TVDotMyEchoShardMeta: Codable, Sendable {
    var libraryId: String
    var shardId: Int
    var sha256: String
    var trackCount: Int
    var compressedBytes: Int64
    var uncompressedBytes: Int64
    var updatedAtRevision: Int
}

struct TVDotMyEchoManifest: Codable, Sendable {
    var serverName: String
    var libraryId: String
    var libraryName: String
    var revision: Int
    var shardCount: Int
    var trackCount: Int
    var shards: [TVDotMyEchoShardMeta]
}

struct TVDotMyEchoTrackRecord: Codable, Sendable {
    var trackKey: String
    var relativePath: String
    var fileName: String
    var fileSize: Int64
    var modifiedAt: Date
    var format: String
    var fileExtension: String
    var title: String
    var artist: String
    var albumArtist: String
    var album: String
    var trackNumber: Int?
    var discNumber: Int?
    var year: Int?
    var genre: String?
    var duration: TimeInterval
    var sampleRate: Int?
    var bitDepth: Int?
    var bitrate: Int?
    var artworkHash: String?
    var hasEmbeddedArtwork: Bool
}

enum TVNASMetadataParser {
    static func stableTrackID(forRelativePath path: String) -> String {
        let clean = normalizeRelativePath(path).precomposedStringWithCanonicalMapping
        let digest = SHA256.hash(data: Data(clean.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    static func normalizeRelativePath(_ raw: String) -> String {
        let unified = raw.replacingOccurrences(of: "\\", with: "/")
        let parts = unified.split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { $0 != "." }
        return parts.joined(separator: "/")
    }

    static func mimeType(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "flac": return "audio/flac"
        case "mp3": return "audio/mpeg"
        case "m4a", "alac", "mp4": return "audio/mp4"
        case "aac": return "audio/aac"
        case "wav": return "audio/wav"
        case "aiff", "aif": return "audio/aiff"
        case "caf": return "audio/x-caf"
        case "ogg": return "audio/ogg"
        case "opus": return "audio/opus"
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "webp": return "image/webp"
        default: return "application/octet-stream"
        }
    }

    static func formatName(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "flac": return "flac"
        case "alac": return "alac"
        case "m4a", "mp4": return "m4a"
        case "mp3": return "mp3"
        case "wav": return "wav"
        case "aiff", "aif": return "aiff"
        case "aac": return "aac"
        case "caf": return "caf"
        case "ogg": return "ogg"
        case "opus": return "opus"
        default: return ext.lowercased()
        }
    }

    // MARK: - Path Fallback Inference

    struct PathInference: Sendable {
        var title: String
        var artist: String
        var album: String
        var trackNumber: Int?
        var discNumber: Int?
        var year: Int?
    }

    static func inferFromRelativePath(_ relativePath: String) -> PathInference {
        let norm = normalizeRelativePath(relativePath)
        let components = norm.split(separator: "/").map(String.init)
        let fileName = components.last ?? norm
        let stem = (fileName as NSString).deletingPathExtension

        let (trackNum, discFromName, cleanTitle) = parseTrackFilename(stem)

        var folderComponents = components.dropLast().map { $0 }
        var discFromFolder: Int? = nil

        // Detect "Disc 1" / "CD 2" subfolder
        if let lastFolder = folderComponents.last,
           let parsedDisc = parseDiscFolder(lastFolder) {
            discFromFolder = parsedDisc
            folderComponents.removeLast()
        }

        let rawAlbumFolder = folderComponents.last ?? ""
        let rawArtistFolder = folderComponents.count >= 2 ? folderComponents[folderComponents.count - 2] : ""

        let (albumName, parsedYear) = parseAlbumFolderName(rawAlbumFolder)

        return PathInference(
            title: cleanTitle.isEmpty ? stem : cleanTitle,
            artist: rawArtistFolder.isEmpty ? "Unknown Artist" : rawArtistFolder,
            album: albumName.isEmpty ? (rawAlbumFolder.isEmpty ? "NAS Files" : rawAlbumFolder) : albumName,
            trackNumber: trackNum,
            discNumber: discFromName ?? discFromFolder,
            year: parsedYear
        )
    }

    private static func parseDiscFolder(_ name: String) -> Int? {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let prefixes = ["disc ", "disk ", "cd ", "disc", "disk", "cd"]
        for p in prefixes {
            if lower.hasPrefix(p) {
                let rem = lower.dropFirst(p.count).trimmingCharacters(in: .whitespaces)
                if let n = Int(rem), n > 0, n < 100 {
                    return n
                }
            }
        }
        return nil
    }

    private static func parseAlbumFolderName(_ folder: String) -> (String, Int?) {
        let trimmed = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", nil) }

        // Leading year: "1973 - Dark Side of the Moon" or "[1973] Dark Side"
        if let match = trimmed.range(of: #"^[\(\[]?((?:19|20)\d{2})[\)\]]?\s*[-–—._]\s*(.+)$"#, options: .regularExpression) {
            let str = String(trimmed[match])
            if let yrRange = str.range(of: #"(?:19|20)\d{2}"#, options: .regularExpression),
               let yr = Int(str[yrRange]) {
                let rest = str[yrRange.upperBound...]
                    .trimmingCharacters(in: CharacterSet(charactersIn: ")]-–—._ \t"))
                if !rest.isEmpty {
                    return (rest, yr)
                }
            }
        }

        // Trailing year: "Dark Side of the Moon (1973)" or "[1973]"
        if let yrMatch = trimmed.range(of: #"\s*[\(\[]((?:19|20)\d{2})[\)\]]\s*$"#, options: .regularExpression) {
            let suffix = String(trimmed[yrMatch])
            if let digits = suffix.range(of: #"(?:19|20)\d{2}"#, options: .regularExpression),
               let yr = Int(suffix[digits]) {
                let clean = String(trimmed[..<yrMatch.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty {
                    return (clean, yr)
                }
            }
        }

        return (trimmed, nil)
    }

    private static func parseTrackFilename(_ stem: String) -> (track: Int?, disc: Int?, title: String) {
        let trimmed = stem.trimmingCharacters(in: .whitespacesAndNewlines)
        // Pattern: "1-02 - Title" or "1-02 Title"
        if let dashIdx = trimmed.firstIndex(of: "-"),
           dashIdx > trimmed.startIndex,
           let dNum = Int(trimmed[..<dashIdx]), dNum > 0, dNum < 20 {
            let afterDash = trimmed[trimmed.index(after: dashIdx)...]
            var numChars = ""
            var idx = afterDash.startIndex
            while idx < afterDash.endIndex && afterDash[idx].isNumber && numChars.count < 3 {
                numChars.append(afterDash[idx])
                idx = afterDash.index(after: idx)
            }
            if let tNum = Int(numChars), !numChars.isEmpty {
                let remainder = afterDash[idx...].trimmingCharacters(in: CharacterSet(charactersIn: " .-_–—"))
                if !remainder.isEmpty {
                    return (tNum, dNum, remainder)
                }
            }
        }

        // Pattern: "01 - Title" / "01. Title" / "01 Title"
        var digits = ""
        var idx = trimmed.startIndex
        while idx < trimmed.endIndex && trimmed[idx].isNumber && digits.count < 3 {
            digits.append(trimmed[idx])
            idx = trimmed.index(after: idx)
        }
        if !digits.isEmpty, idx < trimmed.endIndex, let tNum = Int(digits) {
            let sep = trimmed[idx]
            if sep == " " || sep == "." || sep == "-" || sep == "_" {
                let rest = trimmed[idx...].trimmingCharacters(in: CharacterSet(charactersIn: " .-_–—"))
                if !rest.isEmpty {
                    return (tNum, nil, rest)
                }
            }
        }
        return (nil, nil, trimmed)
    }

    // MARK: - Build TVNASTrack from File Entry + Optional Header

    static func buildTrack(
        entry: TVFileServerEntry,
        parsed: TVParsedNASHeader? = nil,
        folderArtworkPath: String? = nil
    ) -> TVNASTrack {
        let fallback = inferFromRelativePath(entry.relativePath)
        let title = nonEmpty(parsed?.title) ?? fallback.title
        let artist = nonEmpty(parsed?.artist) ?? fallback.artist
        let albumArtist = nonEmpty(parsed?.albumArtist) ?? artist
        let album = nonEmpty(parsed?.album) ?? fallback.album
        let ext = entry.fileExtension
        return TVNASTrack(
            id: stableTrackID(forRelativePath: entry.relativePath),
            relativePath: normalizeRelativePath(entry.relativePath),
            fileName: entry.name,
            title: title,
            artist: artist,
            albumArtist: albumArtist,
            album: album,
            trackNumber: parsed?.trackNumber ?? fallback.trackNumber,
            discNumber: parsed?.discNumber ?? fallback.discNumber,
            year: parsed?.year ?? fallback.year,
            genre: nonEmpty(parsed?.genre),
            duration: parsed?.duration ?? 0,
            format: formatName(forExtension: ext),
            fileExtension: ext,
            sampleRate: parsed?.sampleRate,
            bitDepth: parsed?.bitDepth,
            bitrate: parsed?.bitrate,
            fileSize: entry.fileSize,
            modifiedAt: entry.modifiedAt ?? Date(),
            folderArtworkPath: folderArtworkPath,
            hasEmbeddedArtwork: parsed?.hasEmbeddedArtwork ?? false
        )
    }

    // MARK: - Header-Only Tag & Artwork Parsers (Zero Full-File Download)

    static func parseHeader(data: Data, fileExtension: String, extractArtwork: Bool = false) -> TVParsedNASHeader {
        switch fileExtension.lowercased() {
        case "flac":
            return parseFLACHeader(data: data, extractArtwork: extractArtwork)
        case "mp3":
            return parseID3v2Header(data: data, extractArtwork: extractArtwork)
        case "wav":
            return parseWAVHeader(data: data)
        case "m4a", "alac", "mp4":
            return parseMP4Header(data: data, extractArtwork: extractArtwork)
        default:
            if data.count >= 3 && data[0] == 0x49 && data[1] == 0x44 && data[2] == 0x33 {
                return parseID3v2Header(data: data, extractArtwork: extractArtwork)
            }
            return TVParsedNASHeader()
        }
    }

    static func parseFLACHeader(data: Data, extractArtwork: Bool = false) -> TVParsedNASHeader {
        var meta = TVParsedNASHeader()
        let bytes = [UInt8](data)
        guard bytes.count >= 8,
              bytes[0] == 0x66, bytes[1] == 0x4C, bytes[2] == 0x61, bytes[3] == 0x43 else { // "fLaC"
            return meta
        }
        var offset = 4
        var isLast = false
        while !isLast && offset + 4 <= bytes.count {
            let headerByte = bytes[offset]
            isLast = (headerByte & 0x80) != 0
            let blockType = headerByte & 0x7F
            let length = (Int(bytes[offset + 1]) << 16) | (Int(bytes[offset + 2]) << 8) | Int(bytes[offset + 3])
            offset += 4
            guard length >= 0 else { break }

            if blockType == 6 {
                meta.hasEmbeddedArtwork = true
            }

            if offset + length > bytes.count {
                // Header chunk truncated inside a large PICTURE or PADDING block — stop cleanly
                break
            }

            if blockType == 0 && length >= 18 {
                let b = bytes[offset..<(offset + 18)]
                let i = b.startIndex
                let sampleRate = (Int(b[i + 10]) << 12) | (Int(b[i + 11]) << 4) | (Int(b[i + 12]) >> 4)
                let bps = (((Int(b[i + 12]) & 0x01) << 4) | (Int(b[i + 13]) >> 4)) + 1
                let totalSamples = (UInt64(b[i + 13] & 0x0F) << 32)
                    | (UInt64(b[i + 14]) << 24)
                    | (UInt64(b[i + 15]) << 16)
                    | (UInt64(b[i + 16]) << 8)
                    | UInt64(b[i + 17])
                meta.sampleRate = sampleRate
                meta.bitDepth = bps
                if sampleRate > 0 && totalSamples > 0 {
                    meta.duration = Double(totalSamples) / Double(sampleRate)
                }
            } else if blockType == 4 {
                parseVorbisComments(Array(bytes[offset..<(offset + length)]), into: &meta)
            } else if blockType == 6 && extractArtwork {
                if let pic = parseFLACPicture(Array(bytes[offset..<(offset + length)])) {
                    if meta.artworkData == nil || pic.pictureType == 3 {
                        meta.artworkData = pic.data
                    }
                }
            }
            offset += length
        }
        return meta
    }

    private static func parseVorbisComments(_ bytes: [UInt8], into meta: inout TVParsedNASHeader) {
        var offset = 0
        guard offset + 4 <= bytes.count else { return }
        let vendorLen = readLE32(bytes, offset)
        offset += 4 + max(0, vendorLen)
        guard offset + 4 <= bytes.count else { return }
        let count = min(readLE32(bytes, offset), 512)
        offset += 4

        for _ in 0..<max(0, count) {
            guard offset + 4 <= bytes.count else { break }
            let len = readLE32(bytes, offset)
            offset += 4
            guard len >= 0, offset + len <= bytes.count else { break }
            if let str = String(bytes: bytes[offset..<(offset + len)], encoding: .utf8),
               let eq = str.firstIndex(of: "=") {
                let key = str[..<eq].uppercased()
                let value = String(str[str.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty else {
                    offset += len
                    continue
                }
                switch key {
                case "TITLE": meta.title = value
                case "ARTIST": meta.artist = value
                case "ALBUMARTIST", "ALBUM ARTIST": meta.albumArtist = value
                case "ALBUM": meta.album = value
                case "TRACKNUMBER": meta.trackNumber = parseTrackOrDiscInt(value)
                case "DISCNUMBER": meta.discNumber = parseTrackOrDiscInt(value)
                case "DATE", "YEAR", "ORIGINALDATE":
                    if meta.year == nil { meta.year = parseYearInt(value) }
                case "GENRE": meta.genre = value
                default: break
                }
            }
            offset += len
        }
    }

    private static func parseFLACPicture(_ bytes: [UInt8]) -> (pictureType: Int, data: Data)? {
        var offset = 0
        guard offset + 8 <= bytes.count else { return nil }
        let pictureType = readBE32(bytes, offset); offset += 4
        let mimeLen = readBE32(bytes, offset); offset += 4
        guard mimeLen >= 0, offset + mimeLen + 4 <= bytes.count else { return nil }
        offset += mimeLen
        let descLen = readBE32(bytes, offset); offset += 4
        guard descLen >= 0, offset + descLen + 20 <= bytes.count else { return nil }
        offset += descLen + 16 // skip width, height, depth, colors
        let dataLen = readBE32(bytes, offset); offset += 4
        guard dataLen > 0, offset + dataLen <= bytes.count else { return nil }
        return (pictureType, Data(bytes[offset..<(offset + dataLen)]))
    }

    static func parseID3v2Header(data: Data, extractArtwork: Bool = false) -> TVParsedNASHeader {
        var meta = TVParsedNASHeader()
        let bytes = [UInt8](data)
        guard bytes.count >= 10,
              bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 else { // "ID3"
            return meta
        }
        let majorVersion = bytes[3]
        guard majorVersion == 3 || majorVersion == 4 else { return meta }
        let flags = bytes[5]
        let tagSize = syncsafeInt(bytes[6], bytes[7], bytes[8], bytes[9])
        var offset = 10

        // Skip extended header if present
        if (flags & 0x40) != 0 && offset + 4 <= bytes.count {
            let extSize = majorVersion == 4
                ? syncsafeInt(bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3])
                : readBE32(bytes, offset)
            offset += max(4, extSize)
        }

        let end = min(bytes.count, 10 + tagSize)
        while offset + 10 <= end {
            if bytes[offset] == 0 { break } // padding
            guard let frameID = String(bytes: bytes[offset..<(offset + 4)], encoding: .ascii) else { break }
            let frameSize = majorVersion == 4
                ? syncsafeInt(bytes[offset + 4], bytes[offset + 5], bytes[offset + 6], bytes[offset + 7])
                : readBE32(bytes, offset + 4)
            offset += 10
            guard frameSize > 0 else { break }

            if frameID == "APIC" {
                meta.hasEmbeddedArtwork = true
            }
            if offset + frameSize > end { break }

            let payload = Array(bytes[offset..<(offset + frameSize)])
            switch frameID {
            case "TIT2": meta.title = decodeID3Text(payload)
            case "TPE1": meta.artist = decodeID3Text(payload)
            case "TPE2": meta.albumArtist = decodeID3Text(payload)
            case "TALB": meta.album = decodeID3Text(payload)
            case "TRCK":
                if let s = decodeID3Text(payload) { meta.trackNumber = parseTrackOrDiscInt(s) }
            case "TPOS":
                if let s = decodeID3Text(payload) { meta.discNumber = parseTrackOrDiscInt(s) }
            case "TYER", "TDRC":
                if meta.year == nil, let s = decodeID3Text(payload) { meta.year = parseYearInt(s) }
            case "TCON": meta.genre = decodeID3Text(payload)
            case "APIC":
                if extractArtwork, let img = extractID3APIC(payload) {
                    if meta.artworkData == nil {
                        meta.artworkData = img
                    }
                }
            default:
                break
            }
            offset += frameSize
        }
        return meta
    }

    private static func decodeID3Text(_ payload: [UInt8]) -> String? {
        guard payload.count >= 2 else { return nil }
        let encodingByte = payload[0]
        var content = Array(payload.dropFirst())
        while content.last == 0 { content.removeLast() }
        guard !content.isEmpty else { return nil }

        let decoded: String?
        switch encodingByte {
        case 0: decoded = String(bytes: content, encoding: .isoLatin1)
        case 1: decoded = String(bytes: content, encoding: .utf16)
        case 2: decoded = String(bytes: content, encoding: .utf16BigEndian)
        case 3: decoded = String(bytes: content, encoding: .utf8)
        default: decoded = String(bytes: content, encoding: .utf8)
        }
        return decoded?
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractID3APIC(_ payload: [UInt8]) -> Data? {
        guard payload.count > 4 else { return nil }
        let encoding = payload[0]
        var idx = 1
        // Null-terminated MIME string
        while idx < payload.count && payload[idx] != 0 { idx += 1 }
        idx += 1 // skip null
        guard idx < payload.count else { return nil }
        idx += 1 // skip picture type byte
        // Null-terminated description
        if encoding == 1 || encoding == 2 {
            while idx + 1 < payload.count {
                if payload[idx] == 0 && payload[idx + 1] == 0 {
                    idx += 2
                    break
                }
                idx += 2
            }
        } else {
            while idx < payload.count && payload[idx] != 0 { idx += 1 }
            idx += 1
        }
        guard idx < payload.count else { return nil }
        return Data(payload[idx...])
    }

    static func parseWAVHeader(data: Data) -> TVParsedNASHeader {
        var meta = TVParsedNASHeader()
        let bytes = [UInt8](data)
        guard bytes.count >= 44,
              String(bytes: bytes[0..<4], encoding: .ascii) == "RIFF",
              String(bytes: bytes[8..<12], encoding: .ascii) == "WAVE" else {
            return meta
        }
        var offset = 12
        var byteRate = 0
        while offset + 8 <= bytes.count {
            let chunkID = String(bytes: bytes[offset..<(offset + 4)], encoding: .ascii) ?? ""
            let chunkSize = readLE32(bytes, offset + 4)
            offset += 8
            guard chunkSize >= 0 else { break }
            if chunkID == "fmt " && offset + 16 <= bytes.count {
                meta.sampleRate = readLE32(bytes, offset + 4)
                byteRate = readLE32(bytes, offset + 8)
                meta.bitDepth = Int(bytes[offset + 14]) | (Int(bytes[offset + 15]) << 8)
            } else if chunkID == "data" && byteRate > 0 && chunkSize > 0 {
                meta.duration = Double(chunkSize) / Double(byteRate)
            }
            let advance = chunkSize + (chunkSize % 2)
            if advance <= 0 || offset + advance > bytes.count { break }
            offset += advance
        }
        return meta
    }

    static func parseMP4Header(data: Data, extractArtwork: Bool = false) -> TVParsedNASHeader {
        var meta = TVParsedNASHeader()
        let bytes = [UInt8](data)
        guard bytes.count >= 16 else { return meta }
        scanMP4Atoms(bytes, start: 0, end: bytes.count, into: &meta, extractArtwork: extractArtwork)
        return meta
    }

    private static func scanMP4Atoms(
        _ bytes: [UInt8],
        start: Int,
        end: Int,
        into meta: inout TVParsedNASHeader,
        extractArtwork: Bool
    ) {
        var offset = start
        while offset + 8 <= end {
            let size = readBE32(bytes, offset)
            guard size >= 8, offset + size <= end else { break }
            let typeBytes = Array(bytes[(offset + 4)..<(offset + 8)])
            let typeStr = String(bytes: typeBytes, encoding: .isoLatin1) ?? ""
            let bodyStart = offset + 8
            let bodyEnd = offset + size

            switch typeStr {
            case "moov", "udta", "ilst":
                scanMP4Atoms(bytes, start: bodyStart, end: bodyEnd, into: &meta, extractArtwork: extractArtwork)
            case "meta":
                // FullBox has 4 version/flags bytes before children
                if bodyStart + 4 <= bodyEnd {
                    scanMP4Atoms(bytes, start: bodyStart + 4, end: bodyEnd, into: &meta, extractArtwork: extractArtwork)
                }
            case "\u{00A9}nam":
                if let s = readMP4DataString(bytes, start: bodyStart, end: bodyEnd) { meta.title = s }
            case "\u{00A9}ART":
                if let s = readMP4DataString(bytes, start: bodyStart, end: bodyEnd) { meta.artist = s }
            case "aART":
                if let s = readMP4DataString(bytes, start: bodyStart, end: bodyEnd) { meta.albumArtist = s }
            case "\u{00A9}alb":
                if let s = readMP4DataString(bytes, start: bodyStart, end: bodyEnd) { meta.album = s }
            case "\u{00A9}day":
                if let s = readMP4DataString(bytes, start: bodyStart, end: bodyEnd) { meta.year = parseYearInt(s) }
            case "\u{00A9}gen":
                if let s = readMP4DataString(bytes, start: bodyStart, end: bodyEnd) { meta.genre = s }
            case "trkn":
                if let val = readMP4DataPayload(bytes, start: bodyStart, end: bodyEnd), val.count >= 4 {
                    let n = (Int(val[2]) << 8) | Int(val[3])
                    if n > 0 { meta.trackNumber = n }
                }
            case "disk":
                if let val = readMP4DataPayload(bytes, start: bodyStart, end: bodyEnd), val.count >= 4 {
                    let n = (Int(val[2]) << 8) | Int(val[3])
                    if n > 0 { meta.discNumber = n }
                }
            case "covr":
                meta.hasEmbeddedArtwork = true
                if extractArtwork, let val = readMP4DataPayload(bytes, start: bodyStart, end: bodyEnd), !val.isEmpty {
                    meta.artworkData = Data(val)
                }
            default:
                break
            }
            offset += size
        }
    }

    private static func readMP4DataPayload(_ bytes: [UInt8], start: Int, end: Int) -> [UInt8]? {
        var offset = start
        while offset + 16 <= end {
            let size = readBE32(bytes, offset)
            guard size >= 16, offset + size <= end else { break }
            let typeStr = String(bytes: bytes[(offset + 4)..<(offset + 8)], encoding: .ascii)
            if typeStr == "data" {
                return Array(bytes[(offset + 16)..<(offset + size)])
            }
            offset += size
        }
        return nil
    }

    private static func readMP4DataString(_ bytes: [UInt8], start: Int, end: Int) -> String? {
        guard let payload = readMP4DataPayload(bytes, start: start, end: end) else { return nil }
        return String(bytes: payload, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - `.myecho` Share Index Support (Gzip NDJSON Shards)

    static func makeISO8601Decoder() -> JSONDecoder {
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
    }

    static func parseDotMyEchoTracks(fromGzippedShard data: Data, basePathPrefix: String = "") throws -> [TVNASTrack] {
        let ndjson = try gunzip(data)
        let decoder = makeISO8601Decoder()
        let cleanPrefix = normalizeRelativePath(basePathPrefix)
        var out: [TVNASTrack] = []
        for line in ndjson.split(separator: UInt8(ascii: "\n")) where !line.isEmpty {
            guard let rec = try? decoder.decode(TVDotMyEchoTrackRecord.self, from: Data(line)) else { continue }
            let rel = normalizeRelativePath(rec.relativePath)
            let fullRel = cleanPrefix.isEmpty ? rel : "\(cleanPrefix)/\(rel)"
            let artPath: String? = rec.artworkHash.flatMap { hash in
                guard !hash.isEmpty else { return nil }
                let dotArt = ".myecho/artwork/\(hash).jpg"
                return cleanPrefix.isEmpty ? dotArt : "\(cleanPrefix)/\(dotArt)"
            }
            out.append(TVNASTrack(
                id: rec.trackKey.isEmpty ? stableTrackID(forRelativePath: fullRel) : rec.trackKey,
                relativePath: fullRel,
                fileName: rec.fileName,
                title: rec.title,
                artist: rec.artist,
                albumArtist: rec.albumArtist,
                album: rec.album,
                trackNumber: rec.trackNumber,
                discNumber: rec.discNumber,
                year: rec.year,
                genre: rec.genre,
                duration: rec.duration,
                format: rec.format,
                fileExtension: rec.fileExtension,
                sampleRate: rec.sampleRate,
                bitDepth: rec.bitDepth,
                bitrate: rec.bitrate,
                fileSize: rec.fileSize,
                modifiedAt: rec.modifiedAt,
                folderArtworkPath: artPath,
                hasEmbeddedArtwork: rec.hasEmbeddedArtwork
            ))
        }
        return out
    }

    static func gunzip(_ data: Data) throws -> Data {
        guard data.count >= 18, data[0] == 0x1F, data[1] == 0x8B, data[2] == 0x08 else {
            throw NSError(domain: "MyEchoTV.Gzip", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid gzip header"])
        }
        let flags = data[3]
        var offset = 10
        if flags & 0x04 != 0 {
            guard offset + 2 <= data.count else { throw URLError(.cannotDecodeContentData) }
            let xlen = Int(data[offset]) | (Int(data[offset + 1]) << 8)
            offset += 2 + xlen
        }
        if flags & 0x08 != 0 {
            while offset < data.count && data[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 0x10 != 0 {
            while offset < data.count && data[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 0x02 != 0 {
            offset += 2
        }
        guard offset < data.count - 8 else { return Data() }

        let deflatePayload = data.subdata(in: offset..<(data.count - 8))
        var output = Data()
        let bufferSize = 65_536
        let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { dstBuffer.deallocate() }

        let streamPtr = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { streamPtr.deallocate() }
        var status = compression_stream_init(streamPtr, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        guard status != COMPRESSION_STATUS_ERROR else {
            throw NSError(domain: "MyEchoTV.Gzip", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to init DEFLATE stream"])
        }
        defer { compression_stream_destroy(streamPtr) }

        try deflatePayload.withUnsafeBytes { rawBuf in
            guard let srcBase = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
            streamPtr.pointee.src_ptr = srcBase
            streamPtr.pointee.src_size = deflatePayload.count

            repeat {
                streamPtr.pointee.dst_ptr = dstBuffer
                streamPtr.pointee.dst_size = bufferSize
                status = compression_stream_process(streamPtr, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                switch status {
                case COMPRESSION_STATUS_OK, COMPRESSION_STATUS_END:
                    let written = bufferSize - streamPtr.pointee.dst_size
                    if written > 0 {
                        output.append(dstBuffer, count: written)
                    }
                default:
                    throw NSError(domain: "MyEchoTV.Gzip", code: 3, userInfo: [NSLocalizedDescriptionKey: "Gzip decompression failed"])
                }
            } while status == COMPRESSION_STATUS_OK
        }
        return output
    }

    // MARK: - Byte & Value Helpers

    private static func nonEmpty(_ value: String?) -> String? {
        guard let v = value?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return nil }
        return v
    }

    private static func readLE32(_ b: [UInt8], _ o: Int) -> Int {
        Int(b[o]) | (Int(b[o + 1]) << 8) | (Int(b[o + 2]) << 16) | (Int(b[o + 3]) << 24)
    }

    private static func readBE32(_ b: [UInt8], _ o: Int) -> Int {
        (Int(b[o]) << 24) | (Int(b[o + 1]) << 16) | (Int(b[o + 2]) << 8) | Int(b[o + 3])
    }

    private static func syncsafeInt(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) -> Int {
        (Int(b0 & 0x7F) << 21) | (Int(b1 & 0x7F) << 14) | (Int(b2 & 0x7F) << 7) | Int(b3 & 0x7F)
    }

    private static func parseTrackOrDiscInt(_ raw: String) -> Int? {
        let first = raw.split(separator: "/").first.map(String.init) ?? raw
        return Int(first.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func parseYearInt(_ raw: String) -> Int? {
        guard let match = raw.range(of: #"(?:19|20)\d{2}"#, options: .regularExpression) else { return nil }
        return Int(raw[match])
    }
}
