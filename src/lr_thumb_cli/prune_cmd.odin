package lr_thumb_cli

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "../lr_cliutil"
import "../lr_model"
import "../lr_sqlite3"
import "../lr_thumb_core"
import "../lr_thumb_db"

@(private)
collect_orphan_files_rec :: proc(
	base_dir: string,
	cur_dir: string,
	rel_prefix: string,
	keep_paths: map[string]struct{},
	orphans: ^[dynamic]string,
) {
	infos, err := os.read_all_directory_by_path(cur_dir, context.allocator)
	if err != nil {
		return
	}
	defer os.file_info_slice_delete(infos, context.allocator)

	for info in infos {
		child_rel :=
			strings.clone(info.name) if len(rel_prefix) == 0 else
			strings.concatenate({rel_prefix, "/", info.name})
		defer delete(child_rel)

		child_disk, jerr := filepath.join({cur_dir, info.name})
		if jerr != nil {
			continue
		}
		defer delete(child_disk)

		if info.type == .Directory {
			collect_orphan_files_rec(
				base_dir,
				child_disk,
				child_rel,
				keep_paths,
				orphans,
			)
			continue
		}
		if info.type != .Regular {
			continue
		}
		// Protect in-flight atomic writes.
		if strings.contains(info.name, ".tmp.") {
			continue
		}
		if !(child_rel in keep_paths) {
			append(orphans, strings.clone(child_rel))
		}
	}
}

handle_prune_command :: proc(
	ctx: ^Thumb_Cli_Context,
	args: []string,
) -> int {
	dry_run := false
	orphans_only := false
	vacuum := false
	no_backup := false

	cur := lr_cliutil.make_arg_cursor(args, 1)
	for lr_cliutil.cursor_has_more(&cur) {
		a := lr_cliutil.cursor_next(&cur)
		switch a {
		case "--dry-run":
			dry_run = true
		case "--orphans-only":
			orphans_only = true
		case "--vacuum":
			vacuum = true
		case "--no-backup":
			no_backup = true
		case:
			fmt.eprintf("Error: Unexpected argument '%s' for prune.\n", a)
			return 1
		}
	}

	if !dry_run {
		if !lr_cliutil.require_writable(&ctx.db_ctx) {
			return 1
		}
	}

	keys_to_delete := make([dynamic]lr_thumb_core.Thumb_Key)
	defer delete(keys_to_delete)
	row_ext_paths := make([dynamic]string)
	defer {
		for p in row_ext_paths {
			delete(p)
		}
		delete(row_ext_paths)
	}
	existing_rows: []lr_thumb_db.Thumb_Existing_Row
	defer lr_thumb_db.destroy_existing_rows(existing_rows)

	if !orphans_only {
		cat_db, cerr := lr_thumb_db.open_catalog_read_only(
			ctx.catalog_db_path,
			ctx.busy_timeout_ms,
		)
		if !lr_sqlite3.ok(cerr) {
			fmt.eprintf(
				"Error: Failed to open catalog DB: %s\n",
				lr_sqlite3.error_message(&cerr),
			)
			return 1
		}
		defer lr_sqlite3.close(&cat_db)

		ref_hashes, rerr := lr_thumb_db.load_all_referenced_hashes(&cat_db)
		if !lr_sqlite3.ok(rerr) {
			fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&rerr))
			return 1
		}
		defer {
			for k in ref_hashes {
				delete(k)
			}
			delete(ref_hashes)
		}

		eerr: lr_sqlite3.Error
		existing_rows, eerr = lr_thumb_db.thumb_load_all_existing(&ctx.db_ctx.db)
		if !lr_sqlite3.ok(eerr) {
			fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&eerr))
			return 1
		}

		for r in existing_rows {
			if !(r.sha256 in ref_hashes) {
				append(
					&keys_to_delete,
					lr_thumb_core.Thumb_Key{
						sha256   = r.sha256,
						max_size = r.max_size,
						format   = r.format,
					},
				)
				if r.storage_kind == .Dir && len(r.rel_path) > 0 {
					append(&row_ext_paths, strings.clone(r.rel_path))
				}
			}
		}
	}

	all_ext, aerr := lr_thumb_db.thumb_list_all_external_paths(&ctx.db_ctx.db)
	if !lr_sqlite3.ok(aerr) {
		fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&aerr))
		return 1
	}
	defer {
		for p in all_ext {
			delete(p)
		}
		delete(all_ext)
	}

	del_ext_set := make(map[string]struct{}, len(row_ext_paths), context.temp_allocator)
	for p in row_ext_paths {
		del_ext_set[p] = {}
	}
	keep_paths := make(map[string]struct{}, len(all_ext), context.temp_allocator)
	for p in all_ext {
		if !(p in del_ext_set) {
			keep_paths[p] = {}
		}
	}

	orphan_files := make([dynamic]string)
	defer {
		for p in orphan_files {
			delete(p)
		}
		delete(orphan_files)
	}
	if os.exists(ctx.data_dir) && os.is_dir(ctx.data_dir) {
		collect_orphan_files_rec(
			ctx.data_dir,
			ctx.data_dir,
			"",
			keep_paths,
			&orphan_files,
		)
	}

	if dry_run {
		fmt.printf(
			"Dry-run prune: %d unreferenced row(s), %d orphan external file(s).\n",
			len(keys_to_delete),
			len(orphan_files),
		)
		return 0
	}

	if len(keys_to_delete) == 0 && len(orphan_files) == 0 && !vacuum {
		fmt.println("Nothing to prune.")
		return 0
	}

	if len(keys_to_delete) > 0 || vacuum {
		if !lr_cliutil.backup_if_requested(&ctx.db_ctx, no_backup, "Prune", true) {
			return 1
		}
	}

	deleted_rows: u64 = 0
	if len(keys_to_delete) > 0 {
		derr: lr_sqlite3.Error
		deleted_rows, derr = lr_thumb_db.thumb_delete_by_keys(
			&ctx.db_ctx.db,
			keys_to_delete[:],
		)
		if !lr_sqlite3.ok(derr) {
			fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&derr))
			return 1
		}
	}

	st1 := lr_thumb_core.remove_external_rel_paths(ctx.data_dir, row_ext_paths[:])
	st2 := lr_thumb_core.remove_external_rel_paths(ctx.data_dir, orphan_files[:])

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

	total_removed := st1.removed_files + st2.removed_files
	total_freed := st1.freed_bytes + st2.freed_bytes
	fmt.printf(
		"Pruned %d unreferenced row(s); removed %d external/orphan file(s) (%s freed).\n",
		deleted_rows,
		total_removed,
		lr_model.format_size_human(total_freed, context.temp_allocator),
	)
	return 0
}
