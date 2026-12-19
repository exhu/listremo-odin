package lr_thumb_cli

import "core:fmt"
import "../lr_model"

THUMB_USAGE_TEXT :: `
Usage: listremo-thumb [global options] <command> [command options]

Global options:
  --db <path>            Path to catalog SQLite database (read-only)
  --thumbs-db <path>     Path to thumbnails SQLite database
  --data-dir <path>      External thumbnail directory
  --busy-timeout <ms>    SQLite busy timeout in milliseconds (default: 60000)
  -h, --help             Show this help message

Commands:
  generate [target...] [options]   Generate thumbnails for catalog media
    --all                          Process all catalog roots
    --glob                         Use GLOB matching for targets
    --sizes <list>                 Comma-separated sizes/presets (default: 256)
    --format <fmt>                 webp (default), jpeg, png, jxl
    --quality <1-100>              Encoder quality (default: 80)
    --storage <mode>               db, dir, mixed (default)
    --inline-threshold <bytes>     Mixed-mode inline limit (default: 102400)
    --backend <name>               auto (default), ffmpeg
    --media <type>                 all (default), image, video
    -j, --jobs <N>                 Parallel workers (default: 1, 0 = CPUs)
    --force                        Regenerate existing thumbnails
    --dry-run                      Preview work without encoding or writing
    --no-progress                  Disable progress output

  delete [options]                 Delete thumbnails matching filters
    --size, --sizes <list>         Sizes/presets to delete (repeatable)
    --format, --formats <list>     Formats to delete (repeatable)
    --storage <all|db|dir>         Storage kind filter (default: all)
    --all                          Required if no size/format filter given
    --dry-run                      Preview deletions without modifying
    --vacuum                       Run VACUUM after deleting
    --no-backup                    Skip interactive DB backup prompt

  prune [options]                  Remove unreferenced rows and orphan files
    --dry-run                      Preview without modifying
    --orphans-only                 Only delete orphan files in data-dir
    --vacuum                       Run VACUUM after pruning
    --no-backup                    Skip interactive DB backup prompt

  status [--paths]                 Show thumbnail DB statistics and coverage
  export <sha256> [options]        Export or locate a single thumbnail
    --size <N|preset>              Thumbnail size (default: 256)
    --format <fmt>                 Thumbnail format (default: webp)
    -o, --output <path>            Write thumbnail bytes to file
    --print-path                   Print external file path on disk

  migrate [--no-backup]            Migrate thumbnails DB to latest schema
  help                             Show this help message
`

print_thumb_usage :: proc() {
	fmt.printf("listremo-thumb version %s\n", lr_model.APP_VERSION)
	fmt.print(THUMB_USAGE_TEXT)
}
