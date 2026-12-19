package lr_cli

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import "../lr_cliutil"
import "../lr_db"
import "../lr_model"
import "../lr_output"
import "../lr_sqlite3"

@(private)
IMPORT_BATCH_SIZE :: 1000

@(private)
Import_Batch_State :: struct {
	target_db:    ^lr_sqlite3.DB,
	dst_root_id:  i64,
	file_count:   u64,
	dir_count:    u64,
	err:          lr_sqlite3.Error,
	has_err:      bool,
}

@(private)
on_import_batch :: proc(batch: []lr_model.Entry, userdata: rawptr) -> bool {
	st := (^Import_Batch_State)(userdata)
	if err := lr_db.entry_upsert_batch(st.target_db, st.dst_root_id, batch);
	   !lr_sqlite3.ok(err) {
		st.err = err
		st.has_err = true
		return false
	}
	for e in batch {
		if e.rel_path == "." {
			continue
		}
		if e.is_dir {
			st.dir_count += 1
		} else {
			st.file_count += 1
		}
	}
	return true
}

@(private)
format_name_list :: proc(names: []string) -> string {
	if len(names) == 0 {
		return "none"
	}
	return strings.join(names, ", ", context.temp_allocator)
}

handle_import_command :: proc(
	ctx: ^lr_cliutil.Db_Context,
	args: []string,
	opts: lr_output.Output_Options,
) -> int {
	if !lr_cliutil.require_writable(ctx) {
		return 1
	}

	no_backup := false
	no_update := false
	source_db_path := ""
	patterns := make([dynamic]string, 0, 4)
	defer delete(patterns)

	cur := lr_cliutil.make_arg_cursor(args, 1)
	for lr_cliutil.cursor_has_more(&cur) {
		a := lr_cliutil.cursor_next(&cur)
		switch a {
		case "--no-backup":
			no_backup = true
		case "--no-update":
			no_update = true
		case:
			if strings.has_prefix(a, "-") {
				fmt.eprintf("Error: Unknown option '%s' for import.\n", a)
				return 1
			}
			if len(source_db_path) == 0 {
				source_db_path = a
			} else {
				append(&patterns, a)
			}
		}
	}

	if len(source_db_path) == 0 {
		fmt.eprintln(
			"Error: Usage: listremo import <db_file> [<root_pattern>...] [--no-backup] [--no-update]",
		)
		return 1
	}

	if !os.exists(source_db_path) || !os.is_file(source_db_path) {
		fmt.eprintf("Error: Source database '%s' does not exist.\n", source_db_path)
		return 1
	}

	if ctx.db_path != ":memory:" {
		src_abs, serr := os.get_absolute_path(source_db_path, context.temp_allocator)
		dst_abs, derr := os.get_absolute_path(ctx.db_path, context.temp_allocator)
		if serr == nil && derr == nil && src_abs == dst_abs {
			fmt.eprintln("Error: Source and destination databases must be different files.")
			return 1
		}
	}

	src_db, oerr := lr_db.open_read_only_database(
		source_db_path,
		ctx.busy_timeout_ms,
	)
	if !lr_sqlite3.ok(oerr) {
		fmt.eprintf(
			"Error: Failed to open source database '%s': %s\n",
			source_db_path,
			lr_sqlite3.error_message(&oerr),
		)
		return 1
	}
	defer lr_sqlite3.close(&src_db)

	src_ver, verr := lr_db.read_db_schema_version(&src_db)
	if !lr_sqlite3.ok(verr) {
		fmt.eprintf(
			"Error: Failed to read source database schema version: %s\n",
			lr_sqlite3.error_message(&verr),
		)
		return 1
	}
	if src_ver != ctx.db_schema_version {
		fmt.eprintf(
			"Error: Schema version mismatch (source: %d, destination: %d).\n",
			src_ver,
			ctx.db_schema_version,
		)
		return 1
	}

	src_roots, rok := resolve_multi_root_query(
		&src_db,
		patterns[:],
		false,
		source_db_path,
	)
	if !rok {
		return 1
	}
	defer lr_model.destroy_roots(src_roots)

	if !lr_cliutil.backup_if_requested(
		ctx,
		no_backup,
		"Import",
		opts.format == .Console,
	) {
		return 1
	}

	start_tick := time.tick_now()

	new_roots_list := make([dynamic]lr_model.Root, 0, len(src_roots))
	existing_roots_list := make([dynamic]lr_model.Root, 0, len(src_roots))
	defer delete(new_roots_list)
	defer delete(existing_roots_list)

	for r in src_roots {
		dst_r, found, ferr := lr_db.root_find_by_name(&ctx.db, r.name)
		if !lr_sqlite3.ok(ferr) {
			fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&ferr))
			return 1
		}
		if found {
			lr_model.destroy_root(&dst_r)
			append(&existing_roots_list, r)
		} else {
			append(&new_roots_list, r)
		}
	}

	imported_names := make([dynamic]string, 0, len(new_roots_list))
	updated_names := make([dynamic]string, 0, len(existing_roots_list))
	older_names := make([dynamic]string, 0, len(existing_roots_list))
	skipped_names := make([dynamic]string, 0, len(existing_roots_list))
	defer delete(imported_names)
	defer delete(updated_names)
	defer delete(older_names)
	defer delete(skipped_names)

	new_files: u64 = 0
	new_dirs: u64 = 0
	upd_files: u64 = 0
	upd_dirs: u64 = 0
	upd_removed: u64 = 0

	started, berr := lr_sqlite3.begin_immediate(&ctx.db)
	if !lr_sqlite3.ok(berr) {
		fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&berr))
		return 1
	}

	// Process new roots first.
	for src in new_roots_list {
		dst_id, ierr := lr_db.root_insert_imported(&ctx.db, src)
		if !lr_sqlite3.ok(ierr) {
			if started {
				lr_sqlite3.rollback(&ctx.db)
			}
			fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&ierr))
			return 1
		}

		ign, ign_err := lr_db.root_list_ignore_patterns(&src_db, src.id)
		if lr_sqlite3.ok(ign_err) && len(ign) > 0 {
			added_ign, aerr := lr_db.root_add_ignore_patterns(&ctx.db, dst_id, ign)
			for p in added_ign {
				delete(p)
			}
			delete(added_ign)
			for p in ign {
				delete(p)
			}
			delete(ign)
			if !lr_sqlite3.ok(aerr) {
				if started {
					lr_sqlite3.rollback(&ctx.db)
				}
				fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&aerr))
				return 1
			}
		} else {
			for p in ign {
				delete(p)
			}
			delete(ign)
		}

		bst := Import_Batch_State{
			target_db   = &ctx.db,
			dst_root_id = dst_id,
		}
		ferr := lr_db.entry_for_each_batch_by_root_id(
			&src_db,
			src.id,
			IMPORT_BATCH_SIZE,
			on_import_batch,
			&bst,
		)
		if !lr_sqlite3.ok(ferr) || bst.has_err {
			if started {
				lr_sqlite3.rollback(&ctx.db)
			}
			e := bst.err if bst.has_err else ferr
			fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&e))
			return 1
		}
		new_files += bst.file_count
		new_dirs += bst.dir_count
		append(&imported_names, src.name)
	}

	// Process existing roots.
	for src in existing_roots_list {
		if no_update {
			append(&skipped_names, src.name)
			continue
		}
		dst, found, ferr := lr_db.root_find_by_name(&ctx.db, src.name)
		if !lr_sqlite3.ok(ferr) || !found {
			if started {
				lr_sqlite3.rollback(&ctx.db)
			}
			fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&ferr))
			return 1
		}
		defer lr_model.destroy_root(&dst)

		// Merge source ignore patterns even if sync date is older/equal.
		ign, ign_err := lr_db.root_list_ignore_patterns(&src_db, src.id)
		if lr_sqlite3.ok(ign_err) && len(ign) > 0 {
			added_ign, aerr := lr_db.root_add_ignore_patterns(&ctx.db, dst.id, ign)
			for p in added_ign {
				delete(p)
			}
			delete(added_ign)
			for p in ign {
				delete(p)
			}
			delete(ign)
			if !lr_sqlite3.ok(aerr) {
				if started {
					lr_sqlite3.rollback(&ctx.db)
				}
				fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&aerr))
				return 1
			}
		} else {
			for p in ign {
				delete(p)
			}
			delete(ign)
		}

		is_newer := src.has_last_sync &&
			(!dst.has_last_sync || src.last_sync > dst.last_sync)
		if !is_newer {
			append(&older_names, src.name)
			continue
		}

		if uerr := lr_db.root_update_imported(&ctx.db, dst.id, src);
		   !lr_sqlite3.ok(uerr) {
			if started {
				lr_sqlite3.rollback(&ctx.db)
			}
			fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&uerr))
			return 1
		}

		cleared, cerr := lr_db.entry_clear_root(&ctx.db, dst.id)
		if !lr_sqlite3.ok(cerr) {
			if started {
				lr_sqlite3.rollback(&ctx.db)
			}
			fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&cerr))
			return 1
		}
		if cleared > 0 {
			upd_removed += u64(cleared)
		}

		bst := Import_Batch_State{
			target_db   = &ctx.db,
			dst_root_id = dst.id,
		}
		berr2 := lr_db.entry_for_each_batch_by_root_id(
			&src_db,
			src.id,
			IMPORT_BATCH_SIZE,
			on_import_batch,
			&bst,
		)
		if !lr_sqlite3.ok(berr2) || bst.has_err {
			if started {
				lr_sqlite3.rollback(&ctx.db)
			}
			e := bst.err if bst.has_err else berr2
			fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&e))
			return 1
		}
		upd_files += bst.file_count
		upd_dirs += bst.dir_count
		append(&updated_names, src.name)
	}

	if started {
		if cm_err := lr_sqlite3.commit(&ctx.db); !lr_sqlite3.ok(cm_err) {
			lr_sqlite3.rollback(&ctx.db)
			fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&cm_err))
			return 1
		}
	}

	elapsed_ms := i64(time.duration_milliseconds(time.tick_since(start_tick)))
	if opts.format == .Console {
		fmt.println("Import summary:")
		fmt.printf(
			"  New roots imported (%d): %s\n",
			len(imported_names),
			format_name_list(imported_names[:]),
		)
		fmt.printf(
			"  Roots updated (%d): %s\n",
			len(updated_names),
			format_name_list(updated_names[:]),
		)
		fmt.printf(
			"  Roots not updated (older/equal sync date) (%d): %s\n",
			len(older_names),
			format_name_list(older_names[:]),
		)
		fmt.printf(
			"  Roots skipped (--no-update) (%d): %s\n",
			len(skipped_names),
			format_name_list(skipped_names[:]),
		)
		fmt.printf(
			"  New entries added: %d files, %d dirs\n",
			new_files,
			new_dirs,
		)
		if len(updated_names) > 0 {
			fmt.printf(
				"  Updated entries: %d files, %d dirs (%d removed)\n",
				upd_files,
				upd_dirs,
				upd_removed,
			)
		}
		dur_str := lr_model.format_duration(elapsed_ms, context.temp_allocator)
		fmt.printf("  Total time: %s\n", dur_str)
	}
	return 0
}
