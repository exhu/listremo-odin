package lr_output

import "core:strings"
import "core:testing"
import "../lr_model"

@(test)
test_csv_and_html_formatting :: proc(t: ^testing.T) {
	entries := []lr_model.Entry{
		{
			root_name = "nas",
			rel_path  = `a,b/"c".txt`,
			name      = `"c".txt`,
			is_dir    = false,
			size      = 123,
			mtime     = 1700000000,
			sha256    = "0123456789abcdef0123456789abcdef",
		},
	}

	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	print_csv_entries(strings.to_writer(&b), entries)
	csv_out := strings.to_string(b)
	testing.expect(
		t,
		strings.has_prefix(
			csv_out,
			"root,full_path,rel_path,type,size,mtime,sha256\n",
		),
	)
	testing.expect(t, strings.contains(csv_out, `"nas:/a,b/""c"".txt"`))

	hb := strings.builder_make()
	defer strings.builder_destroy(&hb)
	print_html_entries(
		strings.to_writer(&hb),
		entries,
		default_output_options(),
		nil,
	)
	html_out := strings.to_string(hb)
	testing.expect(t, strings.contains(html_out, "<!DOCTYPE html>"))
	testing.expect(t, strings.contains(html_out, "&quot;c&quot;.txt"))
	testing.expect(t, strings.contains(html_out, "toggleAll"))
}

@(test)
test_truncate_path_left :: proc(t: ^testing.T) {
	s1 := truncate_path_left("short.txt", 20)
	defer delete(s1)
	testing.expect_value(t, s1, "short.txt")

	s2 := truncate_path_left("a/very/long/path/file.txt", 12)
	defer delete(s2)
	testing.expect_value(t, s2, ".../file.txt")
}
