package lr_thumb_core

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

Remove_External_Stats :: struct {
	removed_files: u64,
	missing_files: u64,
	freed_bytes:   u64,
}

build_thumb_rel_path :: proc(
	sha256: string,
	max_size: u32,
	format: Thumb_Format,
	allocator := context.allocator,
) -> (
	string,
	bool,
) {
	if len(sha256) < 4 {
		return "", false
	}
	return fmt.aprintf(
		"%d/%s/%s/%s/%s.%s",
		max_size,
		format_to_string(format),
		sha256[0:2],
		sha256[2:4],
		sha256,
		format_extension(format),
		allocator = allocator,
	), true
}

resolve_external_path :: proc(
	data_dir: string,
	rel_path: string,
	allocator := context.allocator,
) -> string {
	p, err := filepath.join({data_dir, rel_path}, allocator)
	if err != nil {
		return strings.concatenate({data_dir, "/", rel_path}, allocator)
	}
	return p
}

prune_empty_parent_dirs :: proc(data_dir: string, file_path: string) {
	clean_base, berr := filepath.clean(data_dir, context.temp_allocator)
	if berr != nil {
		clean_base = data_dir
	}
	cur := filepath.dir(file_path)
	for len(cur) > len(clean_base) && cur != "." && cur != "/" {
		clean_cur, cerr := filepath.clean(cur, context.temp_allocator)
		if cerr != nil {
			break
		}
		if clean_cur == clean_base {
			break
		}
		if !strings.has_prefix(clean_cur, clean_base) {
			break
		}
		if err := os.remove(clean_cur); err != nil {
			break
		}
		next := filepath.dir(clean_cur)
		if next == clean_cur {
			break
		}
		cur = next
	}
}

remove_external_rel_paths :: proc(
	data_dir: string,
	rel_paths: []string,
) -> Remove_External_Stats {
	stats: Remove_External_Stats
	for rel in rel_paths {
		if len(rel) == 0 {
			continue
		}
		full := resolve_external_path(data_dir, rel, context.temp_allocator)
		fi, serr := os.stat(full, context.temp_allocator)
		if serr != nil {
			stats.missing_files += 1
			continue
		}
		sz := u64(fi.size) if fi.size > 0 else 0
		if rerr := os.remove(full); rerr == nil {
			stats.removed_files += 1
			stats.freed_bytes += sz
			prune_empty_parent_dirs(data_dir, full)
		} else {
			stats.missing_files += 1
		}
	}
	return stats
}
