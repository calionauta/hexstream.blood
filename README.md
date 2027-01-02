# hexstream.blood

Generic, reusable Blood `0.0.30` workspace, CLI (`hexstream`), and macOS menu bar companion (`hexstream-tray`) wrapping **Blood Hex** live meeting transcripts with zero application coupling.

It reads Blood Hex's local data directory strictly **read-only** (`transcript.rolling.ndjson`, `transcript.ndjson`, `manifest.json`, `local-api.json`), watches live appends with `pkg/watch` (zero busy polling), and delivers normalized transcript events through three orthogonal outputs:

- **HTTP Push (`hexstream run`, `hexstream push`)** — paired device authentication, SSE control command stream (`GET /api/bridge/commands`), 5-second health heartbeat with `sentAtMs` clock-skew timestamp and piggybacked command dedupe, bounded FIFO outbox, `pkg/schedule` retry backoff, and `Idempotency-Key` headers. `hexstream push <url>` also runs standalone without a config file or control channel.
- **Localhost SSE (`hexstream serve`, or `hexstream run --sse-port`)** — loopback-only (`127.0.0.1:7742`) Server-Sent Events with constant-time token verification (`std.Redacted.eq_str`), exact-origin CORS matching (`--allow-origin`), and live Blood Hex health probing (`hexRunning`, `hexVersion`, `modelLoaded`, `modelName`).
- **Stdout NDJSON (`hexstream watch`)** — line-delimited JSON stream for scripts and pipelines, with `--only all|remote|local` channel filtering and non-destructive `--from-start` replay.

A zero-dependency browser helper lives at [`web/hexstream-input.js`](web/hexstream-input.js).

## Workspace Layout

- `pkg/hexstream` — pure core (`deps: []`, `caps: []`): schema (`ChannelFilter`, `Utterance`, `HexHealthStatus`), `std.json` parsers, SIMD `LineDecoder`, `CursorState`, in-process `Sink` trait + `MemorySink` + `FanoutSink`, `Outbox`, `CommandDeduper`, wire encoders/validators, `BridgeLiveState`, launchd/systemd renderers, and release/checksum metadata helpers.
- `pkg/hexstream-runtime` — runtime adapters over `watch`, `http`, `schedule`, `tls`, `semver`, and `tar`: read-only discovery, Local HTTP API v6 client (hot-reload only when `local-api.json` changes, cached `/capabilities` per `(port, pid)`, `started_by_bridge`), recursive `pkg/watch` tailer (non-spinning backoff when `meetings/` is absent, debounced `state.json` flushes, decoder pruning), push client (paired + standalone `<url>`), loopback SSE server, control state machine, `flock` single-instance lock, mode-`0o600` Unix control socket, `service` manager, pure-Blood `update` client, and CLI runners.
- `cmd/hexstream` — headless CLI binary (`entry: "hexstream.cli.main"`, zero UI/GPU dependencies).
- `cmd/hexstream-tray` — macOS menu bar companion (`entry: "hexstream.tray.main"`): embeds `hexstream.runtime` in-process (one single service, no duplicate daemon or `runtime.json`), uses Blood `pkg/ui` + `ui.app.Runner` with a lazy `FloatingPanel` (0 MB Metal/GPU while closed), and a minimal Objective-C `NSStatusItem` shim (`src/tray_mac.m`).
- `web/hexstream-input.js` — minimal ES module connecting `EventSource` to localhost SSE and inserting final remote utterances into `<textarea>` / `<input>` while preserving human edits and `Ctrl+Z`.

## Install

Download prebuilt release binaries with SHA-256 verification (supports `aarch64-apple-darwin`, `x86_64-unknown-linux-gnu`, and `aarch64-unknown-linux-gnu`; installs both `hexstream` and `hexstream-tray` on macOS arm64 into `~/.local/bin`):

```sh
curl -fsSL https://raw.githubusercontent.com/calionauta/hexstream.blood/main/install.sh | sh
```

Pin a specific version or install directory via `HEXSTREAM_VERSION=v0.3.1` and `HEXSTREAM_INSTALL_DIR=/path/to/bin`.

### CLI only (agents and headless)

On macOS arm64, skip installing `hexstream-tray` with `HEXSTREAM_NO_TRAY=1` (Linux builds are already CLI-only with zero UI/GPU dependencies):

