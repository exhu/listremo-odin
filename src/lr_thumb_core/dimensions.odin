package lr_thumb_core

read_be16 :: proc(b: []u8, off: int) -> u32 {
	return (u32(b[off]) << 8) | u32(b[off + 1])
}

read_be32 :: proc(b: []u8, off: int) -> u32 {
	return (u32(b[off]) << 24) |
		(u32(b[off + 1]) << 16) |
		(u32(b[off + 2]) << 8) |
		u32(b[off + 3])
}

read_le16 :: proc(b: []u8, off: int) -> u32 {
	return u32(b[off]) | (u32(b[off + 1]) << 8)
}

read_le24 :: proc(b: []u8, off: int) -> u32 {
	return u32(b[off]) | (u32(b[off + 1]) << 8) | (u32(b[off + 2]) << 16)
}

parse_png_dimensions :: proc(data: []u8) -> Image_Dimensions {
	if len(data) < 24 {
		return {}
	}
	sig := [8]u8{0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A}
	for i := 0; i < 8; i += 1 {
		if data[i] != sig[i] {
			return {}
		}
	}
	if data[12] != 'I' || data[13] != 'H' || data[14] != 'D' || data[15] != 'R' {
		return {}
	}
	return Image_Dimensions{
		width  = read_be32(data, 16),
		height = read_be32(data, 20),
	}
}

parse_jpeg_dimensions :: proc(data: []u8) -> Image_Dimensions {
	if len(data) < 4 || data[0] != 0xFF || data[1] != 0xD8 {
		return {}
	}
	i := 2
	for i + 1 < len(data) {
		if data[i] != 0xFF {
			i += 1
			continue
		}
		for i < len(data) && data[i] == 0xFF {
			i += 1
		}
		if i >= len(data) {
			break
		}
		marker := data[i]
		i += 1

		// EOI or SOS: stop scanning.
		if marker == 0xD9 || marker == 0xDA {
			break
		}
		// Standalone markers without length.
		if marker == 0x00 ||
		   marker == 0x01 ||
		   (marker >= 0xD0 && marker <= 0xD8) {
			continue
		}
		if i + 2 > len(data) {
			break
		}
		seg_len := int(read_be16(data, i))
		if seg_len < 2 || i + seg_len > len(data) {
			break
		}

		is_sof := (marker >= 0xC0 && marker <= 0xC3) ||
			(marker >= 0xC5 && marker <= 0xC7) ||
			(marker >= 0xC9 && marker <= 0xCB) ||
			(marker >= 0xCD && marker <= 0xCF)
		if is_sof && seg_len >= 7 {
			h := read_be16(data, i + 3)
			w := read_be16(data, i + 5)
			return Image_Dimensions{width = w, height = h}
		}
		i += seg_len
	}
	return {}
}

parse_webp_dimensions :: proc(data: []u8) -> Image_Dimensions {
	if len(data) < 30 {
		return {}
	}
	if string(data[0:4]) != "RIFF" || string(data[8:12]) != "WEBP" {
		return {}
	}
	chunk := string(data[12:16])
	switch chunk {
	case "VP8 ":
		if len(data) < 30 {
			return {}
		}
		w := read_le16(data, 26) & 0x3FFF
		h := read_le16(data, 28) & 0x3FFF
		return Image_Dimensions{width = w, height = h}
	case "VP8L":
		if len(data) < 25 || data[20] != 0x2F {
			return {}
		}
		b0 := u32(data[21])
		b1 := u32(data[22])
		b2 := u32(data[23])
		b3 := u32(data[24])
		bits := b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
		w := (bits & 0x3FFF) + 1
		h := ((bits >> 14) & 0x3FFF) + 1
		return Image_Dimensions{width = w, height = h}
	case "VP8X":
		if len(data) < 30 {
			return {}
		}
		w := read_le24(data, 24) + 1
		h := read_le24(data, 27) + 1
		return Image_Dimensions{width = w, height = h}
	}
	return {}
}

parse_image_dimensions :: proc(
	format: Thumb_Format,
	data: []u8,
) -> Image_Dimensions {
	switch format {
	case .Png:
		return parse_png_dimensions(data)
	case .Jpeg:
		return parse_jpeg_dimensions(data)
	case .Webp:
		return parse_webp_dimensions(data)
	case .Jxl:
		return {}
	}
	return {}
}
