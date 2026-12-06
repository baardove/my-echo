import SwiftUI

// MARK: - NAS / File Server Home Shelves

struct TVNASHomeShelves: View {
    @Environment(TVEchoStore.self) private var store
    @Binding var selectedNASAlbum: TVNASAlbumGroup?

    var body: some View {
        if !store.fileServerConfig.isConfigured && store.nasAlbums.isEmpty {
            VStack(alignment: .leading, spacing: 20) {
                Text("Connect Your NAS or File Server")
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(EchoTVTheme.textPrimary)
                Text("Browse folders and stream lossless FLAC, ALAC, WAV, M4A & MP3 directly over SMB, WebDAV, or HTTP — no Mac or media server required.")
                    .font(.system(size: 22))
                    .foregroundStyle(EchoTVTheme.textSecondary)

                HStack(spacing: 18) {
                    Button {
                        store.selectedTab = .servers
                    } label: {
                        Label("Configure NAS / File Server", systemImage: "externaldrive.connected.to.line.below.fill")
                            .font(.system(size: 22, weight: .bold))
                            .padding(.horizontal, 28)
                            .padding(.vertical, 16)
                            .background(EchoTVTheme.hiResGold)
                            .foregroundStyle(Color.black)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(EchoTVButtonStyle(cornerRadius: 12, accent: EchoTVTheme.hiResGold))

                    if let first = store.discoveredFileServers.first {
                        Button {
                            store.selectDiscoveredFileServer(first)
                            store.selectedTab = .servers
                        } label: {
                            Label("Found: \(first.name) (\(first.host))", systemImage: first.protocolType.systemImage)
                                .font(.system(size: 20, weight: .semibold))
                                .padding(.horizontal, 24)
                                .padding(.vertical, 16)
                                .background(EchoTVTheme.surfaceElevated)
                                .foregroundStyle(EchoTVTheme.hiResGold)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(EchoTVButtonStyle(cornerRadius: 12, accent: EchoTVTheme.hiResGold))
                    }
                }
            }
            .padding(36)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(EchoTVTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 20))
        } else {
            // Quick Action Bar
            HStack(spacing: 18) {
                Button {
                    store.activeSource = .nas
                    store.selectedTab = .library
                    if store.nasBrowseEntries.isEmpty {
                        Task { await store.browseNASFolder("") }
                    }
                } label: {
                    Label("Browse Folders", systemImage: "folder.fill")
                        .font(.system(size: 20, weight: .bold))
                        .padding(.horizontal, 24)
                        .padding(.vertical, 14)
                        .background(EchoTVTheme.hiResGold)
                        .foregroundStyle(Color.black)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(EchoTVButtonStyle(cornerRadius: 12, accent: EchoTVTheme.hiResGold))

                if store.isScanningNAS {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(store.nasScanProgressText)
                            .font(.system(size: 17, design: .monospaced))
                            .foregroundStyle(EchoTVTheme.hiResGold)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(EchoTVTheme.surfaceElevated)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                } else {
                    Button {
                        Task { await store.scanNASLibrary() }
                    } label: {
                        Label(store.nasTracks.isEmpty ? "Scan Share into Library" : "Refresh NAS Index", systemImage: "arrow.triangle.2.circlepath")
                            .font(.system(size: 19, weight: .bold))
                            .padding(.horizontal, 24)
                            .padding(.vertical, 14)
                            .background(EchoTVTheme.surfaceElevated)
                            .foregroundStyle(EchoTVTheme.neoMint)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(EchoTVButtonStyle(cornerRadius: 12, accent: EchoTVTheme.hiResGold))
                }

                Spacer()

                Text(store.fileServerConfig.displayAddress)
                    .font(.system(size: 16, design: .monospaced))
                    .foregroundStyle(EchoTVTheme.textMuted)
                    .lineLimit(1)
            }

            // Recent / Indexed NAS Albums Shelf
            if !store.nasRecentAlbums.isEmpty {
                VStack(alignment: .leading, spacing: 20) {
                    TVSectionHeader(
                        eyebrow: store.fileServerConfig.protocolType.displayName,
                        title: "NAS Albums",
                        trailing: "\(store.nasAlbums.count) Albums · \(store.nasTracks.count) Tracks"
                    )
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 36) {
                            ForEach(store.nasRecentAlbums.prefix(24)) { album in
                                TVAlbumCardTile(
                                    title: album.title,
                                    subtitle: album.artist,
                                    year: album.year,
                                    artworkURL: store.nasArtworkURL(
                                        artworkPath: album.artworkPath,
                                        embeddedTrackPath: album.embeddedArtTrackPath
                                    )
                                ) {
                                    selectedNASAlbum = album
                                }
                            }
                        }
                        .padding(.vertical, 24)
                        .padding(.horizontal, 8)
                    }
                }
            }

            // Root NAS Folders Quick Shelf
            let folders = store.nasBrowseEntries.filter(\.isDirectory)
            if !folders.isEmpty {
                VStack(alignment: .leading, spacing: 18) {
                    TVSectionHeader(
                        eyebrow: "Direct File Browser",
                        title: "Folders on \(store.fileServerConfig.effectiveTitle)",
                        trailing: "\(folders.count) Folders"
                    )
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 22) {
                            ForEach(folders.prefix(30)) { folder in
                                Button {
                                    store.activeSource = .nas
                                    store.selectedTab = .library
                                    Task { await store.browseNASFolder(folder.relativePath) }
                                } label: {
                                    HStack(spacing: 14) {
                                        Image(systemName: "folder.fill")
                                            .font(.system(size: 30))
                                            .foregroundStyle(EchoTVTheme.hiResGold)
                                        Text(folder.name)
                                            .font(.system(size: 22, weight: .bold))
                                            .foregroundStyle(EchoTVTheme.textPrimary)
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 24)
                                    .padding(.vertical, 20)
                                    .background(EchoTVTheme.surface)
                                    .clipShape(RoundedRectangle(cornerRadius: 14))
                                }
                                .buttonStyle(EchoTVButtonStyle(cornerRadius: 14, accent: EchoTVTheme.hiResGold))
                            }
                        }
                        .padding(.vertical, 12)
                        .padding(.horizontal, 8)
                    }
                }
            }
        }
    }
}

