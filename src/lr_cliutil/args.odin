package lr_cliutil

import "core:fmt"
import "core:os"
import "core:strconv"

Arg_Cursor :: struct {
	args: []string,
	idx:  int,
}

make_arg_cursor :: proc(args: []string, start: int = 1) -> Arg_Cursor {
	return Arg_Cursor{args = args, idx = start}
}

cursor_has_more :: proc(c: ^Arg_Cursor) -> bool {
	return c.idx < len(c.args)
}

cursor_peek :: proc(c: ^Arg_Cursor) -> string {
	return c.args[c.idx]
}

cursor_next :: proc(c: ^Arg_Cursor) -> string {
	val := c.args[c.idx]
	c.idx += 1
	return val
}

cursor_next_value :: proc(
	c: ^Arg_Cursor,
	flag_name: string,
) -> (
	val: string,
	ok: bool,
) {
	if c.idx >= len(c.args) {
		fmt.eprintf("Error: Option '%s' requires a value.\n", flag_name)
		return "", false
	}
	val = c.args[c.idx]
	c.idx += 1
	return val, true
}

cursor_next_u32 :: proc(
	c: ^Arg_Cursor,
	flag_name: string,
) -> (
	val: u32,
	ok: bool,
) {
	raw, rok := cursor_next_value(c, flag_name)
	if !rok {
		return 0, false
	}
	parsed, pok := strconv.parse_u64_of_base(raw, 10)
	if !pok || parsed > u64(max(u32)) {
		fmt.eprintf(
			"Error: Invalid integer value '%s' for '%s'.\n",
			raw,
			flag_name,
		)
		return 0, false
	}
	return u32(parsed), true
}

cursor_next_u64 :: proc(
	c: ^Arg_Cursor,
	flag_name: string,
) -> (
	val: u64,
	ok: bool,
) {
	raw, rok := cursor_next_value(c, flag_name)
	if !rok {
		return 0, false
	}
	parsed, pok := strconv.parse_u64_of_base(raw, 10)
	if !pok {
		fmt.eprintf(
			"Error: Invalid integer value '%s' for '%s'.\n",
			raw,
			flag_name,
		)
		return 0, false
	}
	return parsed, true
}

read_line_stdin :: proc(allocator := context.allocator) -> (string, bool) {
	buf := make([dynamic]u8, 0, 128, allocator)
	b: [1]u8
	got_any := false
	for {
		n, err := os.read(os.stdin, b[:])
		if n > 0 {
			got_any = true
			if b[0] == '\n' {
				break
			}
			if b[0] != '\r' {
				append(&buf, b[0])
			}
		}
		if err != nil || n == 0 {
			if !got_any {
				delete(buf)
				return "", false
			}
			break
		}
	}
	return string(buf[:]), true
}