```sh
HEXSTREAM_NO_TRAY=1 curl -fsSL https://raw.githubusercontent.com/calionauta/hexstream.blood/main/install.sh | sh
hexstream watch --only remote                                              # NDJSON to stdout (no pairing)
hexstream serve --port 7742 --allow-origin http://127.0.0.1:3000           # localhost SSE
hexstream push https://hooks.example.com/utterances --only remote          # standalone URL push
hexstream service install --only remote --headless                         # autostart without menu bar tray
hexstream update --restart                                                 # updates CLI only when tray is absent
```

## Build & Verify

```sh
blood pkg fetch
blood --frozen check
blood --frozen test
blood lint
bandage --fail-on warn
bandage complexity
blood build hexstream.cli.main --release -o ./hexstream
blood build hexstream.tray.main --release -o ./hexstream-tray  # macOS
./hexstream --help
```

## CLI Usage

```sh
# 1. Inspect local Blood Hex discovery, health, pairing, and live bridge state (via control.sock)
hexstream status [--data-dir <PATH>] [--config <PATH>]

# 2. Pair with a remote server (writes mode 0600 config.json)
hexstream pair --url https://app.example.com --code hxp_... --label "My Computer"

# 3. Run the full paired bridge (SSE commands + 5s heartbeat + watch tailer + HTTP push)
#    Optionally fan out simultaneously to localhost SSE on 127.0.0.1:<PORT>.
hexstream run [--only all|remote|local] [--sse-port <PORT>] [--sse-token <TOKEN>] [--allow-origin <ORIGIN>]... [ARCHIVE OPTIONS]

# 4a. Push transcript updates using saved config.json
hexstream push [--session-id <ID>] [--only all|remote|local] [--from-start] [ARCHIVE OPTIONS]

# 4b. Standalone push directly to a URL (no config.json or control channel required;
#     refuses cleartext http:// for non-loopback hosts unless --allow-http is passed)
hexstream push https://hooks.example.com/utterances [--token <TOKEN>] [--header bearer|x-hexstream-token] [--only remote] [--from-start] [ARCHIVE OPTIONS]

# 5. Serve localhost SSE for direct browser integration (loopback only, live health probe)
hexstream serve --port 7742 --allow-origin http://127.0.0.1:3000 [--token <TOKEN>] [--only all|remote|local] [--from-start] [ARCHIVE OPTIONS]

# 6. Tail Blood Hex transcripts as NDJSON to stdout
hexstream watch [--session-id <ID>] [--only all|remote|local] [--from-start] [--data-dir <PATH>] [ARCHIVE OPTIONS]

# 7. Manage login autostart (1 LaunchAgent on macOS, systemd --user on Linux)
hexstream service install [--only all|remote|local] [--headless] [ARCHIVE OPTIONS]
hexstream service <status|start|stop|restart|uninstall>

# 8. Check or install the latest verified GitHub release (pure Blood + SHA-256)
hexstream update [--check] [--quiet] [--restart]
```

## Local Transcript Archiving (Opt-in)

Blood Hex stores raw recordings without external session metadata. `hexstream` supports optional, **disabled-by-default** (`enabled: false`) local archiving of final utterances with crash-safe incremental writes (append + immediate `fsync`, mode `0600` files, `O_NOFOLLOW` symlink refusal).

Add an optional `"archive"` block to `~/.config/hexstream/config.json` (preserved across re-pairing and respected by `hexstream-tray`):

```json
{
  "serverUrl": "https://app.example.com",
  "deviceId": "bdev_...",
  "token": "...",
  "archive": {
    "enabled": true,
    "dir": "~/.config/hexstream/archive",
    "format": "both",
    "template": "{date}_{time}_{session}",
    "ignorePrefixes": ["txtest_", "demo_"],
    "channels": "all"
  }
}
```

- `enabled` (`bool`, default `false`) — when `false`, no directory or archive file is created.
- `dir` (`string`) — destination root (defaults to `<config_dir>/archive` when enabled and empty).
- `format` (`"md" | "ndjson" | "both"`, default `"md"`) — Markdown uses YAML frontmatter (`date`, `sessionId`, `meetingId`, `channel`, `model`) followed by `- [HH:MM:SS] **role:** text`; NDJSON writes a `session.meta` header line followed by normalized utterance lines.
- `template` (`string`, default `"{date}_{time}_{session}"`) — supports `{date}`, `{time}`, `{session}`, and `{meeting}`.
- `ignorePrefixes` (`string[]`, default `[]`) — skips creating files or writing records for any session whose `sessionId` starts with a listed prefix.
- `channels` (`"all" | "remote" | "local"`, optional) — inherits the bridge's `--only` filter when omitted.

