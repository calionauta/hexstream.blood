# hexstream.blood

Generic, reusable Blood `0.0.28` workspace and CLI (`hexstream`) wrapping **Blood Hex** live meeting transcripts with zero application coupling.

It reads Blood Hex's local data directory strictly **read-only** (`transcript.rolling.ndjson`, `transcript.ndjson`, `manifest.json`, `local-api.json`), watches live appends with `pkg/watch` (zero busy polling), and delivers normalized transcript events through three orthogonal outputs:

- **HTTP Push (`hexstream run`, `hexstream push`)** — paired device authentication, SSE control command stream (`GET /api/bridge/commands`), 5-second health heartbeat with `sentAtMs` clock-skew timestamp and piggybacked command dedupe, bounded FIFO outbox, `pkg/schedule` retry backoff, and `Idempotency-Key` headers. `hexstream push <url>` also runs standalone without a config file or control channel.
- **Localhost SSE (`hexstream serve`, or `hexstream run --sse-port`)** — loopback-only (`127.0.0.1:7742`) Server-Sent Events with constant-time token verification (`std.Redacted.eq_str`), exact-origin CORS matching (`--allow-origin`), and live Blood Hex health probing (`hexRunning`, `hexVersion`, `modelLoaded`, `modelName`).
- **Stdout NDJSON (`hexstream watch`)** — line-delimited JSON stream for scripts and pipelines, with `--only all|remote|local` channel filtering and non-destructive `--from-start` replay.

A zero-dependency browser helper lives at [`web/hexstream-input.js`](web/hexstream-input.js).

## Workspace Layout

- `pkg/hexstream` — pure core (`deps: []`, `caps: []`): schema (`ChannelFilter`, `Utterance`, `HexHealthStatus`), `std.json` parsers, SIMD `LineDecoder`, `CursorState`, in-process `Sink` trait + `MemorySink` + `FanoutSink`, `Outbox`, `CommandDeduper`, and wire encoders/validators.
- `pkg/hexstream-runtime` — runtime adapters over `watch`, `http`, `schedule`, and `tls`: read-only discovery, Local HTTP API v6 client (hot-reload on 401/connection error, `started_by_bridge`, HTTP 200 `/health` defaulting `model_loaded` to `true` unless explicitly `false`), recursive `pkg/watch` tailer (with dynamic new-subdir rescan + ephemeral `--from-start`), push client (paired + standalone `<url>`), loopback SSE server (live health updates), control state machine, `0o600` config/state store, and CLI runners.
- `cmd/hexstream` — CLI binary (`entry: "hexstream.cli.main"`).
- `web/hexstream-input.js` — minimal ES module connecting `EventSource` to localhost SSE and inserting final remote utterances into `<textarea>` / `<input>` while preserving human edits and `Ctrl+Z`.

## Build & Verify

```sh
blood pkg fetch
blood --frozen check
blood --frozen test
blood lint
bandage --fail-on warn
bandage complexity
blood build hexstream.cli.main --dev -o ./hexstream
./hexstream --help
```

## CLI Usage

```sh
# 1. Inspect local Blood Hex discovery, health, and pairing state
hexstream status [--data-dir <PATH>] [--config <PATH>]

# 2. Pair with a remote server (writes mode 0600 config.json)
hexstream pair --url https://app.example.com --code hxp_... --label "My Computer"

# 3. Run the full paired bridge (SSE commands + 5s heartbeat + watch tailer + HTTP push)
#    Optionally fan out simultaneously to localhost SSE on 127.0.0.1:<PORT>.
hexstream run [--only all|remote|local] [--sse-port <PORT>] [--sse-token <TOKEN>] [--allow-origin <ORIGIN>]...

# 4a. Push transcript updates using saved config.json
hexstream push [--session-id <ID>] [--only all|remote|local] [--from-start]

# 4b. Standalone push directly to a URL (no config.json or control channel required;
#     refuses cleartext http:// for non-loopback hosts unless --allow-http is passed)
hexstream push https://hooks.example.com/utterances [--token <TOKEN>] [--header bearer|x-hexstream-token] [--only remote] [--from-start]

# 5. Serve localhost SSE for direct browser integration (loopback only, live health probe)
hexstream serve --port 7742 --allow-origin http://127.0.0.1:3000 [--token <TOKEN>] [--only all|remote|local] [--from-start]

# 6. Tail Blood Hex transcripts as NDJSON to stdout
hexstream watch [--session-id <ID>] [--only all|remote|local] [--from-start] [--data-dir <PATH>]
```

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
