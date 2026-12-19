package lr_cli

import "core:fmt"
import "core:strconv"
import "core:strings"
import "../lr_cliutil"
import "../lr_db"
import "../lr_model"
import "../lr_output"
import "../lr_sqlite3"
import "../lr_thumb_core"
import "../lr_thumb_db"

@(private)
Global_Options :: struct {
	cli_db:             string,
	format_raw:         string,
	has_format:         bool,
	csv_flag:           bool,
	html_flag:          bool,
	output_path:        string,
	thumbs_db:          string,
	thumb_size_raw:     string,
	has_thumb_size:     bool,
	thumb_format_raw:   string,
	has_thumb_format:   bool,
	thumbs_data_dir:    string,
	has_thumbs_dir:     bool,
	color_raw:          string,
	full_hash:          bool,
	busy_timeout_ms:    u32,
	show_help:          bool,
}

@(private)
parse_global_options :: proc(
	args: []string,
	allocator := context.allocator,
) -> (
	g: Global_Options,
	remaining: []string,
	ok: bool,
) {
	g.color_raw = "auto"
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
		case "--format":
			v, vok := take_val(args, &i, a)
			if !vok {
				delete(rem)
				return {}, nil, false
			}
			g.format_raw = v
			g.has_format = true
		case "--csv":
			g.csv_flag = true
		case "--html":
			g.html_flag = true
		case "-o", "--output":
			v, vok := take_val(args, &i, a)
			if !vok {
				delete(rem)
				return {}, nil, false
			}
			g.output_path = v
		case "--thumbs-db":
			v, vok := take_val(args, &i, a)
			if !vok {
				delete(rem)
				return {}, nil, false
			}
			g.thumbs_db = v
		case "--thumb-size":
			v, vok := take_val(args, &i, a)
			if !vok {
				delete(rem)
				return {}, nil, false
			}
			g.thumb_size_raw = v
			g.has_thumb_size = true
		case "--thumb-format":
			v, vok := take_val(args, &i, a)
			if !vok {
				delete(rem)
				return {}, nil, false
			}
			g.thumb_format_raw = v
			g.has_thumb_format = true
		case "--thumbs-data-dir":
			v, vok := take_val(args, &i, a)
			if !vok {
				delete(rem)
				return {}, nil, false
			}
			g.thumbs_data_dir = v
			g.has_thumbs_dir = true
		case "--color":
			v, vok := take_val(args, &i, a)
			if !vok {
				delete(rem)
				return {}, nil, false
			}
			g.color_raw = v
		case "--full-hash":
			g.full_hash = true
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

@(private)
build_output_options :: proc(
	g: Global_Options,
) -> (
	opts: lr_output.Output_Options,
	owned_data_dir: string,
	ok: bool,
) {
	opts = lr_output.default_output_options()

	if g.csv_flag && g.html_flag {
		fmt.eprintln("Error: Cannot specify both --csv and --html.")
		return {}, "", false
	}

	if g.has_format {
		f, fok := lr_output.parse_output_format(g.format_raw)
		if !fok {
			fmt.eprintf(
				"Error: Invalid --format '%s' (expected console, csv, html).\n",
				g.format_raw,
			)
			return {}, "", false
		}
		opts.format = f
	}
	if g.csv_flag {
		opts.format = .Csv
	} else if g.html_flag {
		opts.format = .Html
	}

	cmode, cok := lr_output.parse_color_mode(g.color_raw)
	if !cok {
		fmt.eprintf(
			"Error: Invalid --color '%s' (expected auto, always, never).\n",
			g.color_raw,
		)
		return {}, "", false
	}

	opts.output_path = g.output_path
	opts.full_hash = g.full_hash
	opts.styler.enabled = opts.format == .Console &&
		len(opts.output_path) == 0 &&
		lr_output.should_colorize(cmode)

	if (g.has_thumb_size || g.has_thumb_format || g.has_thumbs_dir) &&
	   len(g.thumbs_db) == 0 {
		fmt.eprintln(
			"Error: --thumb-size, --thumb-format, and --thumbs-data-dir require --thumbs-db.",
		)
		return {}, "", false
	}

	if len(g.thumbs_db) > 0 {
		if opts.format != .Html || len(opts.output_path) == 0 {
			fmt.eprintln(
				"Error: --thumbs-db can only be used with HTML format and -o/--output.",
			)
			return {}, "", false
		}
		opts.thumbs.thumbs_db_path = g.thumbs_db
		opts.thumbs.busy_timeout_ms = g.busy_timeout_ms
		owned_data_dir = lr_model.resolve_thumbs_data_dir(
			g.thumbs_db,
			g.thumbs_data_dir,
		)
		opts.thumbs.data_dir = owned_data_dir

		if g.has_thumb_size {
			sz, sok := lr_thumb_core.parse_size_token(g.thumb_size_raw)
			if !sok {
				fmt.eprintf(
					"Error: Invalid --thumb-size '%s'.\n",
					g.thumb_size_raw,
				)
				delete(owned_data_dir)
				return {}, "", false
			}
			opts.thumbs.size = sz
			opts.thumbs.has_size = true
		}
		if g.has_thumb_format {
			tf, tok := lr_thumb_core.parse_thumb_format(g.thumb_format_raw)
			if !tok {
				fmt.eprintf(
					"Error: Invalid --thumb-format '%s'.\n",
					g.thumb_format_raw,
				)
				delete(owned_data_dir)
				return {}, "", false
			}
			opts.thumbs.format = tf
			opts.thumbs.has_format = true
		}
	}

	return opts, owned_data_dir, true
}

run_app :: proc(args: []string) -> int {
	g, rem, gok := parse_global_options(args)
	if !gok {
		return 1
	}
	defer delete(rem)

	if g.show_help || len(rem) <= 1 || rem[1] == "help" {
		print_usage()
		return 0
	}

	if strings.has_prefix(rem[1], "-") {
		fmt.eprintf(
			"Error: Unrecognized option '%s'. Run 'listremo help'.\n",
			rem[1],
		)
		return 1
	}

	opts, owned_thumbs_dir, ook := build_output_options(g)
	if !ook {
		return 1
	}
	defer delete(owned_thumbs_dir)

	if len(opts.thumbs.thumbs_db_path) > 0 {
		tres, terr := lr_thumb_db.open_thumbs_database_read_only(
			opts.thumbs.thumbs_db_path,
			opts.thumbs.busy_timeout_ms,
		)
		if !lr_sqlite3.ok(terr) {
			fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&terr))
			return 1
		}
		lr_sqlite3.close(&tres.db)
	}

	db_path := lr_model.resolve_db_path(g.cli_db)
	defer delete(db_path)

	opened, oerr := lr_db.open_database_checked(db_path, g.busy_timeout_ms)
	if !lr_sqlite3.ok(oerr) {
		fmt.eprintf(
			"Error: Failed to open database '%s': %s\n",
			db_path,
			lr_sqlite3.error_message(&oerr),
		)
		return 1
	}

	ctx := lr_cliutil.Db_Context{
		db                 = opened.db,
		db_path            = db_path,
		db_schema_version  = opened.db_schema_version,
		app_schema_version = lr_db.SCHEMA_VERSION,
		is_read_only       = opened.is_read_only,
		busy_timeout_ms    = g.busy_timeout_ms,
		migrate_cmd_hint   = "listremo migrate",
	}
	defer lr_sqlite3.close(&ctx.db)

	if ctx.is_read_only {
		fmt.eprintf(
			"Warning: Database schema version (%d) differs from application version (%d).\n",
			ctx.db_schema_version,
			lr_db.SCHEMA_VERSION,
		)
		fmt.eprintln(
			"Opening database in read-only mode. Run 'listremo migrate' to upgrade.",
		)
	}

	sub_args := rem[1:]
	switch sub_args[0] {
	case "root":
		return handle_root_command(&ctx, sub_args, opts)
	case "ignore":
		return handle_ignore_command(&ctx, sub_args)
	case "ignore-delete":
		return handle_ignore_delete_command(&ctx, sub_args)
	case "sync":
		return handle_sync_command(&ctx, sub_args, opts)
	case "import":
		return handle_import_command(&ctx, sub_args, opts)
	case "migrate":
		return handle_migrate_command(&ctx, sub_args, opts)
	case "list", "files":
		return handle_list_command(&ctx, sub_args, opts)
	case "duplicates":
		return handle_duplicates_command(&ctx, sub_args, opts)
	case "unique":
		return handle_unique_command(&ctx, sub_args, opts)
	case "help":
		print_usage()
		return 0
	case:
		fmt.eprintf(
			"Error: Unknown subcommand '%s'. Run 'listremo help'.\n",
			sub_args[0],
		)
		return 1
	}
}
