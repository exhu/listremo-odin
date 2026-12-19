package lr_thumb_db

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "../lr_db"
import "../lr_model"
import "../lr_sqlite3"
import "../lr_thumb_core"

Thumb_Source :: struct {
	root_name: string,
	rel_path:  string,
	disk_path: string,
	name:      string,
	size:      u64,
	mtime:     i64,
	is_online: bool,
	is_video:  bool,
}

Thumb_Candidate :: struct {
	sha256:  string,
	sources: [dynamic]Thumb_Source,
}

Load_Candidates_Result :: struct {
	candidates:         [dynamic]Thumb_Candidate,
	had_missing_target: bool,
	offline_warnings:   [dynamic]string,
}

destroy_thumb_source :: proc(
	s: ^Thumb_Source,
	allocator := context.allocator,
) {
	delete(s.root_name, allocator)
	delete(s.rel_path, allocator)
	delete(s.disk_path, allocator)
	delete(s.name, allocator)
}

destroy_load_candidates_result :: proc(
	r: ^Load_Candidates_Result,
	allocator := context.allocator,
) {
	for &c in r.candidates {
		delete(c.sha256, allocator)
		for &s in c.sources {
			destroy_thumb_source(&s, allocator)
		}
		delete(c.sources)
	}
	delete(r.candidates)
	for w in r.offline_warnings {
		delete(w, allocator)
	}
	delete(r.offline_warnings)
}

open_catalog_read_only :: proc(
	catalog_db_path: string,
	busy_timeout_ms: u32 = lr_db.DEFAULT_BUSY_TIMEOUT_MS,
) -> (
	db: lr_sqlite3.DB,
	err: lr_sqlite3.Error,
) {
	if catalog_db_path != ":memory:" && !os.exists(catalog_db_path) {
		return {}, lr_sqlite3.make_error(
			lr_sqlite3.SQLITE_ERROR,
			fmt.tprintf("Catalog database '%s' does not exist.", catalog_db_path),
		)
	}
	db, err = lr_db.open_read_only_database(catalog_db_path, busy_timeout_ms)
	if !lr_sqlite3.ok(err) {
		return {}, err
	}
	has_roots, rerr := lr_db.table_exists(&db, "roots")
	has_entries, eerr := lr_db.table_exists(&db, "entries")
	if !lr_sqlite3.ok(rerr) || !lr_sqlite3.ok(eerr) || !has_roots || !has_entries {
		lr_sqlite3.close(&db)
		return {}, lr_sqlite3.make_error(
			lr_sqlite3.SQLITE_ERROR,
			fmt.tprintf(
				"Catalog database '%s' is missing required tables ('roots', 'entries').",
				catalog_db_path,
			),
		)
	}
	return db, {}
}

