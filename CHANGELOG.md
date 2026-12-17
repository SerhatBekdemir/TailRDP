# Changelog

All notable changes to TailRDP. Version **1.0.4** matches `build.sh` / Info.plist.

Format loosely follows [Keep a Changelog](https://keepachangelog.com/).

---

## [1.0.4] — 2026-12-17

- Connect now uses the settings in the form. The last good snapshot used to win over them, so a new display mode or resolution was silently ignored, and a single good session in safe fallback left the host on 16-bit 1920×1080 for good.
- Fullscreen is real fullscreen again (`/f` + `+dynamic-resolution`) at the display's native size. Right Shift + Return toggles it; the remote desktop resizes to match. Needs FreeRDP 3.34+ on macOS.
- A hidden "Span multiple monitors" setting no longer turns a resizable window into fullscreen on every monitor.
- Two tailnet peers with the same hostname no longer create duplicate profiles that crash the next refresh.
- The Files tab lists remote folders off the main thread; an offline host no longer freezes the app.
- Put `--` before the ssh/scp target, so an imported profile with a username like `-oProxyCommand=…` cannot run local commands.
- An unreadable `profiles.json` or `credentials.json` is kept as `<name>.bad-<time>` instead of being overwritten by the next save.
- scp uses the legacy protocol (`-O`) with single-quoted remote paths both ways; names with spaces or quotes now copy.
- A FreeRDP or Tailscale install made while the app runs is found without a relaunch.
- A remote script that fails its pinned checksum now fails loudly instead of reporting success.
- Manually added hosts stay visible when offline hosts are hidden.
- The host detail view binds by id, so deleting a host during a connect cannot crash the app.
- Keychain migration reads each password on its own (macOS rejects the bulk read) and deletes only what it imported.
- Drain FreeRDP's stderr during the session. It was read only at exit, so a long or noisy session filled the pipe and froze the client window.

 — 2026-08-15

- Wake a powered-off host with a Wake-on-LAN magic packet when you press Connect, then wait for it to return to the tailnet before dialing RDP. A timeout reports and still lets the connect proceed.
- Learn each host's MAC and LAN address from this Mac's ARP table while the host is seen directly on the network, and keep them after it goes offline. Endpoints that resolve to the default gateway are rejected — behind one NAT, Tailscale can report the router's hairpin address, and the packet would go nowhere.
- Decide whether to wake by probing the RDP port, not by the cached online flag, which goes stale when a host dies between discovery refreshes. After a wake, wait for that port to accept before dialing instead of a blind delay.

---

## [1.0.2] — 2026-08-13

- Surface Tailscale's backend state: a stopped or signed-out tailnet now reports why instead of listing cached peers as online and failing at connect.
- Wait for a Linux host to bring its login screen back before reconnecting after a session is force-ended or healed, so the gnome-remote-desktop handover cannot land mid-respawn and leave a black window.

---

## [1.0.1] — 2026-07-31

- Matrix-green main application icon; preserved the original white icon for QA builds.
- Versioned app artifacts and installation names now use the release version (`TailRDP-1.0.1.app`).
- Documented patch, medium, and major version increments and build-time overrides.

---

## [Unreleased]

### Added

- RDP server certificate pinning via `/cert:tofu` — pinned on first connect, FreeRDP prompt on change (was `/cert:ignore`)
- `TAILRDP_DATA_DIR` env override for profiles/credentials location (sandboxed QA runs; skips Keychain migration)
- `--qa-integration <match>` live tailnet smoke runner
- Duplicate manual-host display names rejected (case-insensitive)
- GitHub Actions CI (build, test, `--verify-session`)
- OSLog subsystem `app.tailrdp` with categories: tailscale, rdp, ssh, session
- Bundled remote scripts with SHA256 pinning (`RemoteScriptLoader`)
- Adaptive Linux resume delay (`SessionHealth.linuxResumeDelayMs`)
- Profile export/import in Settings (JSON, passwords excluded)
- Wayland session picker when multiple remote sessions on Linux resume
- Launch dependency warning banner (missing FreeRDP/Tailscale)
- Flash banner auto-dismiss (5s) for success messages
- Expanded unit tests (recovery matrix, argv, export, script hashes)
- `Sendable` on core value-type models
- Documentation set: SECURITY, CONTRIBUTING, CHANGELOG; expanded README, USER_GUIDE, HANDOVER
- `.gitignore` for `.cursor/`, `dist/`, build artifacts

### Changed

- Audio uses FreeRDP `/sound`; Connection settings now provide a persisted editable full launch-command override with password redaction and validation.
- Sidebar shows only desktop RDP candidates (linux/windows/macos/other); non-candidates dropped on load/merge
- Launch-command preview and host header now reflect actual launch settings under safe fallback (`HostProfile.connectSettings`)
- Profile saves debounced; remote scripts and dependency probes cached; session-end SSH and disk writes deduped
- Setup wizard cannot be dismissed before Finish
- Passwords stored in `credentials.json` (mode 0600); Keychain used only for one-time import of legacy items
- SSH-unknown banner: “Session ended — couldn't verify remote state”
- Remote scripts extracted from inline strings to `RemoteScripts/`

### Fixed

- SIGPIPE crash when writing stdin to a fast-exiting child process
- `ProcessRunner` pipe deadlock (stdout/stderr now drained concurrently)

### Security

- Documented threat model in SECURITY.md
- Passwords passed to FreeRDP via `/p:` argv at launch; redacted in logs and command preview. `/from-stdin` evaluated and rejected (FreeRDP needs a tty) — see SECURITY.md
- Server certificates pinned trust-on-first-use (`/cert:tofu`)

---

## [1.0.0] — 2025-06

Distribution-ready personal tailnet RDP client (`app.tailrdp`).

### Added

- Tailscale peer discovery and profile merge
- FreeRDP launcher with per-host settings and last-good snapshots
- Keychain password storage + `/from-stdin:force`
- Linux GNOME session recovery over SSH
- Session pause / logout / crash classification and sticky banners
- File transfer (SFTP/SCP)
- First-run wizard, Settings, About window
- Offline connect with saved address
- Remote `$HOME` detection for file browser
- `--verify-session` smoke test and XCTest target
- App icon (Tailscale-style dot grid)
- Apache 2.0 license

### Fixed

- Session reconnect races (generation counters, orphan pkill, Linux delay)
- MainActor blocking moved off SSH paths
- RDP stdin password delivery after Keychain migration
- Linux pause/resume banners and reconnect stall
- Tailscale discovery from GUI apps (CLI environment)

---

## Earlier history

| Commit area | Summary |
|-------------|---------|
| Smart session UX | Per-host sticky banners, session health |
| GNOME layout recovery | Auto-detect/reset monitors.xml over SSH |
| Rename TailRDP | File-based credentials → Keychain migration path |
| Initial TailRPD | Native SwiftUI Tailscale RDP client |

See `git log --oneline` for full history.

[Unreleased]: compare with latest tag when releases begin
[1.0.3]: Wake-on-LAN on connect
[1.0.2]: tailnet state reporting and Linux handover settle wait
[1.0.1]: versioned Matrix-green icon release
[1.0.0]: initial distributable milestone
