package lr_platform

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:testing"

@(test)
test_pid_and_hostname :: proc(t: ^testing.T) {
	pid := get_pid()
	testing.expect(t, pid > 0)
	testing.expect(t, is_pid_alive(pid))
	testing.expect(t, !is_pid_alive(-1))
	testing.expect(t, !is_pid_alive(0))

	host := get_local_hostname()
	defer delete(host)
	testing.expect(t, len(host) > 0)

	free_bytes, ok := get_device_free_space("/tmp")
	testing.expect(t, ok && free_bytes > 0)

	testing.expect(t, get_terminal_width(1) > 0)
	testing.expect(t, is_executable_available("sh"))
	testing.expect(t, !is_executable_available("definitely_nonexistent_bin_xyz"))
}

@(test)
test_write_file_atomic :: proc(t: ^testing.T) {
	tmp_base := get_temp_dir(context.temp_allocator)
	dir := fmt.tprintf("%s/lr_plat_test_%d_%d", tmp_base, get_pid(), get_tid())
	defer os.remove_all(dir)

	dest, _ := filepath.join({dir, "sub", "hello.txt"}, context.temp_allocator)
	payload := transmute([]u8)string("atomic content")
	err := write_file_atomic(dest, payload)
	testing.expect(t, err == nil, "write_file_atomic failed")

	got, rerr := os.read_entire_file(dest, context.allocator)
	testing.expect(t, rerr == nil)
	defer delete(got)
	testing.expect_value(t, string(got), "atomic content")
}
