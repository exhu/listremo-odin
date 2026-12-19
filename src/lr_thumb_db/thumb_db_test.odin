package lr_thumb_db

import "core:testing"
import "../lr_sqlite3"
import "../lr_thumb_core"

@(test)
test_thumbs_db_crud_and_best_match :: proc(t: ^testing.T) {
	res, err := open_thumbs_database_checked(":memory:")
	testing.expect(t, lr_sqlite3.ok(err))
	defer lr_sqlite3.close(&res.db)
	testing.expect_value(t, res.db_schema_version, THUMB_SCHEMA_VERSION)
	testing.expect(t, !res.is_read_only)

	blob := []u8{1, 2, 3, 4}
	recs := []lr_thumb_core.Thumb_Record{
		{
			sha256       = "abcdef0123456789",
			max_size     = 128,
			format       = .Jpeg,
			width        = 128,
			height       = 96,
			byte_size    = 4,
			quality      = 80,
			storage_kind = .Db,
			data         = blob,
			created_at   = 100,
		},
		{
			sha256       = "abcdef0123456789",
			max_size     = 256,
			format       = .Webp,
			width        = 256,
			height       = 192,
			byte_size    = 50000,
			quality      = 80,
			storage_kind = .Dir,
			rel_path     = "256/webp/ab/cd/abcdef0123456789.webp",
			created_at   = 101,
		},
	}
	testing.expect(t, lr_sqlite3.ok(thumb_upsert_batch(&res.db, recs)))

	best, found, berr := thumb_find_best(
		&res.db,
		lr_thumb_core.Thumb_Query{sha256 = "abcdef0123456789"},
	)
	testing.expect(t, lr_sqlite3.ok(berr) && found)
	defer lr_thumb_core.destroy_thumb_record(&best)
	testing.expect_value(t, best.max_size, u32(256))
	testing.expect_value(t, best.format, lr_thumb_core.Thumb_Format.Webp)

	plan, perr := thumb_plan_delete(&res.db, Thumb_Delete_Filter{})
	testing.expect(t, lr_sqlite3.ok(perr))
	testing.expect_value(t, plan.db_count, u64(1))
	testing.expect_value(t, plan.dir_count, u64(1))

	dres, derr := thumb_delete_by_filter(
		&res.db,
		Thumb_Delete_Filter{has_storage = true, storage_kind = .Dir},
	)
	testing.expect(t, lr_sqlite3.ok(derr))
	defer {
		for p in dres.external_paths {
			delete(p)
		}
		delete(dres.external_paths)
	}
	testing.expect_value(t, dres.deleted_rows, u64(1))
	testing.expect_value(t, len(dres.external_paths), 1)
}
