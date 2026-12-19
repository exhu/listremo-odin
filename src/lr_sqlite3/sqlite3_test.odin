package lr_sqlite3

import "core:testing"

@(test)
test_open_exec_prepare_bind_step :: proc(t: ^testing.T) {
	db, err := open(":memory:")
	testing.expect(t, ok(err), "open :memory: failed")
	defer close(&db)

	err = exec(
		&db,
		"CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, data BLOB);",
	)
	testing.expect(t, ok(err), "create table failed")

	stmt, perr := prepare(
		&db,
		"INSERT INTO items (name, data) VALUES (?, ?);",
	)
	testing.expect(t, ok(perr), "prepare insert failed")
	defer finalize(&stmt)

	payload := []u8{1, 2, 3, 255}
	testing.expect(t, ok(bind_text(&stmt, 1, "hello")))
	testing.expect(t, ok(bind_blob(&stmt, 2, payload)))

	res, serr := step(&stmt)
	testing.expect_value(t, res, Step_Result.Done)
	testing.expect(t, ok(serr))
	testing.expect_value(t, changes(&db), 1)
	testing.expect_value(t, last_insert_rowid(&db), i64(1))

	q, qerr := prepare(&db, "SELECT id, name, data FROM items;")
	testing.expect(t, ok(qerr))
	defer finalize(&q)

	res, serr = step(&q)
	testing.expect_value(t, res, Step_Result.Row)
	testing.expect(t, ok(serr))
	testing.expect_value(t, column_i64(&q, 0), i64(1))

	name := column_text(&q, 1)
	defer delete(name)
	testing.expect_value(t, name, "hello")

	blob := column_blob(&q, 2)
	defer delete(blob)
	testing.expect_value(t, len(blob), 4)
	testing.expect_value(t, blob[3], u8(255))
}

@(test)
test_transaction_and_query_only :: proc(t: ^testing.T) {
	db, err := open(":memory:")
	testing.expect(t, ok(err))
	defer close(&db)

	testing.expect(t, ok(exec(&db, "CREATE TABLE t (x INTEGER);")))

	started, berr := begin_immediate(&db)
	testing.expect(t, ok(berr) && started)
	testing.expect(t, in_transaction(&db))

	// Nested begin_immediate is a no-op.
	nested, nerr := begin_immediate(&db)
	testing.expect(t, ok(nerr) && !nested)

	testing.expect(t, ok(exec(&db, "INSERT INTO t VALUES (42);")))
	rollback(&db)
	testing.expect(t, !in_transaction(&db))

	cnt, found, cerr := query_i64_opt(&db, "SELECT COUNT(*) FROM t;")
	testing.expect(t, ok(cerr) && found && cnt == 0)

	testing.expect(t, ok(exec(&db, "PRAGMA query_only = ON;")))
	qo, qerr := is_query_only(&db)
	testing.expect(t, ok(qerr) && qo)

	was_qo, derr := disable_query_only(&db)
	testing.expect(t, ok(derr) && was_qo)
	testing.expect(t, ok(exec(&db, "INSERT INTO t VALUES (7);")))
	restore_query_only(&db, was_qo)

	qo2, _ := is_query_only(&db)
	testing.expect(t, qo2)
}
