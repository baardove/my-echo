import SwiftUI

struct TVServersView: View {
    @Environment(TVEchoStore.self) private var store

    var body: some View {
        @Bindable var bindableStore = store

        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                TVSectionHeader(
                    eyebrow: "Connections & Pairing",
                    title: "My Echo Mac · NAS / File Server · Navidrome"
                )

                // 1. My Echo Server (Unraid Docker) or My Echo on Mac (Bonjour + 6-Digit PIN)
                VStack(alignment: .leading, spacing: 20) {
                    HStack {
                        Label(
                            store.isConnectedToEchoServer
                                ? "My Echo Server (Unraid Docker · Independent)"
                                : "My Echo Server (Unraid Docker or Mac)",
                            systemImage: store.isConnectedToEchoServer ? "server.rack" : "laptopcomputer"
                        )
                            .font(.system(size: 28, weight: .black))
                            .foregroundStyle(EchoTVTheme.neoMint)
                        Spacer()
                        Text(store.isConnectedToMac ? (store.isConnectedToEchoServer ? "ECHO SERVER" : "MAC CONNECTED") : "DISCONNECTED")
                            .font(.system(size: 16, weight: .black, design: .monospaced))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background((store.isConnectedToMac ? EchoTVTheme.neoMint : EchoTVTheme.textMuted).opacity(0.2))
                            .foregroundStyle(store.isConnectedToMac ? EchoTVTheme.neoMint : EchoTVTheme.textSecondary)
                            .clipShape(Capsule())
                    }

                    if !store.discoveredMacs.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("AUTO-DISCOVERED ON LOCAL NETWORK (BONJOUR)")
                                .font(.system(size: 15, weight: .bold, design: .monospaced))
                                .foregroundStyle(EchoTVTheme.neoCyan)
                            HStack(spacing: 16) {
                                ForEach(store.discoveredMacs) { srv in
                                    Button {
                                        store.selectDiscoveredMac(srv)
                                    } label: {
                                        HStack(spacing: 12) {
                                            Image(systemName: "bonjour")
                                                .foregroundStyle(EchoTVTheme.neoMint)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(srv.name)
                                                    .font(.system(size: 20, weight: .bold))
                                                Text("\(srv.host):\(srv.port)")
                                                    .font(.system(size: 15, design: .monospaced))
                                                    .foregroundStyle(EchoTVTheme.textSecondary)
                                            }
                                        }
                                        .padding(.horizontal, 22)
                                        .padding(.vertical, 14)
                                        .background(EchoTVTheme.surfaceElevated)
                                        .clipShape(RoundedRectangle(cornerRadius: 12))
                                    }
                                    .buttonStyle(EchoTVButtonStyle())
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 24) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Mac Server URL (LAN or Tailscale)")
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(EchoTVTheme.textSecondary)
                                TextField("http://192.168.1.50:48721", text: $bindableStore.macServerURL)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                            }

                            VStack(alignment: .leading, spacing: 6) {
                                Text("6-Digit Pairing PIN (from Mac Settings)")
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(EchoTVTheme.textSecondary)
                                TextField("123456", text: $bindableStore.pairingPIN)
                                    .keyboardType(.numberPad)
                            }
                            .frame(maxWidth: 420)
                        }

                        HStack(spacing: 16) {
                            Button {
                                store.saveMacSettings()
                                Task { await store.refreshMacCatalog() }
                            } label: {
                                Label(store.isLoadingMacCatalog ? "Connecting..." : "Connect & Load Full Library", systemImage: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 21, weight: .bold))
                                    .padding(.horizontal, 28)
                                    .padding(.vertical, 14)
                                    .background(EchoTVTheme.neoMint)
                                    .foregroundStyle(Color.black)
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(EchoTVButtonStyle())

                            Button {
                                store.macServerURL = TVEchoStore.presetUnraidEchoServerTailscaleURL
                                store.saveMacSettings()
                                Task { await store.refreshMacCatalog() }
                            } label: {
                                Text("Use Unraid Echo Server")
                                    .font(.system(size: 19, weight: .semibold))
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 14)
                                    .background(EchoTVTheme.surfaceElevated)
                                    .foregroundStyle(EchoTVTheme.neoMint)
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(EchoTVButtonStyle())

                            Button {
                                store.macServerURL = store.macTailscaleURL
                                store.saveMacSettings()
                                Task { await store.refreshMacCatalog() }
                            } label: {
                                Text("Use Mac Tailscale URL")
                                    .font(.system(size: 19, weight: .semibold))
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 14)
                                    .background(EchoTVTheme.surfaceElevated)
                                    .foregroundStyle(EchoTVTheme.neoCyan)
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(EchoTVButtonStyle())
                        }

