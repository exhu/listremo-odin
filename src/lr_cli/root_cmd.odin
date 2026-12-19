package lr_cli

import "core:fmt"
import "../lr_cliutil"
import "../lr_db"
import "../lr_model"
import "../lr_output"
import "../lr_sqlite3"

handle_root_command :: proc(
	ctx: ^lr_cliutil.Db_Context,
	args: []string,
	opts: lr_output.Output_Options,
) -> int {
	if len(args) < 2 {
		fmt.eprintln("Error: Missing root subcommand. Usage: listremo root <add|remove|set-path|list>")
		return 1
	}

	sub := args[1]
	switch sub {
	case "add":
		if !lr_cliutil.require_writable(ctx) {
			return 1
		}
		if len(args) < 4 {
			fmt.eprintln("Error: Usage: listremo root add <name> <path>")
			return 1
		}
		name := args[2]
		raw_path := args[3]
		if msg := lr_model.check_root_name_error(name); len(msg) > 0 {
			fmt.eprintf("Error: %s\n", msg)
			return 1
		}
		if msg := lr_model.check_root_path_error(raw_path); len(msg) > 0 {
			fmt.eprintf("Error: %s\n", msg)
			return 1
		}
		norm_path, nok := lr_model.normalize_root_path(raw_path)
		if !nok {
			fmt.eprintf("Error: Failed to normalize path '%s'.\n", raw_path)
			return 1
		}
		defer delete(norm_path)

		_, err := lr_db.root_add(&ctx.db, name, norm_path)
		if !lr_sqlite3.ok(err) {
			fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&err))
			return 1
		}
		lr_output.info(
			opts,
			fmt.tprintf("Registered root '%s' -> '%s'", name, norm_path),
		)
		return 0

	case "remove":
		if !lr_cliutil.require_writable(ctx) {
			return 1
		}
		if len(args) < 3 {
			fmt.eprintln("Error: Usage: listremo root remove <name>")
			return 1
		}
		name := args[2]
		removed, err := lr_db.root_remove(&ctx.db, name)
		if !lr_sqlite3.ok(err) {
			fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&err))
			return 1
		}
		if !removed {
			fmt.eprintf("Error: Root '%s' not found.\n", name)
			return 1
		}
		lr_output.info(
			opts,
			fmt.tprintf("Removed root '%s' and cataloged entries.", name),
		)
		return 0

	case "set-path":
		if !lr_cliutil.require_writable(ctx) {
			return 1
		}
		if len(args) < 4 {
			fmt.eprintln("Error: Usage: listremo root set-path <name> <new_path>")
			return 1
		}
		name := args[2]
		raw_path := args[3]
		if len(name) == 0 {
			fmt.eprintln("Error: Root name cannot be empty.")
			return 1
		}
		if msg := lr_model.check_root_path_error(raw_path); len(msg) > 0 {
			fmt.eprintf("Error: %s\n", msg)
			return 1
		}
		norm_path, nok := lr_model.normalize_root_path(raw_path)
		if !nok {
			fmt.eprintf("Error: Failed to normalize path '%s'.\n", raw_path)
			return 1
		}
		defer delete(norm_path)

		updated, err := lr_db.root_set_path(&ctx.db, name, norm_path)
		if !lr_sqlite3.ok(err) {
			fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&err))
			return 1
		}
		if !updated {
			fmt.eprintf("Error: Root '%s' not found.\n", name)
			return 1
		}
		lr_output.info(
			opts,
			fmt.tprintf("Updated path for '%s' -> '%s'", name, norm_path),
		)
		return 0

	case "list":
		if len(args) > 3 {
			fmt.eprintln("Error: Usage: listremo root list [pattern]")
			return 1
		}
		pattern := args[2] if len(args) == 3 else ""
		summaries, err := lr_db.root_list(&ctx.db, pattern)
		if !lr_sqlite3.ok(err) {
			fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&err))
			return 1
		}
		defer lr_model.destroy_root_summaries(summaries)
		if !lr_output.output_roots(summaries, opts) {
			return 1
		}
		return 0

	case:
		fmt.eprintf(
			"Error: Unknown root subcommand '%s'. Usage: listremo root <add|remove|set-path|list>\n",
			sub,
		)
		return 1
	}
}
