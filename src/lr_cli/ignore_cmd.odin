package lr_cli

import "core:fmt"
import "core:os"
import "../lr_cliutil"
import "../lr_db"
import "../lr_model"
import "../lr_sqlite3"

handle_ignore_command :: proc(
	ctx: ^lr_cliutil.Db_Context,
	args: []string,
) -> int {
	if len(args) < 2 || len(args) > 3 {
		fmt.eprintln("Error: Usage: listremo ignore <root-name-pattern> [ignore-list-file]")
		return 1
	}
	pattern := args[1]
	if len(pattern) == 0 {
		fmt.eprintln("Error: Root name pattern cannot be empty.")
		return 1
	}

	if len(args) == 2 {
		// Read-only view
		roots, rok := resolve_roots(&ctx.db, pattern, false)
		if !rok {
			return 1
		}
		defer lr_model.destroy_roots(roots)

		for r in roots {
			pats, err := lr_db.root_list_ignore_patterns(&ctx.db, r.id)
			if !lr_sqlite3.ok(err) {
				fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&err))
				return 1
			}
			if len(pats) == 0 {
				fmt.printf("%s: (no ignore patterns)\n", r.name)
			} else {
				fmt.printf("%s (%d):\n", r.name, len(pats))
				for p in pats {
					fmt.printf("  %s\n", p)
					delete(p)
				}
			}
			delete(pats)
		}
		return 0
	}

	// Add ignore patterns (writable)
	if !lr_cliutil.require_writable(ctx) {
		return 1
	}
	file_path := args[2]
	if !os.exists(file_path) || !os.is_file(file_path) {
		fmt.eprintf("Error: Ignore list file '%s' does not exist.\n", file_path)
		return 1
	}
	raw, rerr := os.read_entire_file(file_path, context.allocator)
	if rerr != nil {
		fmt.eprintf(
			"Error: Failed to read ignore list file '%s': %v\n",
			file_path,
			rerr,
		)
		return 1
	}
	defer delete(raw)

	pats := lr_model.parse_ignore_patterns(string(raw))
	defer {
		for p in pats {
			delete(p)
		}
		delete(pats)
	}

	roots, rok := resolve_roots(&ctx.db, pattern, false)
	if !rok {
		return 1
	}
	defer lr_model.destroy_roots(roots)

	for r in roots {
		added, err := lr_db.root_add_ignore_patterns(&ctx.db, r.id, pats)
		if !lr_sqlite3.ok(err) {
			fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&err))
			return 1
		}
		if len(added) > 0 {
			fmt.printf(
				"Updated ignore list for root '%s' (added %d):\n",
				r.name,
				len(added),
			)
			for p in added {
				fmt.printf("  + %s\n", p)
				delete(p)
			}
		} else {
			fmt.printf(
				"Ignore list for root '%s' already contains all specified patterns.\n",
				r.name,
			)
		}
		delete(added)
	}
	return 0
}

handle_ignore_delete_command :: proc(
	ctx: ^lr_cliutil.Db_Context,
	args: []string,
) -> int {
	if !lr_cliutil.require_writable(ctx) {
		return 1
	}
	if len(args) != 2 {
		fmt.eprintln("Error: Usage: listremo ignore-delete <root-name-pattern>")
		return 1
	}
	pattern := args[1]
	if len(pattern) == 0 {
		fmt.eprintln("Error: Root name pattern cannot be empty.")
		return 1
	}

	roots, rok := resolve_roots(&ctx.db, pattern, false)
	if !rok {
		return 1
	}
	defer lr_model.destroy_roots(roots)

	for r in roots {
		removed, err := lr_db.root_clear_ignore_patterns(&ctx.db, r.id)
		if !lr_sqlite3.ok(err) {
			fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&err))
			return 1
		}
		if len(removed) > 0 {
			fmt.printf(
				"Deleted ignore list for root '%s' (removed %d):\n",
				r.name,
				len(removed),
			)
			for p in removed {
				fmt.printf("  - %s\n", p)
				delete(p)
			}
		} else {
			fmt.printf("Root '%s' has no ignore patterns to delete.\n", r.name)
		}
		delete(removed)
	}
	return 0
}
