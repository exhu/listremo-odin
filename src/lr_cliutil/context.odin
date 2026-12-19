package lr_cliutil

import "core:fmt"
import "core:os"
import "core:strings"
import "../lr_db"
import "../lr_sqlite3"

Db_Context :: struct {
	db:                lr_sqlite3.DB,
	db_path:           string,
	db_schema_version: int,
	app_schema_version: int,
	is_read_only:      bool,
	busy_timeout_ms:   u32,
	migrate_cmd_hint:  string,
}

require_writable :: proc(ctx: ^Db_Context) -> bool {
	if ctx.is_read_only {
		hint := ctx.migrate_cmd_hint if len(ctx.migrate_cmd_hint) > 0 else "listremo migrate"
		fmt.eprintf(
			"Error: Command is not available in read-only mode (database schema version %d, application schema version %d). Run '%s' first.\n",
			ctx.db_schema_version,
			ctx.app_schema_version,
			hint,
		)
		return false
	}
	return true
}

backup_if_requested :: proc(
	ctx: ^Db_Context,
	no_backup: bool,
	action_name: string = "Migration",
	log_info: bool = true,
) -> bool {
	if no_backup || ctx.db_path == ":memory:" {
		return true
	}
	proposed := lr_db.propose_backup_path(ctx.db_path)
	defer delete(proposed)

	chosen := ""
	defer delete(chosen)

	for {
		fmt.printf(
			"Backup file path [%s] (Enter to accept, Ctrl-C to abort): ",
			proposed,
		)
		line, ok := read_line_stdin()
		if !ok {
			fmt.eprintf("\n%s aborted.\n", action_name)
			return false
		}
		trimmed := strings.trim_space(line)
		candidate := ""
		if len(trimmed) == 0 {
			delete(line)
			candidate = strings.clone(proposed)
		} else {
			candidate = strings.clone(trimmed)
			delete(line)
		}
		if os.exists(candidate) {
			fmt.eprintf(
				"File '%s' already exists and will not be overwritten.\n",
				candidate,
			)
			delete(candidate)
			continue
		}
		chosen = candidate
		break
	}

	err := lr_db.write_database_backup(&ctx.db, chosen)
	if !lr_sqlite3.ok(err) {
		fmt.eprintf(
			"Error: Failed to save database backup to '%s': %s\n",
			chosen,
			lr_sqlite3.error_message(&err),
		)
		return false
	}
	if log_info {
		fmt.printf("Saved database backup to '%s'.\n", chosen)
	}
	return true
}
