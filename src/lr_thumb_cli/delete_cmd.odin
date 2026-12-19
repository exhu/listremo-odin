package lr_thumb_cli

import "core:fmt"
import "core:slice"
import "core:strings"
import "../lr_cliutil"
import "../lr_model"
import "../lr_sqlite3"
import "../lr_thumb_core"
import "../lr_thumb_db"

handle_delete_command :: proc(
	ctx: ^Thumb_Cli_Context,
	args: []string,
) -> int {
	sizes := make([dynamic]u32)
	defer delete(sizes)
	seen_sizes := make(map[u32]struct{}, 8, context.temp_allocator)

	formats := make([dynamic]lr_thumb_core.Thumb_Format)
	defer delete(formats)
	seen_formats := make(
		map[lr_thumb_core.Thumb_Format]struct{},
		8,
		context.temp_allocator,
	)

	storage_kind := lr_thumb_core.Storage_Kind.Db
	has_storage := false
	all_flag := false
	dry_run := false
	vacuum := false
	no_backup := false

	cur := lr_cliutil.make_arg_cursor(args, 1)
	for lr_cliutil.cursor_has_more(&cur) {
		a := lr_cliutil.cursor_next(&cur)
		switch a {
		case "--size", "--sizes":
			v, ok := lr_cliutil.cursor_next_value(&cur, a)
			if !ok {
				return 1
			}
			parsed, emsg, pok := lr_thumb_core.parse_size_list(v)
			if !pok {
				fmt.eprintf("Error: %s\n", emsg)
				delete(emsg)
				return 1
			}
			for sz in parsed {
				if !(sz in seen_sizes) {
					seen_sizes[sz] = {}
					append(&sizes, sz)
				}
			}
			delete(parsed)
		case "--format", "--formats":
			v, ok := lr_cliutil.cursor_next_value(&cur, a)
			if !ok {
				return 1
			}
			it := v
			got_any := false
			for tok in strings.split_iterator(&it, ",") {
				tr := strings.trim_space(tok)
				if len(tr) == 0 {
					continue
				}
				f, fok := lr_thumb_core.parse_thumb_format(tr)
				if !fok {
					fmt.eprintf("Error: Invalid thumbnail format '%s'.\n", tr)
					return 1
				}
				got_any = true
				if !(f in seen_formats) {
					seen_formats[f] = {}
					append(&formats, f)
				}
			}
			if !got_any {
				fmt.eprintln("Error: Empty format list.")
				return 1
			}
		case "--storage":
			v, ok := lr_cliutil.cursor_next_value(&cur, a)
			if !ok {
				return 1
			}
			lower := strings.to_lower(strings.trim_space(v), context.temp_allocator)
			if lower == "all" {
				has_storage = false
			} else if sk, sok := lr_thumb_core.parse_storage_kind(lower); sok {
				storage_kind = sk
				has_storage = true
			} else {
				fmt.eprintf(
					"Error: Invalid --storage '%s' (expected all, db, dir).\n",
					v,
				)
				return 1
			}
		case "--all":
			all_flag = true
		case "--dry-run":
			dry_run = true
		case "--vacuum":
			vacuum = true
		case "--no-backup":
			no_backup = true
		case:
			fmt.eprintf("Error: Unexpected argument '%s' for delete.\n", a)
			return 1
		}
	}

	if len(sizes) == 0 && len(formats) == 0 && !all_flag {
		fmt.eprintln(
			"Error: Specify --size/--format filter(s) or pass --all to delete all thumbnails.",
		)
		return 1
	}

	if !dry_run {
		if !lr_cliutil.require_writable(&ctx.db_ctx) {
			return 1
		}
	}

	slice.sort(sizes[:])
	filter := lr_thumb_db.Thumb_Delete_Filter{
		sizes        = sizes[:],
		formats      = formats[:],
		storage_kind = storage_kind,
		has_storage  = has_storage,
	}

	plan, perr := lr_thumb_db.thumb_plan_delete(&ctx.db_ctx.db, filter)
	if !lr_sqlite3.ok(perr) {
		fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&perr))
		return 1
	}

	if dry_run {
		fmt.printf(
			"Dry-run delete: %d thumbnail(s) (%d inline [%s], %d external [%s])\n",
			lr_thumb_db.plan_total_count(plan),
			plan.db_count,
			lr_model.format_size_human(plan.db_bytes, context.temp_allocator),
			plan.dir_count,
			lr_model.format_size_human(plan.dir_bytes, context.temp_allocator),
		)
		return 0
	}

	if lr_thumb_db.plan_total_count(plan) == 0 && !vacuum {
		fmt.println("Nothing to delete.")
		return 0
	}

	if plan.dir_count > 0 {
		fmt.eprintf(
			"Warning: %d external thumbnail file(s) in '%s' will be deleted without backup.\n",
			plan.dir_count,
			ctx.data_dir,
		)
	}

	if !lr_cliutil.backup_if_requested(&ctx.db_ctx, no_backup, "Delete", true) {
		return 1
	}

	dres, derr := lr_thumb_db.thumb_delete_by_filter(&ctx.db_ctx.db, filter)
	if !lr_sqlite3.ok(derr) {
		fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&derr))
		return 1
	}
	defer {
		for p in dres.external_paths {
			delete(p)
		}
		delete(dres.external_paths)
	}

	ext_stats := lr_thumb_core.remove_external_rel_paths(
		ctx.data_dir,
		dres.external_paths,
	)

	if vacuum {
		if verr := lr_thumb_db.thumb_vacuum(&ctx.db_ctx.db);
		   !lr_sqlite3.ok(verr) {
			fmt.eprintf(
				"Error: VACUUM failed: %s\n",
				lr_sqlite3.error_message(&verr),
			)
			return 1
		}
	}

	fmt.printf(
		"Deleted %d thumbnail row(s); removed %d external file(s) (%s freed).\n",
		dres.deleted_rows,
		ext_stats.removed_files,
		lr_model.format_size_human(ext_stats.freed_bytes, context.temp_allocator),
	)
	return 0
}
