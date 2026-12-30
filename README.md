# hexstream.blood

Generic, reusable Blood `0.0.28` workspace and CLI (`hexstream`) wrapping **Blood Hex** live meeting transcripts with zero application coupling.

It reads Blood Hex's local data directory strictly **read-only** (`transcript.rolling.ndjson`, `transcript.ndjson`, `manifest.json`, `local-api.json`), watches live appends with `pkg/watch` (zero busy polling), and delivers normalized transcript events through three orthogonal outputs:

- **HTTP Push (`hexstream run`, `hexstream push`)** — paired device authentication, SSE control command stream (`GET /api/bridge/commands`), 5-second health heartbeat with piggybacked command dedupe, bounded FIFO outbox, `pkg/schedule` retry backoff, and `Idempotency-Key` headers.
- **Localhost SSE (`hexstream serve`)** — loopback-only (`127.0.0.1:7742`) Server-Sent Events with constant-time token verification (`std.Redacted.eq_str`) and exact-origin CORS matching (`--allow-origin`).
- **Stdout NDJSON (`hexstream watch`)** — line-delimited JSON stream for scripts and pipelines.

A zero-dependency browser helper lives at [`web/hexstream-input.js`](web/hexstream-input.js).

## Workspace Layout

- `pkg/hexstream` — pure core (`deps: []`, `caps: []`): schema, `std.json` parsers, SIMD `LineDecoder`, `CursorState`, `Outbox`, `CommandDeduper`, and wire encoders/validators.
- `pkg/hexstream-runtime` — runtime adapters over `watch`, `http`, `schedule`, and `tls`: read-only discovery, Local HTTP API v6 client (hot-reload on 401/connection error + `started_by_bridge` tracking), recursive `pkg/watch` tailer, push client, loopback SSE server, control state machine, `0o600` config/state store, and CLI runners.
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
hexstream run [--data-dir <PATH>] [--config <PATH>] [--state <PATH>]

# 4. Push transcript updates without the command stream
hexstream push [--session-id <ID>] [--data-dir <PATH>] [--config <PATH>] [--state <PATH>]

# 5. Serve localhost SSE for direct browser integration (loopback only)
hexstream serve --port 7742 --allow-origin http://127.0.0.1:3000 [--token <TOKEN>]

# 6. Tail Blood Hex transcripts as NDJSON to stdout
hexstream watch [--session-id <ID>] [--data-dir <PATH>] [--state <PATH>]
```

## Blood Hex Discovery & Safety Guarantees

- Candidate order: `--data-dir` / `HEX_DATA_DIR` → `~/.blood-hex-dev` (dev) → `~/.blood-hex` (release) → optional read-only Hex 3 fallback (`$XDG_DATA_HOME/hex` or `~/.local/share/hex`, `~/Library/Application Support/hex`, `%APPDATA%\hex`).
- Strictly read-only access to Blood Hex's data directory — `hexstream` never creates, truncates, modifies, or deletes any file there. Persistent cursor state (`state.json`) and paired credentials (`config.json`) live in `~/.config/hexstream/` (or `$HEXSTREAM_CONFIG` / `$HEXSTREAM_STATE`) with mode `0600`.
- Standby Health-Only invariant: until the server issues `capture.start` (or `session.bound` with `captureMode: "active"`), `hexstream` only calls `GET /health` (+ optional `GET /capabilities`) and `POST /control` (`meetings.status`). It never starts a recording on its own, and only calls `meetings.stop` for meetings it started (`started_by_bridge`).
- Timestamps: Blood Hex `start_ms` / `end_ms` are **meeting-relative offsets** (for example `12400`). `hexstream` preserves them verbatim as `startMs` / `endMs` and stamps `emittedAtMs` with wall-clock Unix epoch milliseconds (`std.sys.Clock.wall().ns / 1_000_000`).

## Wire Protocol

All authenticated push and command requests send `Authorization: Bearer <token>` by default (or `X-Hexstream-Token: <token>` when paired with `--header x-hexstream-token`).

| Endpoint | Notes |
| --- | --- |
| `POST /api/bridge/pair` | Unauthenticated; exchanges `{"code","label","bridgeVersion","platform"}` for `deviceId`, `token`, `policy`, `heartbeatIntervalMs`. |
| `GET /api/bridge/commands` | SSE stream: `bridge.ready`, `session.bound`, `capture.start`, `capture.standby`, `capture.pause`, `capture.stop`. |
| `POST /api/bridge/heartbeat` | Every `heartbeatIntervalMs` (default 5000 ms); reports Blood Hex health and executes piggybacked `commands` through `CommandDeduper`. |
| `POST /api/bridge/utterances` | Includes `Idempotency-Key: <eventId>`. HTTP `200` always clears the outbox item regardless of `accepted` or `reason`. |
| `POST /api/bridge/reconciled` | Includes `Idempotency-Key: reconciled:<meetingId>`. Sent once when `manifest.json` reports `status: "complete"`. |
| `GET /health` (`serve`) | Loopback liveness and discovery status JSON (no tokens or transcript text). |
| `GET /events` (`serve`) | Loopback SSE requiring `?token=<tok>` or `Authorization: Bearer <tok>` (constant-time check); emits `health`, `utterance` (`id: <eventId>`), `meeting.started`, `meeting.ended`, `meeting.reconciled`. |

## License

MIT
