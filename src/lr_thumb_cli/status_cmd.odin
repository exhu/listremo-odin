package lr_thumb_cli

import "core:fmt"
import "../lr_cliutil"
import "../lr_model"
import "../lr_sqlite3"
import "../lr_thumb_core"
import "../lr_thumb_db"

handle_status_command :: proc(
	ctx: ^Thumb_Cli_Context,
	args: []string,
) -> int {
	show_paths := false
	cur := lr_cliutil.make_arg_cursor(args, 1)
	for lr_cliutil.cursor_has_more(&cur) {
		a := lr_cliutil.cursor_next(&cur)
		if a == "--paths" {
			show_paths = true
		} else {
			fmt.eprintf("Error: Unexpected argument '%s' for status.\n", a)
			return 1
		}
	}

	ro_suffix := ", read-only" if ctx.db_ctx.is_read_only else ""
	fmt.printf("Thumbnails DB: %s\n", ctx.db_ctx.db_path)
	fmt.printf("Schema version: %d%s\n", ctx.db_ctx.db_schema_version, ro_suffix)
	fmt.printf("Data dir: %s\n", ctx.data_dir)

	stats, err := lr_thumb_db.thumb_collect_stats(&ctx.db_ctx.db)
	if !lr_sqlite3.ok(err) {
		fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&err))
		return 1
	}
	defer delete(stats)

	db_cnt: u64 = 0
	db_bytes: u64 = 0
	dir_cnt: u64 = 0
	dir_bytes: u64 = 0
	for s in stats {
		if s.storage_kind == .Db {
			db_cnt += s.count
			db_bytes += s.total_bytes
		} else {
			dir_cnt += s.count
			dir_bytes += s.total_bytes
		}
	}
	total_cnt := db_cnt + dir_cnt
	total_bytes := db_bytes + dir_bytes

	fmt.printf(
		"Total thumbnails: %d (%s)\n",
		total_cnt,
		lr_model.format_size_human(total_bytes, context.temp_allocator),
	)
	fmt.printf(
		"  Inline (db):  %d (%s)\n",
		db_cnt,
		lr_model.format_size_human(db_bytes, context.temp_allocator),
	)
	fmt.printf(
		"  External (dir): %d (%s)\n",
		dir_cnt,
		lr_model.format_size_human(dir_bytes, context.temp_allocator),
	)

	if len(stats) > 0 {
		fmt.println("\nBreakdown:")
		fmt.printf("%-8s %-8s %-8s %10s %12s\n", "SIZE", "FORMAT", "STORAGE", "COUNT", "BYTES")
		for s in stats {
			fmt.printf(
				"%-8d %-8s %-8s %10d %12s\n",
				s.max_size,
				lr_thumb_core.format_to_string(s.format),
				lr_thumb_core.storage_kind_to_string(s.storage_kind),
				s.count,
				lr_model.format_size_human(s.total_bytes, context.temp_allocator),
			)
		}
	}

	// Catalog coverage
	cat_db, cerr := lr_thumb_db.open_catalog_read_only(
		ctx.catalog_db_path,
		ctx.busy_timeout_ms,
	)
	if !lr_sqlite3.ok(cerr) {
		fmt.printf(
			"\nCatalog: unavailable (%s)\n",
			lr_sqlite3.error_message(&cerr),
		)
		return 1 if show_paths else 0
	}
	defer lr_sqlite3.close(&cat_db)

	thumb_hashes, th_err := lr_thumb_db.thumb_load_matching_hashes(
		&ctx.db_ctx.db,
		false,
		0,
		false,
		.Webp,
	)
	if !lr_sqlite3.ok(th_err) {
		fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&th_err))
		return 1
	}
	defer {
		for k in thumb_hashes {
			delete(k)
		}
		delete(thumb_hashes)
	}

	media_hashes, mh_err := lr_thumb_db.load_all_catalog_media_hashes(&cat_db)
	if !lr_sqlite3.ok(mh_err) {
		fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&mh_err))
		return 1
	}
	defer {
		for k in media_hashes {
			delete(k)
		}
		delete(media_hashes)
	}

	ref_hashes, rh_err := lr_thumb_db.load_all_referenced_hashes(&cat_db)
	if !lr_sqlite3.ok(rh_err) {
		fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&rh_err))
		return 1
	}
	defer {
		for k in ref_hashes {
			delete(k)
		}
		delete(ref_hashes)
	}

	covered: u64 = 0
	for h in media_hashes {
		if h in thumb_hashes {
			covered += 1
		}
	}
	missing := u64(len(media_hashes)) - covered

	unreferenced_rows: u64 = 0
	existing, ex_err := lr_thumb_db.thumb_load_all_existing(&ctx.db_ctx.db)
	if lr_sqlite3.ok(ex_err) {
		for r in existing {
			if !(r.sha256 in ref_hashes) {
				unreferenced_rows += 1
			}
		}
		lr_thumb_db.destroy_existing_rows(existing)
	}

	fmt.printf("\nCatalog: %s\n", ctx.catalog_db_path)
	fmt.printf("  Media hashes: %d\n", len(media_hashes))
	fmt.printf("  Covered:      %d\n", covered)
	fmt.printf("  Missing:      %d\n", missing)
	fmt.printf("  Unreferenced thumbnail rows: %d\n", unreferenced_rows)

	if show_paths {
		paths, perr := lr_thumb_db.load_catalog_paths_for_hashes(
			&cat_db,
			thumb_hashes,
		)
		if !lr_sqlite3.ok(perr) {
			fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&perr))
			return 1
		}
		defer {
			for p in paths {
				delete(p)
			}
			delete(paths)
		}
		fmt.printf("\nCatalog paths with thumbnails (%d):\n", len(paths))
		for p in paths {
			fmt.printf("  %s\n", p)
		}
	}
	return 0
}
