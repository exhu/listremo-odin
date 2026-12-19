package lr_model

import "core:slice"
import "core:strings"

EMPTY_HASH :: "0"

Entry_Type :: enum {
	All,
	File,
	Dir,
}

Sort_Field :: enum {
	Path,
	Size,
	Mtime,
}

Root :: struct {
	id:             i64,
	name:           string,
	path:           string,
	created_at:     i64,
	last_sync:      i64,
	free_space:     u64,
	has_last_sync:  bool,
	has_free_space: bool,
}

Root_Summary :: struct {
	root:       Root,
	file_count: u64,
	dir_count:  u64,
	total_size: u64,
}

Entry :: struct {
	id:          i64,
	root_id:     i64,
	root_name:   string,
	rel_path:    string,
	parent_path: string,
	has_parent:  bool,
	name:        string,
	is_dir:      bool,
	size:        u64,
	mtime:       i64,
	sha256:      string,
}

Entry_Stats :: struct {
	file_count: u64,
	dir_count:  u64,
	total_size: u64,
}

Duplicate_Group :: struct {
	sha256:  string,
	size:    u64,
	is_dir:  bool,
	entries: []Entry,
}

Duplicate_Stats :: struct {
	group_count:      u64,
	duplicate_copies: u64,
	duplicate_bytes:  u64,
}

Target_Spec :: struct {
	root_name:   string,
	subpath:     string,
	has_subpath: bool,
}

destroy_root :: proc(r: ^Root, allocator := context.allocator) {
	delete(r.name, allocator)
	delete(r.path, allocator)
	r.name = ""
	r.path = ""
}

destroy_roots :: proc(roots: []Root, allocator := context.allocator) {
	for &r in roots {
		destroy_root(&r, allocator)
	}
	delete(roots, allocator)
}

destroy_root_summaries :: proc(
	summaries: []Root_Summary,
	allocator := context.allocator,
) {
	for &s in summaries {
		destroy_root(&s.root, allocator)
	}
	delete(summaries, allocator)
}

destroy_entry :: proc(e: ^Entry, allocator := context.allocator) {
	delete(e.root_name, allocator)
	delete(e.rel_path, allocator)
	delete(e.parent_path, allocator)
	delete(e.name, allocator)
	delete(e.sha256, allocator)
	e.root_name = ""
	e.rel_path = ""
	e.parent_path = ""
	e.name = ""
	e.sha256 = ""
}

destroy_entries :: proc(entries: []Entry, allocator := context.allocator) {
	for &e in entries {
		destroy_entry(&e, allocator)
	}
	delete(entries, allocator)
}

check_root_name_error :: proc(name: string) -> string {
	if len(name) == 0 {
		return "Root name cannot be empty."
	}
	if strings.contains_rune(name, ':') {
		return "Root name cannot contain ':'."
	}
	return ""
}

check_root_path_error :: proc(path: string) -> string {
	if len(path) == 0 {
		return "Root path cannot be empty."
	}
	return ""
}

derive_entry_path :: proc(
	rel_path: string,
) -> (
	parent_path: string,
	has_parent: bool,
	name: string,
) {
	if len(rel_path) == 0 || rel_path == "." {
		return "", false, "."
	}
	idx := strings.last_index_byte(rel_path, '/')
	if idx >= 0 {
		return rel_path[:idx], true, rel_path[idx + 1:]
	}
	return ".", true, rel_path
}

entry_full_path :: proc(
	e: Entry,
	allocator := context.allocator,
) -> string {
	if len(e.root_name) == 0 {
		if e.rel_path == "." || len(e.rel_path) == 0 {
			return strings.clone("/", allocator)
		}
		return strings.clone(e.rel_path, allocator)
	}
	if e.rel_path == "." || len(e.rel_path) == 0 {
		return strings.concatenate({e.root_name, ":/"}, allocator)
	}
	return strings.concatenate({e.root_name, ":/", e.rel_path}, allocator)
}

