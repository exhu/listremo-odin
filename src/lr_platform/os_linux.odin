package lr_platform

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/linux"
import "core:sys/posix"

Winsize :: struct {
	ws_row:    u16,
	ws_col:    u16,
	ws_xpixel: u16,
	ws_ypixel: u16,
}

get_pid :: proc() -> i32 {
	return i32(posix.getpid())
}

get_tid :: proc() -> u64 {
	return u64(linux.gettid())
}

is_pid_alive :: proc(pid: i32) -> bool {
	if pid <= 0 {
		return false
	}
	res := posix.kill(posix.pid_t(pid), posix.Signal(0))
	if res == .OK {
		return true
	}
	return posix.errno() != .ESRCH
}

get_device_free_space :: proc(path: string) -> (free_bytes: u64, ok: bool) {
	if len(path) == 0 {
		return 0, false
	}
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	st: posix.statvfs_t
	if posix.statvfs(cpath, &st) != .OK {
		return 0, false
	}
	block_size := u64(st.f_frsize) if st.f_frsize != 0 else u64(st.f_bsize)
	return u64(st.f_bavail) * block_size, true
}

is_tty :: proc(fd: i32) -> bool {
	return bool(posix.isatty(posix.FD(fd)))
}

is_stdout_tty :: proc() -> bool {
	return is_tty(i32(posix.STDOUT_FILENO))
}

get_terminal_width :: proc(fd: i32 = 1) -> int {
	ws: Winsize
	if linux.ioctl(linux.Fd(fd), linux.TIOCGWINSZ, uintptr(&ws)) == 0 &&
	   ws.ws_col > 0 {
		return int(ws.ws_col)
	}
	return 80
}

get_local_hostname :: proc(allocator := context.allocator) -> string {
	buf: [256]u8
	if posix.gethostname(raw_data(buf[:]), len(buf) - 1) == .OK {
		n := 0
		for n < len(buf) && buf[n] != 0 {
			n += 1
		}
		if n > 0 {
			return strings.clone(string(buf[:n]), allocator)
		}
	}
	if h, ok := os.lookup_env("HOSTNAME", context.temp_allocator);
	   ok && len(h) > 0 {
		return strings.clone(h, allocator)
	}
	if h, ok := os.lookup_env("HOST", context.temp_allocator);
	   ok && len(h) > 0 {
		return strings.clone(h, allocator)
	}
	return strings.clone("localhost", allocator)
}

write_file_atomic :: proc(dest_path: string, data: []u8) -> os.Error {
	parent := filepath.dir(dest_path)
	if len(parent) > 0 && parent != "." && !os.exists(parent) {
		if err := os.make_directory_all(parent); err != nil {
			return err
		}
	}

	tmp_path := fmt.tprintf(
		"%s.tmp.%d.%d",
		dest_path,
		get_pid(),
		get_tid(),
	)
	if err := os.write_entire_file(tmp_path, data); err != nil {
		_ = os.remove(tmp_path)
		return err
	}
	if err := os.rename(tmp_path, dest_path); err != nil {
		_ = os.remove(tmp_path)
		return err
	}
	return nil
}

is_executable_available :: proc(name: string) -> bool {
	if len(name) == 0 {
		return false
	}
	if strings.contains_rune(name, '/') {
		cpath := strings.clone_to_cstring(name, context.temp_allocator)
		return posix.access(cpath, {.X_OK}) == .OK && os.is_file(name)
	}
	path_env, ok := os.lookup_env("PATH", context.temp_allocator)
	if !ok || len(path_env) == 0 {
		return false
	}
	it := path_env
	for dir in strings.split_iterator(&it, ":") {
		if len(dir) == 0 {
			continue
		}
		candidate, jerr := filepath.join(
			{dir, name},
			context.temp_allocator,
		)
		if jerr != nil {
			continue
		}
		cpath := strings.clone_to_cstring(candidate, context.temp_allocator)
		if posix.access(cpath, {.X_OK}) == .OK && os.is_file(candidate) {
			return true
		}
	}
	return false
}

get_temp_dir :: proc(allocator := context.allocator) -> string {
	if d, ok := os.lookup_env("TMPDIR", context.temp_allocator);
	   ok && len(d) > 0 {
		return strings.clone(d, allocator)
	}
	return strings.clone("/tmp", allocator)
}

get_home_dir :: proc(allocator := context.allocator) -> string {
	if h, ok := os.lookup_env("HOME", context.temp_allocator);
	   ok && len(h) > 0 {
		return strings.clone(h, allocator)
	}
	return strings.clone("", allocator)
}
