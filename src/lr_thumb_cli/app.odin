package lr_thumb_cli

import "core:fmt"
import "core:strconv"
import "core:strings"
import "../lr_cliutil"
import "../lr_db"
import "../lr_model"
import "../lr_sqlite3"
import "../lr_thumb_db"

@(private)
Thumb_Global_Options :: struct {
	cli_db:          string,
	cli_thumbs_db:   string,
	cli_data_dir:    string,
	busy_timeout_ms: u32,
	show_help:       bool,
}

@(private)
parse_thumb_global_options :: proc(
	args: []string,
	allocator := context.allocator,
) -> (
	g: Thumb_Global_Options,
	remaining: []string,
	ok: bool,
) {
	g.busy_timeout_ms = lr_db.DEFAULT_BUSY_TIMEOUT_MS
	rem := make([dynamic]string, 0, len(args), allocator)
	if len(args) > 0 {
		append(&rem, args[0])
	}

	take_val :: proc(
		args: []string,
		i: ^int,
		flag: string,
	) -> (
		string,
		bool,
	) {
		if i^ + 1 >= len(args) {
			fmt.eprintf("Error: Option '%s' requires a value.\n", flag)
			return "", false
		}
		i^ += 1
		return args[i^], true
	}

	for i := 1; i < len(args); i += 1 {
		a := args[i]
		switch a {
		case "-h", "--help":
			g.show_help = true
		case "--db":
			v, vok := take_val(args, &i, a)
			if !vok {
				delete(rem)
				return {}, nil, false
			}
			g.cli_db = v
		case "--thumbs-db":
			v, vok := take_val(args, &i, a)
			if !vok {
				delete(rem)
				return {}, nil, false
			}
			g.cli_thumbs_db = v
		case "--data-dir":
			v, vok := take_val(args, &i, a)
			if !vok {
				delete(rem)
				return {}, nil, false
			}
			g.cli_data_dir = v
		case "--busy-timeout":
			v, vok := take_val(args, &i, a)
			if !vok {
				delete(rem)
				return {}, nil, false
			}
			parsed, pok := strconv.parse_u64_of_base(v, 10)
			if !pok || parsed > u64(max(u32)) {
				fmt.eprintf("Error: Invalid --busy-timeout '%s'.\n", v)
				delete(rem)
				return {}, nil, false
			}
			g.busy_timeout_ms = u32(parsed)
		case:
			append(&rem, a)
		}
	}
	return g, rem[:], true
}

run_thumb_app :: proc(args: []string) -> int {
	g, rem, gok := parse_thumb_global_options(args)
	if !gok {
		return 1
	}
	defer delete(rem)

	if g.show_help || len(rem) <= 1 || rem[1] == "help" {
		print_thumb_usage()
		return 0
	}

	if strings.has_prefix(rem[1], "-") {
		fmt.eprintf(
			"Error: Unrecognized option '%s'. Run 'listremo-thumb help'.\n",
			rem[1],
		)
		return 1
	}

	catalog_db_path := lr_model.resolve_db_path(g.cli_db)
	defer delete(catalog_db_path)

	thumbs_db_path := lr_model.resolve_thumbs_db_path(g.cli_thumbs_db)
	defer delete(thumbs_db_path)

	data_dir := lr_model.resolve_thumbs_data_dir(thumbs_db_path, g.cli_data_dir)
	defer delete(data_dir)

	opened, oerr := lr_thumb_db.open_thumbs_database_checked(
		thumbs_db_path,
		g.busy_timeout_ms,
	)
	if !lr_sqlite3.ok(oerr) {
		fmt.eprintf(
			"Error: Failed to open thumbnails database '%s': %s\n",
			thumbs_db_path,
			lr_sqlite3.error_message(&oerr),
		)
		return 1
	}

	ctx := Thumb_Cli_Context{
		db_ctx = lr_cliutil.Db_Context{
			db                 = opened.db,
			db_path            = thumbs_db_path,
			db_schema_version  = opened.db_schema_version,
			app_schema_version = lr_thumb_db.THUMB_SCHEMA_VERSION,
			is_read_only       = opened.is_read_only,
			busy_timeout_ms    = g.busy_timeout_ms,
			migrate_cmd_hint   = "listremo-thumb migrate",
		},
		catalog_db_path = catalog_db_path,
		data_dir        = data_dir,
		busy_timeout_ms = g.busy_timeout_ms,
	}
	defer lr_sqlite3.close(&ctx.db_ctx.db)

	if ctx.db_ctx.is_read_only {
		fmt.eprintf(
			"Warning: Thumbnails database schema version (%d) differs from application version (%d).\n",
			ctx.db_ctx.db_schema_version,
			lr_thumb_db.THUMB_SCHEMA_VERSION,
		)
		fmt.eprintln(
			"Opening thumbnails database in read-only mode. Run 'listremo-thumb migrate' to upgrade.",
		)
	}

	sub_args := rem[1:]
	switch sub_args[0] {
	case "generate":
		return handle_generate_command(&ctx, sub_args)
	case "delete":
		return handle_delete_command(&ctx, sub_args)
	case "prune":
		return handle_prune_command(&ctx, sub_args)
	case "status":
		return handle_status_command(&ctx, sub_args)
	case "export":
		return handle_export_command(&ctx, sub_args)
	case "migrate":
		return handle_migrate_command(&ctx, sub_args)
	case "help":
		print_thumb_usage()
		return 0
	case:
		fmt.eprintf(
			"Error: Unknown subcommand '%s'. Run 'listremo-thumb help'.\n",
			sub_args[0],
		)
		return 1
	}
}
