# Architecture Map (`listremo-odin`)

## 1. Overview & Tech Stack
- Linux-only Odin implementation of `listremo` (v0.22.0, schema v4) and
  `listremo-thumb` (schema v1).
- Zero external Odin dependencies: links system `libsqlite3` via C FFI and
  invokes external `ffmpeg`/`ffprobe` processes for thumbnail encoding.
- Flat sibling packages under `src/lr_*` use direct relative imports
  (`import "../lr_..."`), requiring no `-collection:` flags.

## 2. Package Map (Strict Acyclic DAG)
- `cmd/listremo/`: `listremo` entry point (`TRACK_MEMORY` optional wrapper).
- `cmd/listremo_thumb/`: `listremo-thumb` entry point.
- `src/lr_sqlite3/`: `system:sqlite3` C FFI bindings and leak-free wrapper.
- `src/lr_platform/`: Linux OS helpers (`statvfs`, `isatty`, `TIOCGWINSZ`,
  `kill`, `gethostname`, atomic file writes, `$PATH` executable lookup).
- `src/lr_model/`: Domain structs, `Target_Spec`, XDG/env config resolution,
  LIKE/GLOB/ignore pattern matching, and unit/time formatting.
- `src/lr_db/`: Catalog SQLite v4 schema, migrations (`0 -> 4`), `VACUUM INTO`
  backups, `Root`/`Entry` repositories, staging tables, and `sync_locks`.
- `src/lr_cliutil/`: Shared `Arg_Cursor`, `Db_Context`, interactive backup
  prompt, and `Tracking_Allocator` exit reporter.
- `src/lr_sync/`: Streaming SHA-256 (`core:crypto/sha2`), deterministic Merkle
  directory hashing, recursive DFS scanner, and atomic staged sync.
- `src/lr_thumb_core/`: Thumbnail formats/presets, media extension detection,
  PNG/JPEG/WebP header dimension parsers, sharded storage, `ffmpeg` encoder.
- `src/lr_thumb_db/`: `thumbs.db` v1 schema/migrations, repository, and
  read-only catalog queries.
- `src/lr_output/`: ANSI console tables, live progress bar, RFC 4180 CSV,
  standalone HTML5 reports (`#load` of `assets/report.{css,js}`), and lazy
  `<name>_img/` thumbnail exporter.
- `src/lr_cli/`: Main `listremo` CLI (`root`, `ignore`, `ignore-delete`,
  `sync`, `list`/`files`, `duplicates`, `unique`, `import`, `migrate`).
- `src/lr_thumb_cli/`: `listremo-thumb` CLI (`generate`, `delete`, `prune`,
  `status`, `export`, `migrate`).
- `assets/`: Embedded `report.css` and `report.js`.

## 3. Core Invariants
- All catalog/thumbnail schemas, Merkle hashes (`"0"` for empty files/dirs),
  and `thumbs_data/` sharding match D `listremo` v0.22.0.
- Live catalog entries are never mutated incrementally during `sync`; rows are
  buffered in `TEMP TABLE sync_staged_entries` and swapped atomically in a
  single transaction.
- `make debug` enables `-define:TRACK_MEMORY=true` to report unfreed
  allocations and bad frees to `stderr` on exit.
