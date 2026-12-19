package lr_thumb_cli

import "core:fmt"
import "core:os"
import "core:strings"
import "../lr_cliutil"
import "../lr_platform"
import "../lr_sqlite3"
import "../lr_thumb_core"
import "../lr_thumb_db"

handle_export_command :: proc(
	ctx: ^Thumb_Cli_Context,
	args: []string,
) -> int {
	sha256 := ""
	size := lr_thumb_core.DEFAULT_THUMB_SIZE
	format := lr_thumb_core.Thumb_Format.Webp
	output_path := ""
	print_path := false

	cur := lr_cliutil.make_arg_cursor(args, 1)
	for lr_cliutil.cursor_has_more(&cur) {
		a := lr_cliutil.cursor_next(&cur)
		switch a {
		case "--size":
			v, ok := lr_cliutil.cursor_next_value(&cur, a)
			if !ok {
				return 1
			}
			parsed, pok := lr_thumb_core.parse_size_token(v)
			if !pok {
				fmt.eprintf("Error: Invalid --size '%s'.\n", v)
				return 1
			}
			size = parsed
		case "--format":
			v, ok := lr_cliutil.cursor_next_value(&cur, a)
			if !ok {
				return 1
			}
			parsed, pok := lr_thumb_core.parse_thumb_format(v)
			if !pok {
				fmt.eprintf("Error: Invalid --format '%s'.\n", v)
				return 1
			}
			format = parsed
		case "-o", "--output":
			v, ok := lr_cliutil.cursor_next_value(&cur, a)
			if !ok {
				return 1
			}
			output_path = v
		case "--print-path":
			print_path = true
		case:
			if strings.has_prefix(a, "-") {
				fmt.eprintf("Error: Unknown option '%s' for export.\n", a)
				return 1
			}
			if len(sha256) > 0 {
				fmt.eprintf("Error: Unexpected extra argument '%s' for export.\n", a)
				return 1
			}
			sha256 = a
		}
	}

	if len(sha256) == 0 {
		fmt.eprintln(
			"Error: Usage: listremo-thumb export <sha256> [--size <N|preset>] [--format <fmt>] (-o <path> | --print-path)",
		)
		return 1
	}
	if (len(output_path) == 0 && !print_path) ||
	   (len(output_path) > 0 && print_path) {
		fmt.eprintln("Error: Specify exactly one of -o/--output or --print-path.")
		return 1
	}

	rec, found, err := lr_thumb_db.thumb_get(
		&ctx.db_ctx.db,
		lr_thumb_core.Thumb_Key{
			sha256   = sha256,
			max_size = size,
			format   = format,
		},
	)
	if !lr_sqlite3.ok(err) {
		fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&err))
		return 1
	}
	if !found {
		fmt.eprintf(
			"Error: Thumbnail not found for sha256='%s', size=%d, format=%s.\n",
			sha256,
			size,
			lr_thumb_core.format_to_string(format),
		)
		return 1
	}
	defer lr_thumb_core.destroy_thumb_record(&rec)

	if print_path {
		if rec.storage_kind != .Dir {
			fmt.eprintln(
				"Error: Thumbnail is stored inline in SQLite and has no external file path.",
			)
			return 1
		}
		full := lr_thumb_core.resolve_external_path(
			ctx.data_dir,
			rec.rel_path,
			context.temp_allocator,
		)
		fmt.println(full)
		return 0
	}

	raw_bytes: []u8
	owned_ext := false
	defer if owned_ext {
		delete(raw_bytes)
	}

	if rec.storage_kind == .Db {
		raw_bytes = rec.data
	} else {
		full := lr_thumb_core.resolve_external_path(
			ctx.data_dir,
			rec.rel_path,
			context.temp_allocator,
		)
		loaded, rerr := os.read_entire_file(full, context.allocator)
		if rerr != nil {
			fmt.eprintf(
				"Error: External thumbnail file missing on disk: '%s'.\n",
				full,
			)
			return 1
		}
		raw_bytes = loaded
		owned_ext = true
	}

	if werr := lr_platform.write_file_atomic(output_path, raw_bytes); werr != nil {
		fmt.eprintf(
			"Error: Failed to write thumbnail to '%s': %v\n",
			output_path,
			werr,
		)
		return 1
	}
	return 0
}
