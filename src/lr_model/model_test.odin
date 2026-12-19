package lr_model

import "core:testing"

@(test)
test_target_spec_parse :: proc(t: ^testing.T) {
	{
		s := parse_target_spec("", false)
		defer destroy_target_spec(&s)
		testing.expect_value(t, s.root_name, "%")
		testing.expect(t, !s.has_subpath)
	}
	{
		s := parse_target_spec("nas:/photos/2025/", false)
		defer destroy_target_spec(&s)
		testing.expect_value(t, s.root_name, "nas")
		testing.expect_value(t, s.subpath, "photos/2025")
		testing.expect(t, s.has_subpath)
	}
	{
		s := parse_target_spec(":/docs", true)
		defer destroy_target_spec(&s)
		testing.expect_value(t, s.root_name, "*")
		testing.expect_value(t, s.subpath, "docs")
		testing.expect(t, s.has_subpath)
	}
	{
		s := parse_target_spec("drive:/", false)
		defer destroy_target_spec(&s)
		testing.expect_value(t, s.root_name, "drive")
		testing.expect(t, !s.has_subpath)
	}
}

@(test)
test_like_and_glob_patterns :: proc(t: ^testing.T) {
	testing.expect(t, has_pattern_wildcard("foo%bar"))
	testing.expect(t, !has_pattern_wildcard(`foo\%bar`))
	testing.expect(t, has_pattern_wildcard(`foo\\%bar`))
	testing.expect(t, !has_pattern_wildcard("foo_bar"))

	like := user_pattern_to_like(`a_b\%c\d%`)
	defer delete(like)
	testing.expect_value(t, like, `a\_b\%c\\d%`)

	unesc := unescape_pattern_escapes(`a\%b\\c\d`)
	defer delete(unesc)
	testing.expect_value(t, unesc, `a%b\c\d`)

	lit := escape_like_literal(`a%b_c\d`)
	defer delete(lit)
	testing.expect_value(t, lit, `a\%b\_c\\d`)

	testing.expect(t, glob_match("sub/abc.d~", "*~"))
	testing.expect(t, glob_match("a/b/c.txt", "a/*/c.txt"))
	testing.expect(t, !glob_match("a/b/c.jpg", "*.txt"))
}

@(test)
test_ignore_list :: proc(t: ^testing.T) {
	pats := parse_ignore_patterns("  *~ \n\nbuild/\n*~\n./.git/\n")
	defer {
		for p in pats {
			delete(p)
		}
		delete(pats)
	}
	testing.expect_value(t, len(pats), 3)
	testing.expect(t, matches_ignore_list("sub/file.d~", false, pats))
	testing.expect(t, matches_ignore_list("build", true, pats))
	testing.expect(t, !matches_ignore_list("build", false, pats))
	testing.expect(t, matches_ignore_list(".git", true, pats))
	testing.expect(t, !matches_ignore_list(".", true, pats))
}

@(test)
test_units_and_grouping :: proc(t: ^testing.T) {
	s1 := format_size_human(512)
	defer delete(s1)
	testing.expect_value(t, s1, "512 B")

	s2 := format_size_human(1536)
	defer delete(s2)
	testing.expect_value(t, s2, "1.50 KiB")

	d1 := format_duration(450)
	defer delete(d1)
	testing.expect_value(t, d1, "450 ms")

	d2 := format_duration(125_000)
	defer delete(d2)
	testing.expect_value(t, d2, "2m 05s")

	entries := []Entry{
		{sha256 = "aaa", size = 10, is_dir = false},
		{sha256 = "aaa", size = 10, is_dir = false},
		{sha256 = "bbb", size = 20, is_dir = false},
		{sha256 = "bbb", size = 20, is_dir = false},
		{sha256 = "bbb", size = 20, is_dir = false},
	}
	groups := group_duplicates(entries)
	defer delete(groups)
	testing.expect_value(t, len(groups), 2)
	stats := summarize_duplicates(groups)
	testing.expect_value(t, stats.group_count, u64(2))
	testing.expect_value(t, stats.duplicate_copies, u64(3))
	testing.expect_value(t, stats.duplicate_bytes, u64(50))
}
