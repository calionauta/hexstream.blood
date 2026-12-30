# Agent Instructions

This is a 3-member Blood `0.0.28` workspace (`workspace.blood`): `pkg/hexstream` (`deps: []`, `caps: []`), `pkg/hexstream-runtime` (`watch`, `http`, `schedule`, `tls`), and `cmd/hexstream` (`entry: "hexstream.cli.main"`).

## Workflow & Checks

- Run `blood guide`, `blood guide std`, and check `~/.blood/toolchains/v0.0.28/share/skill/{std.sig,pkg.sig}` before writing helpers.
- Never duplicate official Blood primitives (`std.json`, `std.Redacted`, `std.enc`, `std.url`, `std.bytes`, `pkg/watch`, `pkg/http`, `pkg/schedule`).
- After edits, run `blood --frozen check`, `blood --frozen test`, `blood lint`, `bandage --fail-on warn`, and `bandage complexity` (`max = 25` in `bandage.toml`).
- Keep Blood Hex data directory access strictly read-only (`OpenHow.Read` only). Persist `config.json` and `state.json` atomically with mode `0o600` in hexstream's own config/state paths.
- Keep all code, identifiers, filenames, comments, CLI output, and documentation in **English**.
- Keep tests offline using `std.test.TempDir` (with `defer close_quiet`), `http.Client.Stub` (`open_body_count() == 0`), `std.sys.Clock.Test`, and `std.sys.Env.Fixed`.
- Isolate Blood toolchain/HTTP workarounds in `pkg/hexstream-runtime/src/compat_http.blood` with a `BLOOD_COMPAT_WORKAROUND(<version>)` header.

## Where Docs Live

- `README.md` — setup, CLI usage, Blood Hex discovery/safety invariants, and wire protocol (only existing doc page).
