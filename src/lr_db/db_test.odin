package lr_db

import "core:fmt"
import "core:os"
import "core:testing"
import "../lr_model"
import "../lr_platform"
import "../lr_sqlite3"

@(test)
test_open_checked_and_migrations :: proc(t: ^testing.T) {
	// 1. Fresh DB initializes directly to v4.
	res, err := open_database_checked(":memory:")
	testing.expect(t, lr_sqlite3.ok(err))
	defer lr_sqlite3.close(&res.db)
	testing.expect_value(t, res.db_schema_version, SCHEMA_VERSION)
	testing.expect(t, !res.is_read_only)

	// 2. Simulate a v1 DB and migrate v1 -> v4.
	v1_db, oerr := open_raw_connection(":memory:")
	testing.expect(t, lr_sqlite3.ok(oerr))
	defer lr_sqlite3.close(&v1_db)

	testing.expect(t, lr_sqlite3.ok(create_core_tables_v1(&v1_db)))
	testing.expect(t, lr_sqlite3.ok(insert_version_row(&v1_db, 1, 1000, 1000)))
	testing.expect(t, lr_sqlite3.ok(lr_sqlite3.exec(&v1_db, "PRAGMA query_only = ON;")))

	testing.expect(t, lr_sqlite3.ok(migrate_database(&v1_db, 1)))
	ver, verr := read_db_schema_version(&v1_db)
	testing.expect(t, lr_sqlite3.ok(verr) && ver == SCHEMA_VERSION)
	has_locks, _ := table_exists(&v1_db, "sync_locks")
	has_ignores, _ := table_exists(&v1_db, "root_ignores")
	has_fs, _ := column_exists(&v1_db, "roots", "free_space")
	testing.expect(t, has_locks && has_ignores && has_fs)
}

@(test)
test_roots_entries_staging_and_queries :: proc(t: ^testing.T) {
	res, err := open_database_checked(":memory:")
	testing.expect(t, lr_sqlite3.ok(err))
	defer lr_sqlite3.close(&res.db)

	id1, rerr := root_add(&res.db, "nas", "/mnt/nas")
	testing.expect(t, lr_sqlite3.ok(rerr) && id1 > 0)
	id2, rerr2 := root_add(&res.db, "usb", "/mnt/usb")
	testing.expect(t, lr_sqlite3.ok(rerr2) && id2 > 0)

	// Ignore patterns
	added, ierr := root_add_ignore_patterns(&res.db, id1, {"*~", "build/"})
	testing.expect(t, lr_sqlite3.ok(ierr) && len(added) == 2)
	for p in added {
		delete(p)
	}
	delete(added)

	// Stage & commit entries for nas
	batch1 := []lr_model.Entry{
		{
			rel_path = ".",
			name     = ".",
			is_dir   = true,
			size     = 100,
			mtime    = 10,
			sha256   = "root_hash",
		},
		{
			rel_path    = "a.txt",
			parent_path = ".",
			has_parent  = true,
			name        = "a.txt",
			is_dir      = false,
			size        = 100,
			mtime       = 10,
			sha256      = "dup_hash",
		},
		{
			rel_path    = "only_nas.txt",
			parent_path = ".",
			has_parent  = true,
			name        = "only_nas.txt",
			is_dir      = false,
			size        = 50,
			mtime       = 11,
			sha256      = "uniq_hash",
		},
	}
	testing.expect(t, lr_sqlite3.ok(entry_stage_batch(&res.db, id1, batch1)))
	testing.expect(
		t,
		lr_sqlite3.ok(
			entry_commit_staged_sync(
				&res.db,
				Sync_Save_Params{
					root_id        = id1,
					timestamp      = 2000,
					free_space     = 9999,
					has_free_space = true,
				},
			),
		),
	)

	// Stage & commit duplicate in usb
	batch2 := []lr_model.Entry{
		{
			rel_path    = "copy/a.txt",
			parent_path = "copy",
			has_parent  = true,
			name        = "a.txt",
			is_dir      = false,
			size        = 100,
			mtime       = 12,
			sha256      = "dup_hash",
		},
	}
	testing.expect(t, lr_sqlite3.ok(entry_stage_batch(&res.db, id2, batch2)))
	testing.expect(
		t,
		lr_sqlite3.ok(
			entry_commit_staged_sync(
				&res.db,
				Sync_Save_Params{root_id = id2, timestamp = 2001},
			),
		),
	)

	// Duplicates & unique
	dups, derr := entry_list_duplicates(
		&res.db,
		Hash_Query_Filter{type_filter = .File},
	)
	testing.expect(t, lr_sqlite3.ok(derr))
	defer lr_model.destroy_entries(dups)
	testing.expect_value(t, len(dups), 2)

	uniqs, uerr := entry_list_unique(
		&res.db,
		Hash_Query_Filter{type_filter = .File},
	)
	testing.expect(t, lr_sqlite3.ok(uerr))
	defer lr_model.destroy_entries(uniqs)
	testing.expect_value(t, len(uniqs), 1)
	testing.expect_value(t, uniqs[0].rel_path, "only_nas.txt")

	// Locks
	acq, _, lerr := acquire_sync_lock(
		&res.db,
		Lock_Request{root_id = id1, pid = 123, hostname = "box", started_at = 1},
	)
	testing.expect(t, lr_sqlite3.ok(lerr) && acq)

	acq2, existing, lerr2 := acquire_sync_lock(
		&res.db,
		Lock_Request{root_id = id1, pid = 456, hostname = "box", started_at = 2},
	)
	defer destroy_sync_lock_info(&existing)
	testing.expect(t, lr_sqlite3.ok(lerr2) && !acq2 && existing.pid == 123)

	rel, rerr3 := release_sync_lock(&res.db, id1, 123, "box")
	testing.expect(t, lr_sqlite3.ok(rerr3) && rel)
}

@(test)
test_backup_vacuum_into :: proc(t: ^testing.T) {
	tmp := lr_platform.get_temp_dir(context.temp_allocator)
	dir := fmt.tprintf(
		"%s/lr_db_bak_%d_%d",
		tmp,
		lr_platform.get_pid(),
		lr_platform.get_tid(),
	)
	defer os.remove_all(dir)
	_ = os.make_directory_all(dir)

	db_path := fmt.tprintf("%s/cat.db", dir)
	res, err := open_database_checked(db_path)
	testing.expect(t, lr_sqlite3.ok(err))
	defer lr_sqlite3.close(&res.db)

	_, rerr := root_add(&res.db, "r1", "/tmp")
	testing.expect(t, lr_sqlite3.ok(rerr))

	bak := propose_backup_path(db_path)
	defer delete(bak)
	testing.expect(t, lr_sqlite3.ok(write_database_backup(&res.db, bak)))
	testing.expect(t, os.exists(bak))
}