load_media_candidates :: proc(
	catalog_db: ^lr_sqlite3.DB,
	targets: []string,
	all_flag: bool,
	use_glob: bool,
	media_filter: lr_thumb_core.Media_Filter,
	allocator := context.allocator,
) -> (
	res: Load_Candidates_Result,
	err: lr_sqlite3.Error,
) {
	summaries: []lr_model.Root_Summary
	summaries, err = lr_db.root_list(catalog_db)
	if !lr_sqlite3.ok(err) {
		return {}, err
	}
	defer lr_model.destroy_root_summaries(summaries)

	Root_Info :: struct {
		path:      string,
		is_online: bool,
	}
	root_map := make(map[string]Root_Info, len(summaries), context.temp_allocator)
	for s in summaries {
		online := os.exists(s.root.path) && os.is_dir(s.root.path)
		root_map[s.root.name] = Root_Info{
			path      = s.root.path,
			is_online = online,
		}
	}

	eff_targets := targets
	default_targets := [1]string{":"}
	if all_flag && len(targets) == 0 {
		eff_targets = default_targets[:]
	}

	warned_offline := make(map[string]struct{}, 8, context.temp_allocator)
	cand_index := make(map[string]int, 64, context.temp_allocator)
	seen_source := make(map[string]struct{}, 64, context.temp_allocator)

	for raw_t in eff_targets {
		spec := lr_model.parse_target_spec(raw_t, use_glob)
		defer lr_model.destroy_target_spec(&spec)

		matched_roots: []lr_model.Root
		matched_roots, err = lr_db.root_find_matching(
			catalog_db,
			spec.root_name,
			use_glob,
		)
		if !lr_sqlite3.ok(err) {
			destroy_load_candidates_result(&res, allocator)
			return {}, err
		}
		if len(matched_roots) == 0 {
			lr_model.destroy_roots(matched_roots)
			if !all_flag {
				res.had_missing_target = true
			}
			continue
		}
		for mr in matched_roots {
			if ri, ok := root_map[mr.name]; ok && !ri.is_online {
				if !(mr.name in warned_offline) {
					warned_offline[mr.name] = {}
					append(
						&res.offline_warnings,
						fmt.aprintf(
							"Warning: Root '%s' (%s) is offline.",
							mr.name,
							mr.path,
							allocator = allocator,
						),
					)
				}
			}
		}
		lr_model.destroy_roots(matched_roots)

		entries: []lr_model.Entry
		entries, err = lr_db.entry_list_by_pattern(
			catalog_db,
			spec.root_name,
			lr_db.List_Entries_Filter{
				type_filter = .File,
				subpath     = spec.subpath,
				has_subpath = spec.has_subpath,
				use_glob    = use_glob,
				sort_by     = .Path,
			},
		)
		if !lr_sqlite3.ok(err) {
			destroy_load_candidates_result(&res, allocator)
			return {}, err
		}

		for e in entries {
			if e.is_dir || e.size == 0 || e.sha256 == lr_model.EMPTY_HASH ||
			   len(e.sha256) < 4 {
				continue
			}
			if !lr_thumb_core.is_supported_media_name(e.name, media_filter) {
				continue
			}
			ri, rok := root_map[e.root_name]
			if !rok {
				continue
			}
			src_key := fmt.tprintf("%s\x00%s", e.root_name, e.rel_path)
			if src_key in seen_source {
				continue
			}
			seen_source[strings.clone(src_key, context.temp_allocator)] = {}

			disk_path, jerr := filepath.join({ri.path, e.rel_path}, allocator)
			if jerr != nil {
				continue
			}
			src := Thumb_Source{
				root_name = strings.clone(e.root_name, allocator),
				rel_path  = strings.clone(e.rel_path, allocator),
				disk_path = disk_path,
				name      = strings.clone(e.name, allocator),
				size      = e.size,
				mtime     = e.mtime,
				is_online = ri.is_online,
				is_video  = lr_thumb_core.is_supported_video_name(e.name),
			}

			if idx, ok := cand_index[e.sha256]; ok {
				append(&res.candidates[idx].sources, src)
			} else {
				new_idx := len(res.candidates)
				sha_owned := strings.clone(e.sha256, allocator)
				cand_index[sha_owned] = new_idx
				c := Thumb_Candidate{sha256 = sha_owned}
				append(&c.sources, src)
				append(&res.candidates, c)
			}
		}
		lr_model.destroy_entries(entries)
	}

	// Order online sources before offline sources for each candidate.
	for &c in res.candidates {
		if len(c.sources) <= 1 {
			continue
		}
		online := make([dynamic]Thumb_Source, 0, len(c.sources), context.temp_allocator)
		offline := make([dynamic]Thumb_Source, 0, len(c.sources), context.temp_allocator)
		for s in c.sources {
			if s.is_online {
				append(&online, s)
			} else {
				append(&offline, s)
			}
		}
		clear(&c.sources)
		for s in online {
			append(&c.sources, s)
		}
		for s in offline {
			append(&c.sources, s)
		}
	}

	return res, {}
}

