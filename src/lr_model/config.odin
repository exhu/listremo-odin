package lr_model

import "core:os"
import "core:path/filepath"
import "core:strings"
import "../lr_platform"

resolve_data_dir :: proc(allocator := context.allocator) -> string {
	if xdg, ok := os.lookup_env("XDG_DATA_HOME", context.temp_allocator);
	   ok && len(xdg) > 0 {
		p, err := filepath.join({xdg, "listremo"}, allocator)
		if err == nil {
			return p
		}
	}
	home := lr_platform.get_home_dir(context.temp_allocator)
	if len(home) > 0 {
		p, err := filepath.join({home, ".local", "share", "listremo"}, allocator)
		if err == nil {
			return p
		}
	}
	return strings.clone(".local/share/listremo", allocator)
}

resolve_db_path :: proc(
	cli_db: string,
	allocator := context.allocator,
) -> string {
	if len(cli_db) > 0 {
		return strings.clone(cli_db, allocator)
	}
	if env_db, ok := os.lookup_env("LISTREMO_DB", context.temp_allocator);
	   ok && len(env_db) > 0 {
		return strings.clone(env_db, allocator)
	}
	data_dir := resolve_data_dir(context.temp_allocator)
	p, err := filepath.join({data_dir, "listremo.db"}, allocator)
	if err == nil {
		return p
	}
	return strings.clone("listremo.db", allocator)
}

resolve_thumbs_db_path :: proc(
	cli_db: string,
	allocator := context.allocator,
) -> string {
	if len(cli_db) > 0 {
		return strings.clone(cli_db, allocator)
	}
	if env_db, ok := os.lookup_env("LISTREMO_THUMBS_DB", context.temp_allocator);
	   ok && len(env_db) > 0 {
		return strings.clone(env_db, allocator)
	}
	data_dir := resolve_data_dir(context.temp_allocator)
	p, err := filepath.join({data_dir, "thumbs.db"}, allocator)
	if err == nil {
		return p
	}
	return strings.clone("thumbs.db", allocator)
}

resolve_thumbs_data_dir :: proc(
	thumbs_db_path: string,
	cli_dir: string,
	allocator := context.allocator,
) -> string {
	if len(cli_dir) > 0 {
		return strings.clone(cli_dir, allocator)
	}
	if env_dir, ok := os.lookup_env(
		"LISTREMO_THUMBS_DIR",
		context.temp_allocator,
	); ok && len(env_dir) > 0 {
		return strings.clone(env_dir, allocator)
	}
	if len(thumbs_db_path) > 0 && thumbs_db_path != ":memory:" {
		dir := filepath.dir(thumbs_db_path)
		if len(dir) > 0 && dir != "." {
			p, err := filepath.join({dir, "thumbs_data"}, allocator)
			if err == nil {
				return p
			}
		}
	}
	data_dir := resolve_data_dir(context.temp_allocator)
	p, err := filepath.join({data_dir, "thumbs_data"}, allocator)
	if err == nil {
		return p
	}
	return strings.clone("thumbs_data", allocator)
}

ensure_db_directory :: proc(db_path: string) -> os.Error {
	if len(db_path) == 0 || db_path == ":memory:" {
		return nil
	}
	dir := filepath.dir(db_path)
	if len(dir) == 0 || dir == "." {
		return nil
	}
	if os.exists(dir) {
		return nil
	}
	return os.make_directory_all(dir)
}

normalize_root_path :: proc(
	raw_path: string,
	allocator := context.allocator,
) -> (
	string,
	bool,
) {
	if len(raw_path) == 0 {
		return "", false
	}
	abs_path, err := os.get_absolute_path(raw_path, context.temp_allocator)
	if err != nil {
		return "", false
	}
	cleaned, cerr := filepath.clean(abs_path, allocator)
	if cerr != nil {
		return strings.clone(abs_path, allocator), true
	}
	return cleaned, true
}
