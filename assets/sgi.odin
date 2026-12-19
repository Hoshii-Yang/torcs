// Decoder for SGI RGB (.rgb) images, the legacy TORCS texture format
// stb_image cannot read. Supports 8-bit verbatim and RLE storage,
// 1-4 channels, returns RGBA8 with rows flipped to top-first order.
package assets

import "core:os"

load_sgi_rgba :: proc(path: string, allocator := context.allocator) -> (w, h: int, pixels: []u8, ok: bool) {
	data, err := os.read_entire_file(path, allocator)
	if err != nil { return 0, 0, nil, false }
	defer delete(data, allocator)
	return decode_sgi_rgba(data, allocator)
}

decode_sgi_rgba :: proc(data: []byte, allocator := context.allocator) -> (w, h: int, pixels: []u8, ok: bool) {
	if len(data) < 512 { return 0, 0, nil, false }
	be16 :: proc(d: []byte, off: int) -> int { return int(d[off]) << 8 | int(d[off+1]) }
	be32 :: proc(d: []byte, off: int) -> int {
		return int(d[off]) << 24 | int(d[off+1]) << 16 | int(d[off+2]) << 8 | int(d[off+3])
	}
	if be16(data, 0) != 0x01DA { return 0, 0, nil, false }
	storage := data[2] // 0 = verbatim, 1 = RLE
	bpc := int(data[3]) // bytes per channel
	w = be16(data, 6)
	h = be16(data, 8)
	channels := be16(data, 10)
	if bpc != 1 || w <= 0 || h <= 0 || channels < 1 || channels > 4 {
		return 0, 0, nil, false
	}
	pixels = make([]u8, w * h * 4, allocator)
	// Default alpha opaque, grey replicated for 1-2 channel images.
	for i in 0..<w*h { pixels[i*4+3] = 255 }

	put :: proc(pixels: []u8, w, h, x, y, channel: int, val: u8) {
		// SGI rows are bottom-first; flip to top-first.
		row := h - 1 - y
		base := (row * w + x) * 4
		if channel < 3 {
			pixels[base + channel] = val
		} else {
			pixels[base + 3] = val
		}
	}

	if storage == 0 {
		off := 512
		for c in 0..<channels {
			for y in 0..<h {
				for x in 0..<w {
					if off >= len(data) { delete(pixels, allocator); return 0, 0, nil, false }
					put(pixels, w, h, x, y, c, data[off])
					off += 1
				}
			}
		}
		if channels <= 2 {
			for i in 0..<w*h {
				pixels[i*4+1] = pixels[i*4]
				pixels[i*4+2] = pixels[i*4]
			}
		}
		return w, h, pixels, true
	}
	if storage != 1 { delete(pixels, allocator); return 0, 0, nil, false }
	// RLE: start/length tables of channels*h big-endian u32 each.
	table := channels * h
	if len(data) < 512 + table * 8 { delete(pixels, allocator); return 0, 0, nil, false }
	for c in 0..<channels {
		for y in 0..<h {
			idx := c * h + y
			start := be32(data, 512 + idx * 4)
			length := be32(data, 512 + table * 4 + idx * 4)
			if start < 0 || start + length > len(data) {
				delete(pixels, allocator)
				return 0, 0, nil, false
			}
			x := 0
			p := start
			end := start + length
			for p < end && x < w {
				count := int(data[p] & 0x7F)
				p += 1
				if count == 0 { break }
				if data[p-1] & 0x80 != 0 {
					// literal run
					for k in 0..<count {
						if p >= end || x >= w { break }
						put(pixels, w, h, x, y, c, data[p])
						p += 1
						x += 1
					}
				} else {
					// repeated byte
					if p >= end { break }
					val := data[p]
					p += 1
					for k in 0..<count {
						if x >= w { break }
						put(pixels, w, h, x, y, c, val)
						x += 1
					}
				}
			}
		}
	}
	// 1-2 channel: replicate grey into g/b.
	if channels <= 2 {
		for i in 0..<w*h {
			pixels[i*4+1] = pixels[i*4]
			pixels[i*4+2] = pixels[i*4]
		}
	}
	return w, h, pixels, true
}