load_all_referenced_hashes :: proc(
	catalog_db: ^lr_sqlite3.DB,
	allocator := context.allocator,
) -> (
	hashes: map[string]struct{},
	err: lr_sqlite3.Error,
) {
	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(
		catalog_db,
		"SELECT DISTINCT sha256 FROM entries WHERE is_dir = 0 AND size > 0 AND sha256 != ?;",
	)
	if !lr_sqlite3.ok(err) {
		return nil, err
	}
	defer lr_sqlite3.finalize(&stmt)

	_ = lr_sqlite3.bind_text(&stmt, 1, lr_model.EMPTY_HASH)
	hashes = make(map[string]struct{}, 64, allocator)
	for {
		res: lr_sqlite3.Step_Result
		res, err = lr_sqlite3.step(&stmt)
		if res == .Error {
			for k in hashes {
				delete(k, allocator)
			}
			delete(hashes)
			return nil, err
		}
		if res == .Done {
			break
		}
		hashes[lr_sqlite3.column_text(&stmt, 0, allocator)] = {}
	}
	return hashes, {}
}

load_all_catalog_media_hashes :: proc(
	catalog_db: ^lr_sqlite3.DB,
	allocator := context.allocator,
) -> (
	hashes: map[string]struct{},
	err: lr_sqlite3.Error,
) {
	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(
		catalog_db,
		"SELECT name, sha256 FROM entries WHERE is_dir = 0 AND size > 0 AND sha256 != ?;",
	)
	if !lr_sqlite3.ok(err) {
		return nil, err
	}
	defer lr_sqlite3.finalize(&stmt)

	_ = lr_sqlite3.bind_text(&stmt, 1, lr_model.EMPTY_HASH)
	hashes = make(map[string]struct{}, 64, allocator)
	for {
		res: lr_sqlite3.Step_Result
		res, err = lr_sqlite3.step(&stmt)
		if res == .Error {
			for k in hashes {
				delete(k, allocator)
			}
			delete(hashes)
			return nil, err
		}
		if res == .Done {
			break
		}
		name := lr_sqlite3.column_text_view(&stmt, 0)
		if !lr_thumb_core.is_supported_media_name(name, .All) {
			continue
		}
		sha := lr_sqlite3.column_text_view(&stmt, 1)
		if !(sha in hashes) {
			hashes[strings.clone(sha, allocator)] = {}
		}
	}
	return hashes, {}
}

load_catalog_paths_for_hashes :: proc(
	catalog_db: ^lr_sqlite3.DB,
	target_hashes: map[string]struct{},
	allocator := context.allocator,
) -> (
	paths: []string,
	err: lr_sqlite3.Error,
) {
	if len(target_hashes) == 0 {
		return nil, {}
	}
	stmt: lr_sqlite3.Stmt
	stmt, err = lr_sqlite3.prepare(
		catalog_db,
		`SELECT r.name, e.rel_path, e.sha256
		FROM entries e
		JOIN roots r ON r.id = e.root_id
		WHERE e.is_dir = 0 AND e.size > 0 AND e.sha256 != ?
		ORDER BY r.name ASC, e.rel_path ASC;`,
	)
	if !lr_sqlite3.ok(err) {
		return nil, err
	}
	defer lr_sqlite3.finalize(&stmt)

	_ = lr_sqlite3.bind_text(&stmt, 1, lr_model.EMPTY_HASH)
	out := make([dynamic]string, 0, allocator)
	for {
		res: lr_sqlite3.Step_Result
		res, err = lr_sqlite3.step(&stmt)
		if res == .Error {
			for p in out {
				delete(p, allocator)
			}
			delete(out)
			return nil, err
		}
		if res == .Done {
			break
		}
		sha := lr_sqlite3.column_text_view(&stmt, 2)
		if sha in target_hashes {
			rname := lr_sqlite3.column_text_view(&stmt, 0)
			rpath := lr_sqlite3.column_text_view(&stmt, 1)
			append(&out, fmt.aprintf("%s:/%s", rname, rpath, allocator = allocator))
		}
	}
	return out[:], {}
}