                        Text(store.macStatusText)
                            .font(.system(size: 18, design: .monospaced))
                            .foregroundStyle(EchoTVTheme.textSecondary)

                        if let err = store.macError {
                            Text(err)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(EchoTVTheme.dangerCoral)
                        }
                    }
                }
                .padding(32)
                .background(EchoTVTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 20))

                // 2. Direct NAS / File Server (SMB2/3, WebDAV & HTTP Directory)
                VStack(alignment: .leading, spacing: 20) {
                    HStack {
                        Label("NAS / File Server (SMB · WebDAV · HTTP)", systemImage: "externaldrive.connected.to.line.below.fill")
                            .font(.system(size: 28, weight: .black))
                            .foregroundStyle(EchoTVTheme.hiResGold)
                        Spacer()
                        Text(store.isConnectedToNAS ? "NAS CONNECTED" : (store.fileServerConfig.isConfigured ? "CONFIGURED" : "NOT SET"))
                            .font(.system(size: 16, weight: .black, design: .monospaced))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background((store.isConnectedToNAS ? EchoTVTheme.hiResGold : EchoTVTheme.textMuted).opacity(0.2))
                            .foregroundStyle(store.isConnectedToNAS ? EchoTVTheme.hiResGold : EchoTVTheme.textSecondary)
                            .clipShape(Capsule())
                    }

                    Text("Fetch and stream FLAC, ALAC, WAV, AIFF, M4A & MP3 directly from your NAS or file server without running My Echo on Mac. Shares containing a .myecho index load instantaneously.")
                        .font(.system(size: 18))
                        .foregroundStyle(EchoTVTheme.textSecondary)

                    if !store.discoveredFileServers.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("AUTO-DISCOVERED NAS / FILE SERVERS ON LAN (BONJOUR)")
                                .font(.system(size: 15, weight: .bold, design: .monospaced))
                                .foregroundStyle(EchoTVTheme.hiResGold)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 16) {
                                    ForEach(store.discoveredFileServers) { srv in
                                        Button {
                                            store.selectDiscoveredFileServer(srv)
                                        } label: {
                                            HStack(spacing: 12) {
                                                Image(systemName: srv.protocolType.systemImage)
                                                    .foregroundStyle(EchoTVTheme.hiResGold)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(srv.name)
                                                        .font(.system(size: 20, weight: .bold))
                                                    Text("\(srv.protocolType.displayName) · \(srv.host):\(srv.port)")
                                                        .font(.system(size: 15, design: .monospaced))
                                                        .foregroundStyle(EchoTVTheme.textSecondary)
                                                }
                                            }
                                            .padding(.horizontal, 22)
                                            .padding(.vertical, 14)
                                            .background(EchoTVTheme.surfaceElevated)
                                            .clipShape(RoundedRectangle(cornerRadius: 12))
                                        }
                                        .buttonStyle(EchoTVButtonStyle(cornerRadius: 12, accent: EchoTVTheme.hiResGold))
                                    }
                                }
                            }
                        }
                    }

                    // Protocol Selector
                    HStack(spacing: 14) {
                        Text("Protocol:")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(EchoTVTheme.textSecondary)
                        ForEach(TVFileServerProtocol.allCases) { proto in
                            let selected = store.fileServerConfig.protocolType == proto
                            Button {
                                store.fileServerConfig.protocolType = proto
                                store.saveFileServerSettings()
                            } label: {
                                Label(proto.displayName, systemImage: proto.systemImage)
                                    .font(.system(size: 17, weight: .bold))
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 10)
                                    .background(selected ? EchoTVTheme.hiResGold : EchoTVTheme.surfaceElevated)
                                    .foregroundStyle(selected ? Color.black : EchoTVTheme.textPrimary)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(EchoTVButtonStyle(cornerRadius: 10, accent: EchoTVTheme.hiResGold))
                        }

                        Spacer()

                        Button {
                            store.fileServerConfig.readEmbeddedTagsOnScan.toggle()
                            store.saveFileServerSettings()
                        } label: {
                            Label(
                                store.fileServerConfig.readEmbeddedTagsOnScan ? "Read Audio Tags: ON" : "Read Audio Tags: FAST PATH",
                                systemImage: store.fileServerConfig.readEmbeddedTagsOnScan ? "tag.fill" : "bolt.fill"
                            )
                            .font(.system(size: 16, weight: .bold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(EchoTVTheme.surfaceElevated)
                            .foregroundStyle(store.fileServerConfig.readEmbeddedTagsOnScan ? EchoTVTheme.neoMint : EchoTVTheme.textSecondary)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(EchoTVButtonStyle(cornerRadius: 10, accent: EchoTVTheme.hiResGold))
                    }

                    // Host / Share / Subfolder Inputs
                    HStack(spacing: 24) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(store.fileServerConfig.protocolType == .smb ? "NAS IP or Hostname" : "File Server URL (http:// or https://)")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(EchoTVTheme.textSecondary)
                            TextField(
                                store.fileServerConfig.protocolType == .smb ? "192.168.1.10 or tower.local" : "http://192.168.1.10:8080/music",
                                text: $bindableStore.fileServerConfig.host
                            )
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        }

                        if store.fileServerConfig.protocolType == .smb {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("SMB Share Name")
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(EchoTVTheme.textSecondary)
                                TextField("music", text: $bindableStore.fileServerConfig.shareName)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                            }
                            .frame(maxWidth: 340)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Subfolder (Optional)")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(EchoTVTheme.textSecondary)
                            TextField("FLAC/Albums", text: $bindableStore.fileServerConfig.basePath)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        .frame(maxWidth: 360)
                    }

                    // Credentials Row
                    HStack(spacing: 24) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Username (blank for Guest)")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(EchoTVTheme.textSecondary)
                            TextField("guest", text: $bindableStore.fileServerConfig.username)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Password (optional)")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(EchoTVTheme.textSecondary)
                            SecureField("password", text: $bindableStore.fileServerConfig.password)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Display Name (optional)")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(EchoTVTheme.textSecondary)
                            TextField("Unraid NAS", text: $bindableStore.fileServerConfig.serverName)
                                .autocorrectionDisabled()
                        }
                    }

                    // Discovered SMB Shares Picker
                    if store.fileServerConfig.protocolType == .smb && !store.availableSMBShares.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("AVAILABLE SMB SHARES ON \(store.fileServerConfig.cleanHost.uppercased())")
                                .font(.system(size: 14, weight: .bold, design: .monospaced))
                                .foregroundStyle(EchoTVTheme.neoCyan)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 12) {
                                    ForEach(store.availableSMBShares, id: \.self) { share in
                                        let isSelected = store.fileServerConfig.cleanShare.caseInsensitiveCompare(share) == .orderedSame
                                        Button {
                                            store.fileServerConfig.shareName = share
                                            store.saveFileServerSettings()
                                            store.showToast("Selected share /\(share)")
                                        } label: {
                                            Label(share, systemImage: "folder.fill")
                                                .font(.system(size: 17, weight: .bold))
                                                .padding(.horizontal, 18)
                                                .padding(.vertical, 10)
                                                .background(isSelected ? EchoTVTheme.hiResGold : EchoTVTheme.surfaceElevated)
                                                .foregroundStyle(isSelected ? Color.black : EchoTVTheme.textPrimary)
                                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                        }
                                        .buttonStyle(EchoTVButtonStyle(cornerRadius: 10, accent: EchoTVTheme.hiResGold))
                                    }
                                }
                            }
                        }
                    }

                    // Action Buttons
                    HStack(spacing: 16) {
                        Button {
                            Task { await store.testAndConnectNAS() }
                        } label: {
                            Label("Connect & Load NAS", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 21, weight: .bold))
                                .padding(.horizontal, 28)
                                .padding(.vertical, 14)
                                .background(EchoTVTheme.hiResGold)
                                .foregroundStyle(Color.black)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(EchoTVButtonStyle(cornerRadius: 12, accent: EchoTVTheme.hiResGold))

                        if store.fileServerConfig.protocolType == .smb {
                            Button {
                                store.saveFileServerSettings()
                                Task { await store.loadSMBShares() }
                            } label: {
                                Label(store.isLoadingSMBShares ? "Listing Shares..." : "List SMB Shares", systemImage: "list.bullet.rectangle")
                                    .font(.system(size: 19, weight: .semibold))
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 14)
                                    .background(EchoTVTheme.surfaceElevated)
                                    .foregroundStyle(EchoTVTheme.hiResGold)
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(EchoTVButtonStyle(cornerRadius: 12, accent: EchoTVTheme.hiResGold))
                        }

                        if store.isScanningNAS {
                            Button {
                                store.cancelNASScan()
                            } label: {
                                Label("Cancel Scan", systemImage: "xmark.circle.fill")
                                    .font(.system(size: 19, weight: .bold))
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 14)
                                    .background(EchoTVTheme.dangerCoral.opacity(0.25))
                                    .foregroundStyle(EchoTVTheme.dangerCoral)
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(EchoTVButtonStyle(cornerRadius: 12, accent: EchoTVTheme.dangerCoral))
                        } else if store.fileServerConfig.isConfigured {
                            Button {
                                Task { await store.scanNASLibrary() }
                            } label: {
                                Label("Scan / Refresh Library", systemImage: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 19, weight: .semibold))
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 14)
                                    .background(EchoTVTheme.surfaceElevated)
                                    .foregroundStyle(EchoTVTheme.neoMint)
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(EchoTVButtonStyle(cornerRadius: 12, accent: EchoTVTheme.hiResGold))

                            Button {
                                store.activeSource = .nas
                                store.selectedTab = .library
                                if store.nasBrowseEntries.isEmpty {
                                    Task { await store.browseNASFolder("") }
                                }
                            } label: {
                                Label("Browse NAS", systemImage: "folder.fill")
                                    .font(.system(size: 19, weight: .semibold))
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 14)
                                    .background(EchoTVTheme.surfaceElevated)
                                    .foregroundStyle(EchoTVTheme.neoCyan)
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(EchoTVButtonStyle(cornerRadius: 12, accent: EchoTVTheme.hiResGold))
                        }
                    }

                    if store.isScanningNAS && !store.nasScanProgressText.isEmpty {
                        HStack(spacing: 14) {
                            ProgressView()
                            Text(store.nasScanProgressText)
                                .font(.system(size: 17, design: .monospaced))
                                .foregroundStyle(EchoTVTheme.hiResGold)
                                .lineLimit(1)
                        }
                    }

                    if let status = store.nasStatusText {
                        Text(status)
                            .font(.system(size: 18, design: .monospaced))
                            .foregroundStyle(EchoTVTheme.neoMint)
                    }

                    if let err = store.nasError {
                        Text(err)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(EchoTVTheme.dangerCoral)
                    }
                }
                .padding(32)
                .background(EchoTVTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 20))

                // 3. Navidrome / OpenSubsonic Direct NAS Streaming
                VStack(alignment: .leading, spacing: 20) {
                    Label("Navidrome / OpenSubsonic (Direct NAS Streaming)", systemImage: "dot.radiowaves.left.and.right")
                        .font(.system(size: 28, weight: .black))
                        .foregroundStyle(EchoTVTheme.neoCyan)

                    HStack(spacing: 24) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Navidrome Server URL")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(EchoTVTheme.textSecondary)
                            TextField("http://192.168.0.10:4533", text: $bindableStore.navidromeConfig.serverURL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Username")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(EchoTVTheme.textSecondary)
                            TextField("username", text: $bindableStore.navidromeConfig.username)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Password")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(EchoTVTheme.textSecondary)
                            SecureField("password", text: $bindableStore.navidromeConfig.password)
                        }
                    }

                    // Stream Quality Selector
                    HStack(spacing: 14) {
                        Text("Stream Quality:")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(EchoTVTheme.textSecondary)
                        ForEach(TVNavidromeStreamQuality.allCases) { q in
                            let selected = store.navidromeConfig.streamQuality == q
                            Button(q.displayName) {
                                store.navidromeConfig.streamQuality = q
                                store.saveNavidromeSettings()
                            }
                            .font(.system(size: 16, weight: .bold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(selected ? EchoTVTheme.neoCyan : EchoTVTheme.surfaceElevated)
                            .foregroundStyle(selected ? Color.black : EchoTVTheme.textPrimary)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .buttonStyle(EchoTVButtonStyle())
                        }
                    }

                    HStack(spacing: 16) {
                        Button {
                            store.saveNavidromeSettings()
                            Task { await store.testNavidromeConnection() }
                        } label: {
                            Label("Test & Connect Navidrome", systemImage: "checkmark.shield.fill")
                                .font(.system(size: 21, weight: .bold))
                                .padding(.horizontal, 28)
                                .padding(.vertical, 14)
                                .background(EchoTVTheme.neoCyan)
                                .foregroundStyle(Color.black)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(EchoTVButtonStyle())

                        if let status = store.navidromeStatusText {
                            Text(status)
                                .font(.system(size: 18, design: .monospaced))
                                .foregroundStyle(EchoTVTheme.neoMint)
                        }
                    }

                    if let err = store.navidromeError {
                        Text(err)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(EchoTVTheme.dangerCoral)
                    }
                }
                .padding(32)
                .background(EchoTVTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 20))

                // 3. Optional Standalone Party Mode URL
                VStack(alignment: .leading, spacing: 14) {
                    Label("Standalone Party Mode Display URL (Optional)", systemImage: "sparkles.tv.fill")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(EchoTVTheme.partyMagenta)
                    Text("When paired with My Echo on Mac above, Party TV connects automatically. You can also paste a direct Party Mode URL here (e.g. http://192.168.1.50:53333) to run the TV display without entering a PIN.")
                        .font(.system(size: 18))
                        .foregroundStyle(EchoTVTheme.textSecondary)
                    HStack(spacing: 16) {
                        TextField("http://192.168.1.50:53333", text: $bindableStore.standalonePartyURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Save & Open Party TV") {
                            store.saveMacSettings()
                            store.selectedTab = .partyTV
                        }
                        .font(.system(size: 19, weight: .bold))
                        .padding(.horizontal, 24)
                        .padding(.vertical, 14)
                        .background(EchoTVTheme.partyMagenta)
                        .foregroundStyle(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .buttonStyle(EchoTVButtonStyle())
                    }
                }
                .padding(32)
                .background(EchoTVTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 20))
            }
            .padding(.horizontal, 60)
            .padding(.vertical, 40)
        }
        .background(EchoTVTheme.canvas)
        .onChange(of: store.macServerURL) { _, _ in store.saveMacSettings() }
        .onChange(of: store.macTailscaleURL) { _, _ in store.saveMacSettings() }
        .onChange(of: store.pairingPIN) { _, _ in store.saveMacSettings() }
        .onChange(of: store.standalonePartyURL) { _, _ in store.saveMacSettings() }
        .onChange(of: store.navidromeConfig) { _, _ in store.saveNavidromeSettings() }
        .onChange(of: store.fileServerConfig) { _, _ in store.saveFileServerSettings() }
    }
}
