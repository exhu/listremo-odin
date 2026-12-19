package lr_sync

import "core:crypto/sha2"
import "core:encoding/hex"
import "core:os"
import "core:slice"
import "core:strings"
import "../lr_model"

DEFAULT_HASH_CHUNK_SIZE :: 1024 * 1024

Chunk_Callback :: #type proc(bytes_hashed: u64, file_size: u64, userdata: rawptr)

File_Hasher :: struct {
	buf: []u8,
}

Child_Record :: struct {
	name:   string,
	is_dir: bool,
	size:   u64,
	sha256: string,
}

Directory_Hash_Result :: struct {
	sha256:     string,
	total_size: u64,
}

file_hasher_init :: proc(
	h: ^File_Hasher,
	chunk_size: int = DEFAULT_HASH_CHUNK_SIZE,
	allocator := context.allocator,
) {
	sz := chunk_size if chunk_size > 0 else DEFAULT_HASH_CHUNK_SIZE
	h.buf = make([]u8, sz, allocator)
}

file_hasher_destroy :: proc(h: ^File_Hasher, allocator := context.allocator) {
	delete(h.buf, allocator)
	h.buf = nil
}

@(private)
digest_to_lower_hex :: proc(
	digest: [sha2.DIGEST_SIZE_256]u8,
	allocator := context.allocator,
) -> string {
	d := digest
	encoded := hex.encode(d[:], context.temp_allocator)
	return strings.to_lower(string(encoded), allocator)
}

hash_file :: proc(
	h: ^File_Hasher,
	path: string,
	file_size: u64,
	on_chunk: Chunk_Callback = nil,
	userdata: rawptr = nil,
	allocator := context.allocator,
) -> (
	hash_hex: string,
	err: os.Error,
) {
	if file_size == 0 {
		return strings.clone(lr_model.EMPTY_HASH, allocator), nil
	}
	f, oerr := os.open(path)
	if oerr != nil {
		return "", oerr
	}
	defer os.close(f)

	ctx: sha2.Context_256
	sha2.init_256(&ctx)

	hashed: u64 = 0
	for {
		n, rerr := os.read(f, h.buf)
		if n > 0 {
			sha2.update(&ctx, h.buf[:n])
			hashed += u64(n)
			if on_chunk != nil {
				on_chunk(hashed, file_size, userdata)
			}
		}
		if rerr != nil {
			if rerr == .EOF {
				break
			}
			return "", rerr
		}
		if n == 0 {
			break
		}
	}

	digest: [sha2.DIGEST_SIZE_256]u8
	sha2.final(&ctx, digest[:])
	return digest_to_lower_hex(digest, allocator), nil
}

hash_directory :: proc(
	children: []Child_Record,
	allocator := context.allocator,
) -> Directory_Hash_Result {
	if len(children) == 0 {
		return Directory_Hash_Result{
			sha256     = strings.clone(lr_model.EMPTY_HASH, allocator),
			total_size = 0,
		}
	}

	slice.sort_by(children, proc(a, b: Child_Record) -> bool {
		return a.name < b.name
	})

	ctx: sha2.Context_256
	sha2.init_256(&ctx)

	total_size: u64 = 0
	colon := [1]u8{':'}
	nl := [1]u8{'\n'}
	for child in children {
		total_size += child.size
		prefix := "D:" if child.is_dir else "F:"
		sha2.update(&ctx, transmute([]u8)prefix)
		sha2.update(&ctx, transmute([]u8)child.name)
		sha2.update(&ctx, colon[:])
		sha2.update(&ctx, transmute([]u8)child.sha256)
		sha2.update(&ctx, nl[:])
	}

	digest: [sha2.DIGEST_SIZE_256]u8
	sha2.final(&ctx, digest[:])
	return Directory_Hash_Result{
		sha256     = digest_to_lower_hex(digest, allocator),
		total_size = total_size,
	}
}
