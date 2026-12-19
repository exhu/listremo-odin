package lr_sync

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:testing"
import "../lr_db"
import "../lr_model"
import "../lr_platform"
import "../lr_sqlite3"

@(test)
test_hasher_and_merkle :: proc(t: ^testing.T) {
	tmp := lr_platform.get_temp_dir(context.temp_allocator)
	dir := fmt.tprintf(
		"%s/lr_sync_hash_%d_%d",
		tmp,
		lr_platform.get_pid(),
		lr_platform.get_tid(),
	)
	defer os.remove_all(dir)
	_ = os.make_directory_all(dir)

	fpath, _ := filepath.join({dir, "abc.txt"}, context.temp_allocator)
	_ = os.write_entire_file(fpath, transmute([]u8)string("abc"))

	h: File_Hasher
	file_hasher_init(&h)
	defer file_hasher_destroy(&h)

	// SHA-256("abc")
	got, err := hash_file(&h, fpath, 3)
	testing.expect(t, err == nil)
	defer delete(got)
	testing.expect_value(
		t,
		got,
		"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
	)

	// Empty file -> "0"
	empty_got, eerr := hash_file(&h, fpath, 0)
	testing.expect(t, eerr == nil)
	defer delete(empty_got)
	testing.expect_value(t, empty_got, lr_model.EMPTY_HASH)

	// Empty dir -> "0"
	ed := hash_directory(nil)
	defer delete(ed.sha256)
	testing.expect_value(t, ed.sha256, lr_model.EMPTY_HASH)
	testing.expect_value(t, ed.total_size, u64(0))

	// Deterministic Merkle order regardless of input order.
	c1 := []Child_Record{
		{name = "b.txt", is_dir = false, size = 2, sha256 = "222"},
		{name = "a.txt", is_dir = false, size = 1, sha256 = "111"},
	}
	c2 := []Child_Record{
		{name = "a.txt", is_dir = false, size = 1, sha256 = "111"},
		{name = "b.txt", is_dir = false, size = 2, sha256 = "222"},
	}
	r1 := hash_directory(c1)
	defer delete(r1.sha256)
	r2 := hash_directory(c2)
	defer delete(r2.sha256)
	testing.expect_value(t, r1.sha256, r2.sha256)
	testing.expect_value(t, r1.total_size, u64(3))
}

@(test)
test_sync_root_end_to_end :: proc(t: ^testing.T) {
	tmp := lr_platform.get_temp_dir(context.temp_allocator)
	dir := fmt.tprintf(
		"%s/lr_sync_e2e_%d_%d",
		tmp,
		lr_platform.get_pid(),
		lr_platform.get_tid(),
	)
	defer os.remove_all(dir)
	sub, _ := filepath.join({dir, "sub"}, context.temp_allocator)
	_ = os.make_directory_all(sub)

	f1, _ := filepath.join({dir, "hello.txt"}, context.temp_allocator)
	f2, _ := filepath.join({sub, "empty.txt"}, context.temp_allocator)
	f3, _ := filepath.join({dir, "skip.tmp"}, context.temp_allocator)
	_ = os.write_entire_file(f1, transmute([]u8)string("hello"))
	_ = os.write_entire_file(f2, nil)
	_ = os.write_entire_file(f3, transmute([]u8)string("ignored"))

	res, err := lr_db.open_database_checked(":memory:")
	testing.expect(t, lr_sqlite3.ok(err))
	defer lr_sqlite3.close(&res.db)

	rid, rerr := lr_db.root_add(&res.db, "testroot", dir)
	testing.expect(t, lr_sqlite3.ok(rerr))

	added_ign, _ := lr_db.root_add_ignore_patterns(&res.db, rid, {"*.tmp"})
	for p in added_ign {
		delete(p)
	}
	delete(added_ign)

	root, found, ferr := lr_db.root_find_by_id(&res.db, rid)
	testing.expect(t, lr_sqlite3.ok(ferr) && found)
	defer lr_model.destroy_root(&root)

	// First sync
	stats, emsg, ok := sync_root(&res.db, root, Sync_Options{})
	defer destroy_sync_stats(&stats)
	defer delete(emsg)
	testing.expect(t, ok, emsg)
	testing.expect_value(t, stats.file_count, u64(2))
	testing.expect_value(t, stats.dir_count, u64(1))
	testing.expect_value(t, len(stats.added_paths), 2)
	testing.expect_value(t, len(stats.ignored_paths), 1)

	// Second sync should reuse both hashes.
	stats2, emsg2, ok2 := sync_root(&res.db, root, Sync_Options{})
	defer destroy_sync_stats(&stats2)
	defer delete(emsg2)
	testing.expect(t, ok2, emsg2)
	testing.expect_value(t, stats2.reused_hashes, u64(2))
	testing.expect_value(t, len(stats2.added_paths), 0)

	// Remove empty.txt and re-sync -> should appear in removed_paths.
	_ = os.remove(f2)
	stats3, emsg3, ok3 := sync_root(&res.db, root, Sync_Options{})
	defer destroy_sync_stats(&stats3)
	defer delete(emsg3)
	testing.expect(t, ok3, emsg3)
	testing.expect_value(t, len(stats3.removed_paths), 1)
	testing.expect_value(t, stats3.removed_paths[0], "sub/empty.txt")
}