Equivalent CLI flags (available on `run`, `push`, `serve`, `watch`, `service install`, and `hexstream-tray`) override `config.json`:

```sh
--archive-dir <PATH>                 # Enables archiving and sets target directory
--archive-format md|ndjson|both      # Overrides output format
--archive-template <TPL>             # Overrides filename template
--archive-ignore-prefix <PREFIX>     # Repeatable; skips matching sessionId prefixes
--archive-channels all|remote|local  # Overrides channel filter (independent of --only)
```

Safety guarantees:
- Files are created lazily on the first accepted final utterance of a session and flushed immediately after each append (`sync(.Stable)`), so crashes or network drops never lose committed lines.
- Templates and untrusted identifiers (`sessionId`, `meetingId`) are strictly validated/sanitized to reject `..`, `/`, `\`, leading `.`, and control bytes; all resulting file paths stay strictly inside `archive.dir`.
- Blood Hex's own data directory remains strictly read-only.

## Autostart & macOS Menu Bar

- Running `hexstream service install --only remote` on macOS installs **one single LaunchAgent** (`~/Library/LaunchAgents/io.hexstream.bridge.plist`, `KeepAlive: { SuccessfulExit: false }`, `ThrottleInterval: 10`, logs rotated above 1 MiB at `~/Library/Logs/hexstream/hexstream.log`).
- When sibling `hexstream-tray` is installed alongside `hexstream`, the LaunchAgent runs `hexstream-tray` with the bridge embedded **in-process** (pass `--headless` to run CLI-only `hexstream run` instead).
- **Single-instance & zero zombies**: an exclusive kernel lock (`~/.config/hexstream/bridge.lock`, mode `0600`) prevents duplicate bridge instances and is automatically released by the OS on crash or `SIGKILL`. Live status is queried directly from RAM over `~/.config/hexstream/control.sock` (mode `0600`) — zero periodic status-file writes.
- **Idle footprint**: while the menu bar popover is closed, zero `NSWindow`/Metal surfaces exist (0 MB GPU allocation, ~0% CPU). Clicking the menu bar hexagon icon opens a compact Blood `pkg/ui` Liquid Glass squircle popover (`340` pt wide, dynamic height with zero clipping) showing Blood Hex health & model, paired server, outbox count, optional archive path (when enabled), `Pause`/`Resume`, `Restart`, `Logs`, `Start at Login`, `Check for Updates`, and `Quit Hexstream` (`⌘Q`).
  - **Pause** keeps the icon in the menu bar (amber/gray) and pauses heartbeats/pushes (stopping any recording started by the bridge).
  - **Quit** exits cleanly with code `0`, so `launchd` does not respawn it until next login or `hexstream service start` — crashes still auto-restart.
- On Linux, `hexstream service install` writes `~/.config/systemd/user/hexstream.service` with `Restart=on-failure`.

## Updating

`hexstream update` queries GitHub's latest release API, compares versions with `pkg/semver`, verifies `SHA256SUMS.txt` in constant time (`std.crypto.sha256` + `std.crypto.ct_eq`), extracts the `.tar.gz` archive in pure Blood (`std.compress.gzip` + `pkg/tar`, rejecting path traversal), resolves symlinks, refuses package-manager-owned paths (Homebrew, Nix, Snap, `/usr/bin`), and atomically replaces `hexstream` (plus sibling `hexstream-tray` on macOS only when it is already installed) with mode `0755`. Pass `--restart` to restart the installed login service afterward.

The macOS menu bar companion also performs a passive update check every 6 hours and displays an `Update X.Y.Z` button when a newer release exists (never auto-installing without confirmation).

## Embedding `pkg/hexstream`

The pure core (`deps: []`, `caps: []`) exposes an orthogonal in-process `Sink` trait for custom pipelines and tests:

- `Sink` — `fn emit(mut s: Self, ev: SinkEvent) -> SinkOutcome`
- `MemorySink` — records emitted events in arrival order.
- `FanoutSink<A: Sink, B: Sink>` — forwards every event to both sinks and combines outcomes without suppressing failures.
- `ChannelFilter` (`All`, `Remote`, `Local`) — `allows_event` filters `Utterance` events by role while preserving lifecycle and health events.

## Blood Hex Discovery & Safety Guarantees

- Candidate order: `--data-dir` / `HEX_DATA_DIR` → `~/.blood-hex-dev` (dev) → `~/.blood-hex` (release) → optional read-only Hex 3 fallback (`$XDG_DATA_HOME/hex` or `~/.local/share/hex`, `~/Library/Application Support/hex`, `%APPDATA%\hex`).
- Strictly read-only access to Blood Hex's data directory — `hexstream` never creates, truncates, modifies, or deletes any file there. Persistent cursor state (`state.json`) and paired credentials (`config.json`) live in `~/.config/hexstream/` (or `$HEXSTREAM_CONFIG` / `$HEXSTREAM_STATE`) with mode `0600`. Passing `--from-start` uses an ephemeral cursor from byte 0 without modifying `state.json`.
- Standby Health-Only invariant: until the server issues `capture.start` (or `session.bound` with `captureMode: "active"`), `hexstream run` only calls `GET /health` (+ optional `GET /capabilities`), `POST /control` (`{"command":"status"}`), and `POST /control` (`{"command":"meetings.status"}`). It never starts a recording on its own, and only calls `meetings.stop` for meetings it started (`started_by_bridge`).
- `blood-hex 4.0.0-beta.36` Local API v6 compatibility:
  - `GET /health` may return integer `"version": 6` (mapped to `"api-v6"`).
  - `POST /control {"command":"status"}` supplies `"asr"` (`"ready"` → `modelLoaded: true`; `"unavailable"` / `"loading"` / `"error"` / `"stopped"` / `"none"` → `modelLoaded: false`), `"model"` (non-empty → `modelName`), and `"audio_sr"` (`> 0` → `audioTracks: "mic+system"`). Explicit `"modelLoaded"` / `"model_loaded"` booleans take precedence; HTTP `200 OK` defaults `modelLoaded` to `true` only when neither `/health` nor `/control status` reports it.
  - `POST /control {"command":"meetings.status"}` returns `"result": "state=idle id=none ..."` or `"state=recording id=<id> ..."`; `meetings.start` requires `{"command":"meetings.start","args":{"title":"<clean_title>"}}` (control bytes stripped, defaulting to `"hexstream"` when empty) and responds with `"ok recording id=<id>"` (or `"err ..."` / `"ok": false`); `meetings.stop` requires `{"command":"meetings.stop","args":{"id":"<id>"}}` and (as of `0.1.2`) validates HTTP 200 JSON bodies for `"ok": false` or `"result": "err ..."` before clearing `started_by_bridge` and `active_meeting_id`.
  - `manifest.json` falls back from `"started_at_ms"` to `"created_at_ms"` and tolerates `"echo_suppressed_utterances"` integers (inferring `echo_suppressed` from `status == "complete"` when `"echo_suppressed"` boolean is absent).
- Timestamps: Blood Hex `start_ms` / `end_ms` are **meeting-relative offsets** (for example `12400`). `hexstream` preserves them verbatim as `startMs` / `endMs`, stamps `emittedAtMs` with wall-clock Unix epoch milliseconds (`std.sys.Clock.wall().ns / 1_000_000`), and includes `sentAtMs` on heartbeats so receivers can compensate for clock skew.

## Wire Protocol

All authenticated push and command requests send `Authorization: Bearer <token>` by default (or `X-Hexstream-Token: <token>` when configured with `--header x-hexstream-token`).

| Endpoint | Notes |
| --- | --- |
| `POST /api/bridge/pair` | Unauthenticated; exchanges `{"code","label","bridgeVersion","platform"}` for `deviceId`, `token`, `policy`, `heartbeatIntervalMs`. |
| `GET /api/bridge/commands` | SSE stream: `bridge.ready`, `session.bound`, `capture.start`, `capture.standby`, `capture.pause`, `capture.stop`. |
| `POST /api/bridge/heartbeat` | Every `heartbeatIntervalMs` (default 5000 ms); reports Blood Hex health + optional `sentAtMs` epoch ms and executes piggybacked `commands` through `CommandDeduper`. |
| `POST /api/bridge/utterances` | Includes `Idempotency-Key: <eventId>`. HTTP `200` always clears the outbox item regardless of `accepted` or `reason`. |
| `POST /api/bridge/reconciled` | Includes `Idempotency-Key: reconciled:<meetingId>`. Sent once when `manifest.json` reports `status: "complete"`. |
| `GET /health` (`serve`) | Loopback liveness and live Blood Hex health status JSON (no tokens or transcript text). |
| `GET /events` (`serve`) | Loopback SSE requiring `?token=<tok>` or `Authorization: Bearer <tok>` (constant-time check); emits `health` (updated on change), `utterance` (`id: <eventId>`), `meeting.started`, `meeting.ended`, `meeting.reconciled`. |

## License

MIT
