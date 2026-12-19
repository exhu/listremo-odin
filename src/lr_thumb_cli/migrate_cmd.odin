package lr_thumb_cli

import "core:fmt"
import "../lr_cliutil"
import "../lr_sqlite3"
import "../lr_thumb_db"

handle_migrate_command :: proc(
	ctx: ^Thumb_Cli_Context,
	args: []string,
) -> int {
	no_backup := false
	cur := lr_cliutil.make_arg_cursor(args, 1)
	for lr_cliutil.cursor_has_more(&cur) {
		a := lr_cliutil.cursor_next(&cur)
		if a == "--no-backup" {
			no_backup = true
		} else {
			fmt.eprintf("Error: Unexpected argument '%s' for migrate.\n", a)
			return 1
		}
	}

	if ctx.db_ctx.db_schema_version == lr_thumb_db.THUMB_SCHEMA_VERSION {
		fmt.printf(
			"Thumbnails database schema is already up to date (version %d).\n",
			lr_thumb_db.THUMB_SCHEMA_VERSION,
		)
		return 0
	}
	if ctx.db_ctx.db_schema_version < 0 ||
	   ctx.db_ctx.db_schema_version > lr_thumb_db.THUMB_SCHEMA_VERSION {
		fmt.eprintf(
			"Error: Unsupported thumbnails schema version %d (application supports up to %d).\n",
			ctx.db_ctx.db_schema_version,
			lr_thumb_db.THUMB_SCHEMA_VERSION,
		)
		return 1
	}

	if !lr_cliutil.backup_if_requested(&ctx.db_ctx, no_backup, "Migration", true) {
		return 1
	}

	prev := ctx.db_ctx.db_schema_version
	if err := lr_thumb_db.migrate_thumbs_database(&ctx.db_ctx.db, prev);
	   !lr_sqlite3.ok(err) {
		fmt.eprintf("Error: Migration failed: %s\n", lr_sqlite3.error_message(&err))
		return 1
	}
	ctx.db_ctx.db_schema_version = lr_thumb_db.THUMB_SCHEMA_VERSION
	ctx.db_ctx.is_read_only = false

	fmt.printf(
		"Migrated thumbnails database schema from version %d to %d.\n",
		prev,
		lr_thumb_db.THUMB_SCHEMA_VERSION,
	)
	return 0
}
