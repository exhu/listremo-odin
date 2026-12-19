package lr_thumb_cli

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:testing"
import "../lr_db"
import "../lr_model"
import "../lr_platform"
import "../lr_sqlite3"
import "../lr_sync"

@(test)
test_thumb_cli_generate_status_export_delete :: proc(t: ^testing.T) {
	if !lr_platform.is_executable_available("ffmpeg") {
		return
	}

	tmp := lr_platform.get_temp_dir(context.temp_allocator)
	base := fmt.tprintf(
		"%s/lr_thumb_cli_%d_%d",
		tmp,
		lr_platform.get_pid(),
		lr_platform.get_tid(),
	)
	defer os.remove_all(base)

	media_dir, _ := filepath.join({base, "media"}, context.temp_allocator)
	_ = os.make_directory_all(media_dir)

	// Generate a tiny 32x32 red PNG using ffmpeg.
	img_path, _ := filepath.join({media_dir, "red.png"}, context.temp_allocator)
	state, stdout, stderr, perr := os.process_exec(
		os.Process_Desc{
			command = {
				"ffmpeg", "-y", "-nostdin", "-v", "error",
				"-f", "lavfi", "-i", "color=c=red:s=32x32:d=1",
				"-frames:v", "1", img_path,
			},
		},
		context.allocator,
	)
	delete(stdout)
	delete(stderr)
	testing.expect(t, perr == nil && state.exit_code == 0)

	cat_db_path := fmt.tprintf("%s/listremo.db", base)
	thumbs_db_path := fmt.tprintf("%s/thumbs.db", base)
	export_path := fmt.tprintf("%s/out.webp", base)

	// Populate catalog DB via lr_db + lr_sync.
	opened, oerr := lr_db.open_database_checked(cat_db_path)
	testing.expect(t, lr_sqlite3.ok(oerr))
	rid, _ := lr_db.root_add(&opened.db, "photos", media_dir)
	root, found, _ := lr_db.root_find_by_id(&opened.db, rid)
	testing.expect(t, found)
	stats, emsg, sok := lr_sync.sync_root(&opened.db, root, lr_sync.Sync_Options{})
	testing.expect(t, sok, emsg)
	lr_sync.destroy_sync_stats(&stats)
	delete(emsg)
	lr_model.destroy_root(&root)

	entries, _ := lr_db.entry_list_by_pattern(
		&opened.db,
		"photos",
		lr_db.List_Entries_Filter{type_filter = .File},
	)
	testing.expect_value(t, len(entries), 1)
	img_sha := entries[0].sha256
	lr_sqlite3.close(&opened.db)
	defer lr_model.destroy_entries(entries)

	// Generate inline thumbnail
	testing.expect_value(
		t,
		run_thumb_app(
			{
				"listremo-thumb",
				"--db", cat_db_path,
				"--thumbs-db", thumbs_db_path,
				"generate", "photos",
				"--sizes", "64",
				"--format", "webp",
				"--storage", "db",
				"--no-progress",
			},
		),
		0,
	)

	// Status
	testing.expect_value(
		t,
		run_thumb_app(
			{
				"listremo-thumb",
				"--db", cat_db_path,
				"--thumbs-db", thumbs_db_path,
				"status", "--paths",
			},
		),
		0,
	)

	// Export
	testing.expect_value(
		t,
		run_thumb_app(
			{
				"listremo-thumb",
				"--db", cat_db_path,
				"--thumbs-db", thumbs_db_path,
				"export", img_sha,
				"--size", "64",
				"--format", "webp",
				"-o", export_path,
			},
		),
		0,
	)
	testing.expect(t, os.exists(export_path))

	// Delete
	testing.expect_value(
		t,
		run_thumb_app(
			{
				"listremo-thumb",
				"--db", cat_db_path,
				"--thumbs-db", thumbs_db_path,
				"delete", "--all", "--no-backup", "--vacuum",
			},
		),
		0,
	)
}
