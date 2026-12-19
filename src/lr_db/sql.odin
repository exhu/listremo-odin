package lr_db

import "core:fmt"
import "core:strings"
import "../lr_model"

Subpath_Sql :: struct {
	clause:       string,
	bind_1:       string,
	bind_2:       string,
	has_second:   bool,
}

destroy_subpath_sql :: proc(
	s: ^Subpath_Sql,
	allocator := context.allocator,
) {
	delete(s.clause, allocator)
	delete(s.bind_1, allocator)
	delete(s.bind_2, allocator)
}

build_pattern_match_sql :: proc(
	col: string,
	use_glob: bool,
	allocator := context.allocator,
) -> string {
	if use_glob {
		return fmt.aprintf("%s GLOB ?", col, allocator = allocator)
	}
	return fmt.aprintf(`%s LIKE ? ESCAPE '\'`, col, allocator = allocator)
}

build_subpath_sql :: proc(
	subpath: string,
	use_glob: bool,
	prefix: string = "e.",
	allocator := context.allocator,
) -> Subpath_Sql {
	col := fmt.tprintf("%srel_path", prefix)
	if lr_model.is_wildcard(subpath, use_glob) {
		return Subpath_Sql{
			clause     = build_pattern_match_sql(col, use_glob, allocator),
			bind_1     = lr_model.to_sql_pattern(subpath, use_glob, allocator),
			has_second = false,
		}
	}
	if use_glob {
		return Subpath_Sql{
			clause     = fmt.aprintf(
				"(%s = ? OR %s GLOB ?)",
				col,
				col,
				allocator = allocator,
			),
			bind_1     = strings.clone(subpath, allocator),
			bind_2     = strings.concatenate({subpath, "/*"}, allocator),
			has_second = true,
		}
	}
	unesc := lr_model.unescape_pattern_escapes(subpath, context.temp_allocator)
	esc := lr_model.escape_like_literal(unesc, context.temp_allocator)
	return Subpath_Sql{
		clause     = fmt.aprintf(
			`(%s = ? OR %s LIKE ? ESCAPE '\')`,
			col,
			col,
			allocator = allocator,
		),
		bind_1     = strings.clone(unesc, allocator),
		bind_2     = strings.concatenate({esc, "/%"}, allocator),
		has_second = true,
	}
}

build_entry_sort_sql :: proc(
	sort_by: lr_model.Sort_Field,
	include_root_name: bool,
) -> string {
	if include_root_name {
		switch sort_by {
		case .Size:
			return "ORDER BY e.size DESC, r.name ASC, e.rel_path ASC"
		case .Mtime:
			return "ORDER BY e.mtime DESC, r.name ASC, e.rel_path ASC"
		case .Path:
			return "ORDER BY r.name ASC, e.rel_path ASC"
		}
	} else {
		switch sort_by {
		case .Size:
			return "ORDER BY e.size DESC, e.rel_path ASC"
		case .Mtime:
			return "ORDER BY e.mtime DESC, e.rel_path ASC"
		case .Path:
			return "ORDER BY e.rel_path ASC"
		}
	}
	return "ORDER BY e.rel_path ASC"
}
