# listremo-odin

Odin rewrite of `listremo` (v0.22.0, catalog schema v4) and `listremo-thumb`
(thumbnail schema v1) for Linux.

Catalog, hash (SHA-256 & deterministic Merkle directory trees), query, and
generate image/video thumbnails across multiple offline storage roots using
SQLite databases that are 100% compatible with the D `listremo` tools.

## Requirements

- Linux
- Odin compiler (`odin`)
- System `libsqlite3` (`-lsqlite3`)
- `ffmpeg` and `ffprobe` on `PATH` (for `listremo-thumb generate`)

## Building & Testing

```sh
# Standard build (listremo and listremo-thumb)
make

# Debug build with Tracking_Allocator leak report on stderr at exit
make debug

# Optimized release build (-o:speed)
make release

# Run all package unit and integration tests
make test

# Remove compiled binaries
make clean
```

## Quick Usage

```sh
# Register and sync storage roots
./listremo root add nas /mnt/nas
./listremo sync nas
./listremo sync --all -j 4

# Query catalog (console, CSV, or standalone HTML)
./listremo list nas:/photos --sort size
./listremo --csv duplicates
./listremo --html -o report.html --thumbs-db thumbs.db list nas

# Manage thumbnails
./listremo-thumb generate nas --sizes 128,256 --format webp -j 4
./listremo-thumb status --paths
./listremo-thumb prune --vacuum
```

Run `./listremo help` or `./listremo-thumb help` for the full command and
option reference.
