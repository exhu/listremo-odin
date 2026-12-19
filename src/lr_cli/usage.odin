package lr_cli

import "core:fmt"
import "../lr_model"

USAGE_TEXT :: `
Usage: listremo [global options] <command> [command options]

Global options:
  --db <path>              Path to SQLite catalog database
  --format <fmt>           Output format: console (default), csv, html
  --csv                    Shortcut for --format csv
  --html                   Shortcut for --format html
  -o, --output <path>      Write formatted output to file
  --thumbs-db <path>       Thumbnails SQLite DB (HTML + -o/--output only)
  --thumb-size <size>      Thumbnail size filter (preset or px)
  --thumb-format <fmt>     Thumbnail format filter (webp, jpeg, png, jxl)
  --thumbs-data-dir <dir>  External thumbnail directory
  --color <mode>           Color mode: auto (default), always, never
  --full-hash              Show full 64-char SHA-256 hashes in console output
  --busy-timeout <ms>      SQLite busy timeout in milliseconds (default: 60000)
  -h, --help               Show this help message

Commands:
  root add <name> <path>              Register a storage root
  root remove <name>                  Remove a root and its catalog entries
  root set-path <name> <new_path>     Update the disk path for a root
  root list [pattern]                 List registered storage roots

  ignore <root_pat> [file]            View or add ignore patterns for roots
  ignore-delete <root_pat>            Delete all ignore patterns for roots

  sync <name|pattern> [options]       Scan and hash files for a root
  sync --all [pattern] [options]      Scan and hash multiple/all roots
    --dry-run                         Preview without writing to DB
    --no-backup                       Skip interactive DB backup prompt
    --force                           Allow syncing empty dir over non-empty DB
    --force-hash                      Recompute SHA-256 for all files
    --no-progress                     Disable console progress bar
    --break-lock                      Break existing sync lock before starting
    -j, --jobs <N>                    Parallel workers for --all (0 = CPUs)
    --progress-interval <ms>          Progress refresh interval (default: 1000)

  list|files [<target>...] [options]  List cataloged entries
    --hash <pattern>                  Filter by SHA-256 (SQLite LIKE)
    --glob                            Use GLOB matching for targets
    --type <all|file|dir>             Entry type filter (default: all)
    --sort <path|size|mtime>          Sort order (default: path)

  duplicates [<target>...] [options]  Find duplicate entries
  unique [<target>...] [options]      Find unique entries
    --glob                            Use GLOB matching for targets
    --type <all|file|dir>             Entry type filter (default: file)
    --skip-empty                      Skip empty files and directories

  import <db_file> [<root_pat>...]    Import roots from another catalog DB
    --no-backup                       Skip interactive DB backup prompt
    --no-update                       Skip roots that already exist

  migrate [--no-backup]               Migrate catalog DB to latest schema
  help                                Show this help message
`

print_usage :: proc() {
	fmt.printf("listremo version %s\n", lr_model.APP_VERSION)
	fmt.print(USAGE_TEXT)
}