// MARK: - Direct NAS Folder Browser

struct TVNASFolderBrowserView: View {
    @Environment(TVEchoStore.self) private var store

    var body: some View {
        let folders = store.nasBrowseEntries.filter(\.isDirectory)
        let audioFiles = store.nasBrowseEntries.filter(\.isAudioFile)
        let folderArtPath = TVFileServerClient.pickBestFolderArtwork(in: store.nasBrowseEntries)

        VStack(alignment: .leading, spacing: 22) {
            if !store.fileServerConfig.isConfigured {
                VStack(alignment: .leading, spacing: 18) {
                    Text("No NAS / File Server Configured")
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(EchoTVTheme.textPrimary)
                    Text("Add an SMB share, WebDAV URL, or HTTP file server in Servers to browse and play tracks directly from your NAS.")
                        .font(.system(size: 20))
                        .foregroundStyle(EchoTVTheme.textSecondary)
                    Button {
                        store.selectedTab = .servers
                    } label: {
                        Label("Open Server Settings", systemImage: "server.rack")
                            .font(.system(size: 20, weight: .bold))
                            .padding(.horizontal, 26)
                            .padding(.vertical, 14)
                            .background(EchoTVTheme.hiResGold)
                            .foregroundStyle(Color.black)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(EchoTVButtonStyle(cornerRadius: 12, accent: EchoTVTheme.hiResGold))
                }
                .padding(34)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(EchoTVTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 18))
            } else {
                // Path & Actions Bar
                HStack(spacing: 14) {
                    if !store.nasBrowsePath.isEmpty {
                        Button {
                            Task { await store.navigateNASUp() }
                        } label: {
                            Label("Up", systemImage: "arrow.up.left")
                                .font(.system(size: 18, weight: .bold))
                                .padding(.horizontal, 20)
                                .padding(.vertical, 12)
                                .background(EchoTVTheme.surfaceElevated)
                                .foregroundStyle(EchoTVTheme.hiResGold)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(EchoTVButtonStyle(cornerRadius: 10, accent: EchoTVTheme.hiResGold))

                        Button {
                            Task { await store.browseNASFolder("") }
                        } label: {
                            Label("Root", systemImage: "house.fill")
                                .font(.system(size: 18, weight: .bold))
                                .padding(.horizontal, 18)
                                .padding(.vertical, 12)
                                .background(EchoTVTheme.surfaceElevated)
                                .foregroundStyle(EchoTVTheme.textSecondary)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(EchoTVButtonStyle(cornerRadius: 10, accent: EchoTVTheme.hiResGold))
                    }

                    Text("/\(store.nasBrowsePath)")
                        .font(.system(size: 19, weight: .bold, design: .monospaced))
                        .foregroundStyle(EchoTVTheme.hiResGold)
                        .lineLimit(1)

                    Spacer()

                    if !audioFiles.isEmpty {
                        Button {
                            store.playCurrentNASFolder()
                        } label: {
                            Label(
                                store.libraryTapMode == .addToQueue ? "Queue Folder (\(audioFiles.count))" : "Play Folder (\(audioFiles.count))",
                                systemImage: store.libraryTapMode == .addToQueue ? "text.badge.plus" : "play.fill"
                            )
                            .font(.system(size: 18, weight: .bold))
                            .padding(.horizontal, 22)
                            .padding(.vertical, 12)
                            .background(store.libraryTapMode == .addToQueue ? EchoTVTheme.neoCyan : EchoTVTheme.hiResGold)
                            .foregroundStyle(Color.black)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(EchoTVButtonStyle(cornerRadius: 10, accent: EchoTVTheme.hiResGold))
                    }

                    Button {
                        Task { await store.browseNASFolder(store.nasBrowsePath) }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                            .font(.system(size: 18, weight: .semibold))
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                            .background(EchoTVTheme.surfaceElevated)
                            .foregroundStyle(EchoTVTheme.textPrimary)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(EchoTVButtonStyle(cornerRadius: 10, accent: EchoTVTheme.hiResGold))

                    if !store.isScanningNAS {
                        Button {
                            Task { await store.scanNASLibrary() }
                        } label: {
                            Label("Scan Library", systemImage: "square.stack.3d.up.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .padding(.horizontal, 18)
                                .padding(.vertical, 12)
                                .background(EchoTVTheme.surfaceElevated)
                                .foregroundStyle(EchoTVTheme.neoMint)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(EchoTVButtonStyle(cornerRadius: 10, accent: EchoTVTheme.neoMint))
                    }
                }

                if store.isScanningNAS && !store.nasScanProgressText.isEmpty {
                    HStack(spacing: 14) {
                        ProgressView()
                        Text(store.nasScanProgressText)
                            .font(.system(size: 17, design: .monospaced))
                            .foregroundStyle(EchoTVTheme.hiResGold)
                        Spacer()
                        Button("Cancel") { store.cancelNASScan() }
                            .font(.system(size: 16, weight: .bold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(EchoTVTheme.dangerCoral.opacity(0.25))
                            .foregroundStyle(EchoTVTheme.dangerCoral)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .buttonStyle(EchoTVButtonStyle(cornerRadius: 8, accent: EchoTVTheme.dangerCoral))
                    }
                    .padding(16)
                    .background(EchoTVTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }

                if let err = store.nasBrowseError {
                    Text(err)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(EchoTVTheme.dangerCoral)
                        .padding(20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(EchoTVTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                } else if store.isLoadingNASFolder {
                    ProgressView("Loading folder from \(store.fileServerConfig.effectiveTitle)...")
                        .padding(.vertical, 40)
                } else if folders.isEmpty && audioFiles.isEmpty {
                    Text("No folders or audio files found in /\(store.nasBrowsePath).")
                        .font(.system(size: 22))
                        .foregroundStyle(EchoTVTheme.textSecondary)
                        .padding(28)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(EchoTVTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                } else {
                    // Folder Header Preview (if folder has cover art and audio files)
                    if let artPath = folderArtPath, !audioFiles.isEmpty {
                        HStack(spacing: 22) {
                            TVArtworkView(url: store.nasArtworkURL(artworkPath: artPath), cornerRadius: 12)
                                .frame(width: 110, height: 110)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(store.nasBrowsePath.isEmpty ? store.fileServerConfig.effectiveTitle : (store.nasBrowsePath as NSString).lastPathComponent)
                                    .font(.system(size: 28, weight: .black))
                                    .foregroundStyle(EchoTVTheme.textPrimary)
                                Text("\(audioFiles.count) audio files · \(folders.count) subfolders")
                                    .font(.system(size: 17, design: .monospaced))
                                    .foregroundStyle(EchoTVTheme.hiResGold)
                            }
                            Spacer()
                        }
                        .padding(18)
                        .background(EchoTVTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                    }

                    // Subfolders List
                    if !folders.isEmpty {
                        LazyVStack(spacing: 10) {
                            ForEach(folders) { folder in
                                Button {
                                    Task { await store.browseNASFolder(folder.relativePath) }
                                } label: {
                                    HStack(spacing: 18) {
                                        Image(systemName: "folder.fill")
                                            .font(.system(size: 28))
                                            .foregroundStyle(EchoTVTheme.hiResGold)
                                            .frame(width: 44)
                                        Text(folder.name)
                                            .font(.system(size: 23, weight: .bold))
                                            .foregroundStyle(EchoTVTheme.textPrimary)
                                            .lineLimit(1)
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 18, weight: .bold))
                                            .foregroundStyle(EchoTVTheme.textMuted)
                                    }
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 16)
                                    .background(EchoTVTheme.surface)
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                }
                                .buttonStyle(EchoTVButtonStyle(cornerRadius: 12, accent: EchoTVTheme.hiResGold))
                            }
                        }
                    }

                    // Audio Files List
                    if !audioFiles.isEmpty {
                        LazyVStack(spacing: 10) {
                            ForEach(Array(audioFiles.enumerated()), id: \.element.id) { idx, file in
                                let inferred = TVNASMetadataParser.inferFromRelativePath(file.relativePath)
                                Button {
                                    store.handleCurrentNASFolderAudioTap(at: idx)
                                } label: {
                                    HStack(spacing: 18) {
                                        Text(inferred.trackNumber.map { String(format: "%02d", $0) } ?? String(format: "%02d", idx + 1))
                                            .font(.system(size: 18, weight: .bold, design: .monospaced))
                                            .foregroundStyle(EchoTVTheme.textMuted)
                                            .frame(width: 44, alignment: .trailing)

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(inferred.title)
                                                .font(.system(size: 22, weight: .bold))
                                                .foregroundStyle(EchoTVTheme.textPrimary)
                                                .lineLimit(1)
                                            Text(file.name)
                                                .font(.system(size: 15, design: .monospaced))
                                                .foregroundStyle(EchoTVTheme.textMuted)
                                                .lineLimit(1)
                                        }

                                        Spacer()

                                        if store.libraryTapMode == .addToQueue {
                                            Label("ADD TO QUEUE", systemImage: "text.badge.plus")
                                                .font(.system(size: 13, weight: .black, design: .monospaced))
                                                .padding(.horizontal, 12)
                                                .padding(.vertical, 6)
                                                .background(EchoTVTheme.neoCyan.opacity(0.18))
                                                .foregroundStyle(EchoTVTheme.neoCyan)
                                                .clipShape(Capsule())
                                        }

                                        Text(file.fileExtension.uppercased())
                                            .font(.system(size: 15, weight: .bold, design: .monospaced))
                                            .foregroundStyle(EchoTVTheme.hiResGold)

                                        if file.fileSize > 0 {
                                            Text(ByteCountFormatter.string(fromByteCount: file.fileSize, countStyle: .file))
                                                .font(.system(size: 16, design: .monospaced))
                                                .foregroundStyle(EchoTVTheme.textSecondary)
                                                .frame(width: 100, alignment: .trailing)
                                        }
                                    }
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 14)
                                    .background(EchoTVTheme.surface)
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                }
                                .buttonStyle(EchoTVButtonStyle(cornerRadius: 12, accent: EchoTVTheme.hiResGold))
                            }
                        }
                    }
                }
            }
        }
        .task {
            if store.fileServerConfig.isConfigured && store.nasBrowseEntries.isEmpty && !store.isLoadingNASFolder {
                await store.browseNASFolder(store.nasBrowsePath)
            }
        }
    }
}

// MARK: - NAS Indexed Tracks Section

struct TVNASTracksSectionView: View {
    @Environment(TVEchoStore.self) private var store
    @Binding var trackSearchQuery: String

    var body: some View {
        let trimmed = trackSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matchingTracks: [TVNASTrack] = {
            if trimmed.isEmpty {
                return Array(store.nasTracks.prefix(150))
            }
            return Array(store.nasTracks.filter {
                $0.title.lowercased().contains(trimmed)
                    || $0.artist.lowercased().contains(trimmed)
                    || $0.album.lowercased().contains(trimmed)
                    || $0.albumArtist.lowercased().contains(trimmed)
                    || $0.fileName.lowercased().contains(trimmed)
            }.prefix(200))
        }()

        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 16) {
                TextField("Search NAS tracks by title, artist, album, or filename...", text: $trackSearchQuery)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                if !trackSearchQuery.isEmpty {
                    Button("Clear") {
                        trackSearchQuery = ""
                    }
                    .font(.system(size: 18, weight: .bold))
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(EchoTVTheme.surfaceElevated)
                    .foregroundStyle(EchoTVTheme.textPrimary)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .buttonStyle(EchoTVButtonStyle(cornerRadius: 10, accent: EchoTVTheme.hiResGold))
                }

                Text(trimmed.isEmpty
                     ? "Showing \(matchingTracks.count) of \(store.nasTracks.count) tracks"
                     : "\(matchingTracks.count) matches")
                    .font(.system(size: 17, weight: .semibold, design: .monospaced))
                    .foregroundStyle(EchoTVTheme.textMuted)
            }

            if matchingTracks.isEmpty {
                VStack(alignment: .leading, spacing: 16) {
                    Text(store.nasTracks.isEmpty ? "No Indexed NAS Tracks Yet" : "No NAS tracks match \"\(trackSearchQuery)\".")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(EchoTVTheme.textPrimary)
                    if store.nasTracks.isEmpty && store.fileServerConfig.isConfigured {
                        Text("Run a library scan to index all tracks into Albums, Artists & Tracks, or use the Folders tab for instant browsing.")
                            .font(.system(size: 19))
                            .foregroundStyle(EchoTVTheme.textSecondary)
                        Button {
                            Task { await store.scanNASLibrary() }
                        } label: {
                            Label("Scan NAS Library Now", systemImage: "arrow.triangle.2.circlepath")
                                .font(.system(size: 20, weight: .bold))
                                .padding(.horizontal, 26)
                                .padding(.vertical, 14)
                                .background(EchoTVTheme.hiResGold)
                                .foregroundStyle(Color.black)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(EchoTVButtonStyle(cornerRadius: 12, accent: EchoTVTheme.hiResGold))
                    }
                }
                .padding(28)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(EchoTVTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 14))
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(Array(matchingTracks.enumerated()), id: \.element.id) { idx, track in
                        Button {
                            store.handleNASTrackTap(in: matchingTracks, at: idx)
                        } label: {
                            HStack(spacing: 18) {
                                TVArtworkView(
                                    url: store.nasArtworkURL(
                                        artworkPath: track.folderArtworkPath,
                                        embeddedTrackPath: track.folderArtworkPath == nil ? track.relativePath : nil
                                    ),
                                    cornerRadius: 8
                                )
                                .frame(width: 60, height: 60)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(track.title)
                                        .font(.system(size: 22, weight: .bold))
                                        .foregroundStyle(EchoTVTheme.textPrimary)
                                        .lineLimit(1)
                                    Text("\(track.artist) · \(track.effectiveAlbum)")
                                        .font(.system(size: 17))
                                        .foregroundStyle(EchoTVTheme.textSecondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if store.libraryTapMode == .addToQueue {
                                    Label("ADD TO QUEUE", systemImage: "text.badge.plus")
                                        .font(.system(size: 13, weight: .black, design: .monospaced))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(EchoTVTheme.neoCyan.opacity(0.18))
                                        .foregroundStyle(EchoTVTheme.neoCyan)
                                        .clipShape(Capsule())
                                }
                                Text(track.formatPrimaryLabel)
                                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                                    .foregroundStyle(track.isHiRes ? EchoTVTheme.hiResGold : EchoTVTheme.neoMint)
                                if track.duration > 0 {
                                    Text(TVFormatters.duration(track.duration))
                                        .font(.system(size: 18, design: .monospaced))
                                        .foregroundStyle(EchoTVTheme.textMuted)
                                        .frame(width: 84, alignment: .trailing)
                                }
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                            .background(EchoTVTheme.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(EchoTVButtonStyle(cornerRadius: 12, accent: EchoTVTheme.hiResGold))
                    }
                }
            }
        }
    }
}

// MARK: - NAS Album & Artist Detail Views

struct TVNASAlbumDetailView: View {
    @Environment(TVEchoStore.self) private var store
    let album: TVNASAlbumGroup

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                HStack(alignment: .top, spacing: 40) {
                    TVArtworkView(
                        url: store.nasArtworkURL(
                            artworkPath: album.artworkPath,
                            embeddedTrackPath: album.embeddedArtTrackPath
                        ),
                        cornerRadius: 18
                    )
                    .frame(width: 360, height: 360)

                    VStack(alignment: .leading, spacing: 16) {
                        Text("ALBUM · \(store.fileServerConfig.protocolType.displayName.uppercased())")
                            .font(.system(size: 16, weight: .bold, design: .monospaced))
                            .foregroundStyle(EchoTVTheme.hiResGold)
                        Text(album.title)
                            .font(.system(size: 46, weight: .black, design: .rounded))
                            .foregroundStyle(EchoTVTheme.textPrimary)
                        HStack(spacing: 12) {
                            Text(album.artist)
                                .font(.system(size: 28, weight: .semibold))
                                .foregroundStyle(EchoTVTheme.textSecondary)
                            if let year = album.year {
                                Text("· \(String(year))")
                                    .font(.system(size: 24, design: .monospaced))
                                    .foregroundStyle(EchoTVTheme.textMuted)
                            }
                        }

                        if let first = album.tracks.first {
                            TVQualityBadge(
                                primary: first.formatPrimaryLabel,
                                detail: first.formatDetailLabel,
                                isHiRes: first.isHiRes,
                                isLossless: first.isLossless
                            )
                        }

                        HStack(spacing: 18) {
                            Button {
                                if store.libraryTapMode == .addToQueue {
                                    store.enqueueNASTracks(album.tracks, label: album.title)
                                } else {
                                    store.playNASAlbum(album, startingAt: 0)
                                }
                            } label: {
                                Label(
                                    store.libraryTapMode == .addToQueue ? "Add Album to Queue" : "Play on Apple TV",
                                    systemImage: store.libraryTapMode == .addToQueue ? "text.badge.plus" : "play.fill"
                                )
                                .font(.system(size: 22, weight: .bold))
                                .padding(.horizontal, 28)
                                .padding(.vertical, 14)
                                .background(store.libraryTapMode == .addToQueue ? EchoTVTheme.neoCyan : EchoTVTheme.hiResGold)
                                .foregroundStyle(Color.black)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(EchoTVButtonStyle(cornerRadius: 12, accent: EchoTVTheme.hiResGold))

                            Spacer()

                            TVLibraryModeToggle()
                        }
                        .padding(.top, 8)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                LazyVStack(spacing: 12) {
                    ForEach(Array(album.tracks.enumerated()), id: \.element.id) { idx, track in
                        Button {
                            store.handleNASTrackTap(in: album.tracks, at: idx)
                        } label: {
                            HStack(spacing: 20) {
                                Text(track.trackNumber.map { String(format: "%02d", $0) } ?? String(format: "%02d", idx + 1))
                                    .font(.system(size: 19, weight: .bold, design: .monospaced))
                                    .foregroundStyle(EchoTVTheme.textMuted)
                                    .frame(width: 48, alignment: .trailing)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(track.title)
                                        .font(.system(size: 23, weight: .bold))
                                        .foregroundStyle(EchoTVTheme.textPrimary)
                                    if track.artist.lowercased() != album.artist.lowercased() {
                                        Text(track.artist)
                                            .font(.system(size: 17))
                                            .foregroundStyle(EchoTVTheme.textSecondary)
                                    }
                                }

                                Spacer()

                                if store.libraryTapMode == .addToQueue {
                                    Label("ADD TO QUEUE", systemImage: "text.badge.plus")
                                        .font(.system(size: 13, weight: .black, design: .monospaced))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(EchoTVTheme.neoCyan.opacity(0.18))
                                        .foregroundStyle(EchoTVTheme.neoCyan)
                                        .clipShape(Capsule())
                                }

                                Text(track.formatPrimaryLabel)
                                    .font(.system(size: 15, weight: .bold, design: .monospaced))
                                    .foregroundStyle(track.isHiRes ? EchoTVTheme.hiResGold : EchoTVTheme.neoMint)

                                if track.duration > 0 {
                                    Text(TVFormatters.duration(track.duration))
                                        .font(.system(size: 19, design: .monospaced))
                                        .foregroundStyle(EchoTVTheme.textSecondary)
                                        .frame(width: 90, alignment: .trailing)
                                }
                            }
                            .padding(.horizontal, 24)
                            .padding(.vertical, 16)
                            .background(EchoTVTheme.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(EchoTVButtonStyle(cornerRadius: 12, accent: EchoTVTheme.hiResGold))
                    }
                }
            }
            .padding(.horizontal, 60)
            .padding(.vertical, 40)
        }
        .background(EchoTVTheme.canvas)
    }
}

struct TVNASArtistDetailView: View {
    @Environment(TVEchoStore.self) private var store
    let artist: TVNASArtistGroup
    @State private var selectedAlbum: TVNASAlbumGroup?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                TVSectionHeader(
                    eyebrow: "NAS Artist",
                    title: artist.name,
                    trailing: "\(artist.albums.count) Albums · \(artist.trackCount) Tracks"
                )

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 270, maximum: 300), spacing: 36)], spacing: 36) {
                    ForEach(artist.albums) { alb in
                        TVAlbumCardTile(
                            title: alb.title,
                            subtitle: alb.artist,
                            year: alb.year,
                            artworkURL: store.nasArtworkURL(
                                artworkPath: alb.artworkPath,
                                embeddedTrackPath: alb.embeddedArtTrackPath
                            )
                        ) {
                            selectedAlbum = alb
                        }
                    }
                }
            }
            .padding(.horizontal, 60)
            .padding(.vertical, 40)
        }
        .background(EchoTVTheme.canvas)
        .navigationDestination(item: $selectedAlbum) { TVNASAlbumDetailView(album: $0) }
    }
}