count_entries :: proc(entries: []Entry) -> Entry_Stats {
	stats: Entry_Stats
	for e in entries {
		if e.is_dir {
			stats.dir_count += 1
		} else {
			stats.file_count += 1
			stats.total_size += e.size
		}
	}
	return stats
}

// Groups contiguous entries sharing (is_dir, size, sha256).
// Returned groups borrow slices into `entries`.
group_duplicates :: proc(
	entries: []Entry,
	allocator := context.allocator,
) -> []Duplicate_Group {
	if len(entries) == 0 {
		return nil
	}
	groups := make([dynamic]Duplicate_Group, 0, allocator)
	start := 0
	for i := 1; i <= len(entries); i += 1 {
		same := false
		if i < len(entries) {
			a := entries[start]
			b := entries[i]
			same = a.is_dir == b.is_dir &&
				a.size == b.size &&
				a.sha256 == b.sha256
		}
		if !same {
			first := entries[start]
			append(
				&groups,
				Duplicate_Group{
					sha256  = first.sha256,
					size    = first.size,
					is_dir  = first.is_dir,
					entries = entries[start:i],
				},
			)
			start = i
		}
	}
	return groups[:]
}

summarize_duplicates :: proc(groups: []Duplicate_Group) -> Duplicate_Stats {
	stats: Duplicate_Stats
	stats.group_count = u64(len(groups))
	for g in groups {
		if len(g.entries) > 1 {
			extra := u64(len(g.entries) - 1)
			stats.duplicate_copies += extra
			stats.duplicate_bytes += extra * g.size
		}
	}
	return stats
}

parse_target_spec :: proc(
	raw: string,
	use_glob: bool = false,
	allocator := context.allocator,
) -> Target_Spec {
	trimmed := strings.trim_space(raw)
	wildcard := "*" if use_glob else "%"
	if len(trimmed) == 0 {
		return Target_Spec{
			root_name   = strings.clone(wildcard, allocator),
			subpath     = "",
			has_subpath = false,
		}
	}
	colon := strings.index_byte(trimmed, ':')
	if colon < 0 {
		return Target_Spec{
			root_name   = strings.clone(trimmed, allocator),
			subpath     = "",
			has_subpath = false,
		}
	}
	rname := strings.trim_space(trimmed[:colon])
	if len(rname) == 0 {
		rname = wildcard
	}
	sub := trimmed[colon + 1:]
	sub = strings.trim(sub, "/")
	if len(sub) == 0 || sub == "." {
		return Target_Spec{
			root_name   = strings.clone(rname, allocator),
			subpath     = "",
			has_subpath = false,
		}
	}
	return Target_Spec{
		root_name   = strings.clone(rname, allocator),
		subpath     = strings.clone(sub, allocator),
		has_subpath = true,
	}
}

destroy_target_spec :: proc(
	spec: ^Target_Spec,
	allocator := context.allocator,
) {
	delete(spec.root_name, allocator)
	delete(spec.subpath, allocator)
	spec.root_name = ""
	spec.subpath = ""
	spec.has_subpath = false
}

sort_entries_in_place :: proc(entries: []Entry, sort_by: Sort_Field) {
	switch sort_by {
	case .Path:
		slice.sort_by(entries, proc(a, b: Entry) -> bool {
			if a.root_name != b.root_name {
				return a.root_name < b.root_name
			}
			return a.rel_path < b.rel_path
		})
	case .Size:
		slice.sort_by(entries, proc(a, b: Entry) -> bool {
			if a.size != b.size {
				return a.size > b.size
			}
			if a.root_name != b.root_name {
				return a.root_name < b.root_name
			}
			return a.rel_path < b.rel_path
		})
	case .Mtime:
		slice.sort_by(entries, proc(a, b: Entry) -> bool {
			if a.mtime != b.mtime {
				return a.mtime > b.mtime
			}
			if a.root_name != b.root_name {
				return a.root_name < b.root_name
			}
			return a.rel_path < b.rel_path
		})
	}
}
