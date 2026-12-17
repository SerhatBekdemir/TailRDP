import Foundation

/// Username and password are stored in HostProfile (username) and CredentialStore (password).
struct HostProfile: Codable, Identifiable, Equatable, Sendable {
    var id: String          // stable key = lowercased hostname (credential account too)
    var hostName: String
    var displayName: String
    var address: String     // tailscale IPv4 (or a manually entered host)
    var os: String
    var online: Bool        // refreshed from discovery; not authoritative at rest
    var rdpUsername: String
    var sshUsername: String
    var rdpPort: Int
    var settings: RDPSettings
    var lastRemoteDir: String
    /// Optional sanitized full FreeRDP command override edited in Connection settings.
    var launchCommandOverride: String
    var lastWorking: LastWorkingSnapshot?
    var sessionHealth: SessionHealth?
    /// Pause/crash banner — persists when switching hosts; cleared on logout or dismiss.
    var stickyBanner: HostStatusBanner?
    /// Learned while the host was last seen directly on this LAN — the two things a
    /// magic packet needs. Kept after the host goes offline; that is the whole point.
    var wakeMAC: String?
    var wakeLANAddress: String?
    /// Added by hand, not discovered: Tailscale never reports it online, so it must not be hidden.
    var isManual: Bool = false

    var health: SessionHealth {
        get { sessionHealth ?? SessionHealth() }
        set { sessionHealth = newValue }
    }

    /// After repeated failures, Connect ignores saved settings and uses `RDPSettings.safeFallback`.
    var usesSafeFallback: Bool {
        health.usingSafeFallback || health.consecutiveFailures >= 2
    }

    /// Settings used for the next Connect: safe fallback after repeated failures, else the form values.
    /// `lastWorking` is shown for reference only — letting it win silently ignored every display change.
    var connectSettings: RDPSettings {
        usesSafeFallback ? .safeFallback : settings
    }

    func profileForConnect() -> HostProfile {
        var p = self
        p.settings = connectSettings
        return p
    }

    var isLinux: Bool { os == "linux" }

    /// Username passed to FreeRDP — Linux system accounts are lowercase.
    var rdpUsernameForConnect: String {
        let trimmed = rdpUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        return isLinux ? trimmed.lowercased() : trimmed
    }

    mutating func normalizeCredentials() {
        rdpUsername = rdpUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        sshUsername = sshUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isLinux else { return }
        rdpUsername = rdpUsername.lowercased()
        sshUsername = sshUsername.lowercased()
    }

    /// Sidebar + banners: remote session is paused locally (window closed, work still running).
    var hasPausedSession: Bool {
        health.lastEndKind == .paused || stickyBanner?.style == .paused
    }

    /// Keep sticky banner in sync with persisted pause state (e.g. after relaunch).
    mutating func ensurePausedBanner() {
        guard health.lastEndKind == .paused else { return }
        guard stickyBanner?.style != .paused else { return }
        stickyBanner = HostStatusBanner(
            text: "Session paused. Connect again to resume.",
            detail: nil,
            style: .paused,
            actionLabel: "Resume"
        )
    }

    enum CodingKeys: String, CodingKey {
        case id, hostName, displayName, address, os, online
        case rdpUsername, sshUsername, rdpPort, settings, lastRemoteDir
        case launchCommandOverride
        case lastWorking, sessionHealth, stickyBanner
        case wakeMAC, wakeLANAddress
        case isManual
    }

    /// A magic packet can only be built once we have seen this host on the LAN.
    var canWake: Bool { wakeMAC != nil && wakeLANAddress != nil }

