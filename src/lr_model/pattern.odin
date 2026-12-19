package lr_model

import "core:strings"

has_pattern_wildcard :: proc(s: string) -> bool {
	backslashes := 0
	for i := 0; i < len(s); i += 1 {
		ch := s[i]
		if ch == '\\' {
			backslashes += 1
			continue
		}
		if ch == '%' && (backslashes % 2 == 0) {
			return true
		}
		backslashes = 0
	}
	return false
}

has_glob_wildcard :: proc(s: string) -> bool {
	for i := 0; i < len(s); i += 1 {
		switch s[i] {
		case '*', '?', '[':
			return true
		}
	}
	return false
}

is_wildcard :: proc(s: string, use_glob: bool) -> bool {
	return has_glob_wildcard(s) if use_glob else has_pattern_wildcard(s)
}

unescape_pattern_escapes :: proc(
	s: string,
	allocator := context.allocator,
) -> string {
	b := strings.builder_make(0, len(s), allocator)
	i := 0
	for i < len(s) {
		if s[i] == '\\' && i + 1 < len(s) {
			nxt := s[i + 1]
			if nxt == '%' || nxt == '\\' {
				strings.write_byte(&b, nxt)
				i += 2
				continue
			}
		}
		strings.write_byte(&b, s[i])
		i += 1
	}
	return strings.to_string(b)
}

user_pattern_to_like :: proc(
	s: string,
	allocator := context.allocator,
) -> string {
	b := strings.builder_make(0, len(s) + 8, allocator)
	i := 0
	for i < len(s) {
		ch := s[i]
		if ch == '\\' {
			if i + 1 < len(s) && (s[i + 1] == '%' || s[i + 1] == '\\') {
				strings.write_byte(&b, '\\')
				strings.write_byte(&b, s[i + 1])
				i += 2
				continue
			}
			strings.write_string(&b, "\\\\")
			i += 1
			continue
		}
		if ch == '_' {
			strings.write_string(&b, "\\_")
			i += 1
			continue
		}
		strings.write_byte(&b, ch)
		i += 1
	}
	return strings.to_string(b)
}

escape_like_literal :: proc(
	s: string,
	allocator := context.allocator,
) -> string {
	b := strings.builder_make(0, len(s) + 8, allocator)
	for i := 0; i < len(s); i += 1 {
		ch := s[i]
		if ch == '%' || ch == '_' || ch == '\\' {
			strings.write_byte(&b, '\\')
		}
		strings.write_byte(&b, ch)
	}
	return strings.to_string(b)
}

to_sql_pattern :: proc(
	text: string,
	use_glob: bool,
	allocator := context.allocator,
) -> string {
	if use_glob {
		return strings.clone(text, allocator)
	}
	return user_pattern_to_like(text, allocator)
}

parse_ignore_patterns :: proc(
	content: string,
	allocator := context.allocator,
) -> []string {
	out := make([dynamic]string, 0, allocator)
	seen := make(map[string]struct{}, 16, context.temp_allocator)
	it := content
	for line in strings.split_lines_iterator(&it) {
		trimmed := strings.trim_space(line)
		if len(trimmed) == 0 {
			continue
		}
		if trimmed in seen {
			continue
		}
		seen[trimmed] = {}
		append(&out, strings.clone(trimmed, allocator))
	}
	return out[:]
}

// Matches D's std.path.globMatch semantics: '*' matches any sequence
// including '/', '?' matches any single byte, '[...]' matches char class.
glob_match :: proc(path: string, pattern: string) -> bool {
	pi := 0
	ti := 0
	star_pi := -1
	star_ti := -1

	for ti < len(path) {
		if pi < len(pattern) && pattern[pi] == '*' {
			star_pi = pi
			star_ti = ti
			pi += 1
		} else if pi < len(pattern) && pattern[pi] == '?' {
			pi += 1
			ti += 1
		} else if pi < len(pattern) && pattern[pi] == '[' {
			matched, next_pi := match_char_class(pattern, pi, path[ti])
			if matched {
				pi = next_pi
				ti += 1
			} else if star_pi >= 0 {
				pi = star_pi + 1
				star_ti += 1
				ti = star_ti
			} else {
				return false
			}
		} else if pi < len(pattern) && pattern[pi] == path[ti] {
			pi += 1
			ti += 1
		} else if star_pi >= 0 {
			pi = star_pi + 1
			star_ti += 1
			ti = star_ti
		} else {
			return false
		}
	}

	for pi < len(pattern) && pattern[pi] == '*' {
		pi += 1
	}
	return pi == len(pattern)
}

@(private)
match_char_class :: proc(
	pattern: string,
	start: int,
	ch: u8,
) -> (
	matched: bool,
	next_idx: int,
) {
	i := start + 1
	if i >= len(pattern) {
		return ch == '[', start + 1
	}
	negate := false
	if pattern[i] == '!' || pattern[i] == '^' {
		negate = true
		i += 1
	}
	found := false
	first := true
	for i < len(pattern) {
		if pattern[i] == ']' && !first {
			res := !found if negate else found
			return res, i + 1
		}
		first = false
		lo := pattern[i]
		if i + 2 < len(pattern) &&
		   pattern[i + 1] == '-' &&
		   pattern[i + 2] != ']' {
			hi := pattern[i + 2]
			if ch >= lo && ch <= hi {
				found = true
			}
			i += 3
		} else {
			if ch == lo {
				found = true
			}
			i += 1
		}
	}
	return ch == '[', start + 1
}

matches_ignore_list :: proc(
	rel_path: string,
	is_dir: bool,
	patterns: []string,
) -> bool {
	if len(rel_path) == 0 || rel_path == "." || len(patterns) == 0 {
		return false
	}
	for raw in patterns {
		pat := raw
		for strings.has_prefix(pat, "./") {
			pat = pat[2:]
		}
		for strings.has_prefix(pat, "/") {
			pat = pat[1:]
		}
		dir_only := false
		for strings.has_suffix(pat, "/") {
			dir_only = true
			pat = pat[:len(pat) - 1]
		}
		if len(pat) == 0 {
			continue
		}
		if dir_only && !is_dir {
			continue
		}
		if glob_match(rel_path, pat) {
			return true
		}
	}
	return false
}
