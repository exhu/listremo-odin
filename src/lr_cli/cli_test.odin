package lr_cli

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "../lr_platform"

@(test)
test_cli_root_sync_list_dup_import :: proc(t: ^testing.T) {
	tmp := lr_platform.get_temp_dir(context.temp_allocator)
	base := fmt.tprintf(
		"%s/lr_cli_e2e_%d_%d",
		tmp,
		lr_platform.get_pid(),
		lr_platform.get_tid(),
	)
	defer os.remove_all(base)

	r1_dir, _ := filepath.join({base, "r1"}, context.temp_allocator)
	r2_dir, _ := filepath.join({base, "r2"}, context.temp_allocator)
	_ = os.make_directory_all(r1_dir)
	_ = os.make_directory_all(r2_dir)

	f1, _ := filepath.join({r1_dir, "dup.txt"}, context.temp_allocator)
	f2, _ := filepath.join({r2_dir, "dup_copy.txt"}, context.temp_allocator)
	f3, _ := filepath.join({r1_dir, "only1.txt"}, context.temp_allocator)
	_ = os.write_entire_file(f1, transmute([]u8)string("same-content"))
	_ = os.write_entire_file(f2, transmute([]u8)string("same-content"))
	_ = os.write_entire_file(f3, transmute([]u8)string("unique-content"))

	db1 := fmt.tprintf("%s/cat1.db", base)
	db2 := fmt.tprintf("%s/cat2.db", base)
	csv_out := fmt.tprintf("%s/out.csv", base)
	html_out := fmt.tprintf("%s/out.html", base)

	testing.expect_value(
		t,
		run_app({"listremo", "--db", db1, "root", "add", "r1", r1_dir}),
		0,
	)
	testing.expect_value(
		t,
		run_app({"listremo", "--db", db1, "root", "add", "r2", r2_dir}),
		0,
	)
	testing.expect_value(
		t,
		run_app({"listremo", "--db", db1, "sync", "--all", "--no-backup", "--no-progress"}),
		0,
	)
	testing.expect_value(
		t,
		run_app({"listremo", "--db", db1, "--csv", "-o", csv_out, "duplicates"}),
		0,
	)
	csv_bytes, cerr := os.read_entire_file(csv_out, context.allocator)
	testing.expect(t, cerr == nil)
	defer delete(csv_bytes)
	testing.expect(t, strings.contains(string(csv_bytes), "dup.txt"))
	testing.expect(t, strings.contains(string(csv_bytes), "dup_copy.txt"))

	testing.expect_value(
		t,
		run_app({"listremo", "--db", db1, "--html", "-o", html_out, "list", "r1"}),
		0,
	)
	testing.expect(t, os.exists(html_out))

	// Import db1 into db2
	testing.expect_value(
		t,
		run_app({"listremo", "--db", db2, "import", db1, "--no-backup"}),
		0,
	)
}