    init(
        id: String, hostName: String, displayName: String, address: String, os: String,
        online: Bool, rdpUsername: String, sshUsername: String, rdpPort: Int,
        settings: RDPSettings, lastRemoteDir: String,
        launchCommandOverride: String = "",
        lastWorking: LastWorkingSnapshot? = nil, sessionHealth: SessionHealth? = nil,
        stickyBanner: HostStatusBanner? = nil,
        wakeMAC: String? = nil, wakeLANAddress: String? = nil
    ) {
        self.id = id
        self.hostName = hostName
        self.displayName = displayName
        self.address = address
        self.os = os
        self.online = online
        self.rdpUsername = rdpUsername
        self.sshUsername = sshUsername
        self.rdpPort = rdpPort
        self.settings = settings
        self.lastRemoteDir = lastRemoteDir
        self.launchCommandOverride = launchCommandOverride
        self.lastWorking = lastWorking
        self.sessionHealth = sessionHealth
        self.stickyBanner = stickyBanner
        self.wakeMAC = wakeMAC
        self.wakeLANAddress = wakeLANAddress
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        hostName = try c.decode(String.self, forKey: .hostName)
        displayName = try c.decode(String.self, forKey: .displayName)
        address = try c.decode(String.self, forKey: .address)
        let rawOS = try c.decode(String.self, forKey: .os)
        os = HostOS.normalize(rawOS)?.rawValue ?? rawOS
        online = try c.decode(Bool.self, forKey: .online)
        rdpUsername = try c.decode(String.self, forKey: .rdpUsername)
        sshUsername = try c.decode(String.self, forKey: .sshUsername)
        rdpPort = try c.decode(Int.self, forKey: .rdpPort)
        settings = try c.decode(RDPSettings.self, forKey: .settings)
        lastRemoteDir = try c.decode(String.self, forKey: .lastRemoteDir)
        let rawCommand = try c.decodeIfPresent(String.self, forKey: .launchCommandOverride) ?? ""
        launchCommandOverride = FreeRDPCommandLine.sanitized(rawCommand) ?? ""
        lastWorking = try c.decodeIfPresent(LastWorkingSnapshot.self, forKey: .lastWorking)
        sessionHealth = try c.decodeIfPresent(SessionHealth.self, forKey: .sessionHealth)
        stickyBanner = try c.decodeIfPresent(HostStatusBanner.self, forKey: .stickyBanner)
        wakeMAC = try c.decodeIfPresent(String.self, forKey: .wakeMAC)
            .flatMap { WakeOnLAN.normalized(mac: $0) }
        wakeLANAddress = try c.decodeIfPresent(String.self, forKey: .wakeLANAddress)
            .flatMap { WakeOnLAN.isPrivateIPv4($0) ? $0 : nil }
        isManual = try c.decodeIfPresent(Bool.self, forKey: .isManual) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(hostName, forKey: .hostName)
        try c.encode(displayName, forKey: .displayName)
        try c.encode(address, forKey: .address)
        try c.encode(os, forKey: .os)
        try c.encode(online, forKey: .online)
        try c.encode(rdpUsername, forKey: .rdpUsername)
        try c.encode(sshUsername, forKey: .sshUsername)
        try c.encode(rdpPort, forKey: .rdpPort)
        try c.encode(settings, forKey: .settings)
        try c.encode(lastRemoteDir, forKey: .lastRemoteDir)
        try c.encode(FreeRDPCommandLine.sanitized(launchCommandOverride) ?? "", forKey: .launchCommandOverride)
        try c.encodeIfPresent(lastWorking, forKey: .lastWorking)
        try c.encodeIfPresent(sessionHealth, forKey: .sessionHealth)
        try c.encodeIfPresent(stickyBanner, forKey: .stickyBanner)
        try c.encodeIfPresent(wakeMAC, forKey: .wakeMAC)
        try c.encodeIfPresent(wakeLANAddress, forKey: .wakeLANAddress)
        if isManual { try c.encode(isManual, forKey: .isManual) }
    }

    static func make(from peer: TailscalePeer) -> HostProfile {
        let user = UserDefaults.standard.defaultUsername
        let os = HostOS.normalize(peer.os)?.rawValue ?? "other"
        var profile = HostProfile(
            id: peer.id,
            hostName: peer.hostName,
            displayName: peer.hostName,
            address: peer.ipv4,
            os: os,
            online: peer.online,
            rdpUsername: user,
            sshUsername: user,
            rdpPort: 3389,
            settings: .default,
            lastRemoteDir: ""
        )
        profile.normalizeCredentials()
        profile.settings.normalizeDisplayOptions()
        return profile
    }
}
