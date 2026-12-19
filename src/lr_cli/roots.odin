package lr_cli

import "core:fmt"
import "../lr_db"
import "../lr_model"
import "../lr_sqlite3"

resolve_roots :: proc(
	db: ^lr_sqlite3.DB,
	pattern: string,
	use_glob: bool = false,
	db_label: string = "",
	allocator := context.allocator,
) -> (
	roots: []lr_model.Root,
	ok: bool,
) {
	matched, err := lr_db.root_find_matching(db, pattern, use_glob, allocator)
	if !lr_sqlite3.ok(err) {
		fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&err))
		return nil, false
	}
	if len(matched) == 0 {
		lr_model.destroy_roots(matched, allocator)
		suffix := fmt.tprintf(" in '%s'", db_label) if len(db_label) > 0 else ""
		if lr_model.is_wildcard(pattern, use_glob) {
			fmt.eprintf(
				"Error: No roots match pattern '%s'%s.\n",
				pattern,
				suffix,
			)
		} else {
			fmt.eprintf("Error: Root '%s' not found%s.\n", pattern, suffix)
		}
		return nil, false
	}
	return matched, true
}

resolve_target_specs :: proc(
	db: ^lr_sqlite3.DB,
	raw_targets: []string,
	use_glob: bool,
	allocator := context.allocator,
) -> (
	specs: []lr_model.Target_Spec,
	ok: bool,
) {
	out := make([dynamic]lr_model.Target_Spec, 0, len(raw_targets), allocator)
	for raw in raw_targets {
		spec := lr_model.parse_target_spec(raw, use_glob, allocator)
		matched, mok := resolve_roots(db, spec.root_name, use_glob)
		if !mok {
			lr_model.destroy_target_spec(&spec, allocator)
			for &s in out {
				lr_model.destroy_target_spec(&s, allocator)
			}
			delete(out)
			return nil, false
		}
		lr_model.destroy_roots(matched)
		append(&out, spec)
	}
	return out[:], true
}

resolve_multi_root_query :: proc(
	db: ^lr_sqlite3.DB,
	patterns: []string,
	use_glob: bool,
	db_label: string = "",
	allocator := context.allocator,
) -> (
	roots: []lr_model.Root,
	ok: bool,
) {
	if len(patterns) == 0 {
		all_pat := "*" if use_glob else "%"
		matched, err := lr_db.root_find_matching(
			db,
			all_pat,
			use_glob,
			allocator,
		)
		if !lr_sqlite3.ok(err) {
			fmt.eprintf("Error: %s\n", lr_sqlite3.error_message(&err))
			return nil, false
		}
		return matched, true
	}

	out := make([dynamic]lr_model.Root, 0, 8, allocator)
	seen := make(map[i64]struct{}, 16, context.temp_allocator)
	for pat in patterns {
		matched, mok := resolve_roots(db, pat, use_glob, db_label, allocator)
		if !mok {
			lr_model.destroy_roots(out[:], allocator)
			return nil, false
		}
		for &r in matched {
			if r.id in seen {
				lr_model.destroy_root(&r, allocator)
				continue
			}
			seen[r.id] = {}
			append(&out, r)
		}
		delete(matched, allocator)
	}
	return out[:], true
}
