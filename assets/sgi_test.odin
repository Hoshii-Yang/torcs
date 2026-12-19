package assets

import "core:testing"

@(private)
sgi_header :: proc(storage: u8, w, h, channels: int) -> [512]byte {
	d: [512]byte
	d[0] = 0x01; d[1] = 0xDA
	d[2] = storage
	d[3] = 1
	d[5] = 3
	d[6] = u8(w >> 8); d[7] = u8(w)
	d[8] = u8(h >> 8); d[9] = u8(h)
	d[10] = u8(channels >> 8); d[11] = u8(channels)
	return d
}

@(test)
test_sgi_verbatim :: proc(t: ^testing.T) {
	// 2x2 RGB, bottom row first in file.
	data: [dynamic]byte
	defer delete(data)
	hdr := sgi_header(0, 2, 2, 3)
	append(&data, ..hdr[:])
	append(&data, 10, 20, 30, 40) // R: bottom row 10,20 top row 30,40
	append(&data, 50, 60, 70, 80) // G
	append(&data, 90, 100, 110, 120) // B
	w, h, px, ok := decode_sgi_rgba(data[:])
	defer delete(px)
	testing.expect(t, ok && w == 2 && h == 2, "decode ok")
	// top-left pixel = file top row first column
	testing.expect_value(t, px[0], u8(30))
	testing.expect_value(t, px[1], u8(70))
	testing.expect_value(t, px[2], u8(110))
	testing.expect_value(t, px[3], u8(255))
	// bottom-left
	testing.expect_value(t, px[8], u8(10))
}

@(test)
test_sgi_rle :: proc(t: ^testing.T) {
	// 4x1 RGBA RLE: each channel one scanline.
	// R: repeat 200 x4; G: literal 1,2,3,4; B: repeat 7 x4; A: repeat 255 x4.
	scans := [4][]byte{
		{4, 200, 0},
		{0x84, 1, 2, 3, 4, 0},
		{4, 7, 0},
		{4, 255, 0},
	}
	data: [dynamic]byte
	defer delete(data)
	hdr := sgi_header(1, 4, 1, 4)
	append(&data, ..hdr[:])
	table := 4 // channels*h
	start := 512 + table * 8
	for s in scans {
		append(&data, u8(start >> 24), u8(start >> 16), u8(start >> 8), u8(start))
		start += len(s)
	}
	for s in scans {
		append(&data, 0, 0, 0, u8(len(s)))
	}
	for s in scans { append(&data, ..s) }
	w, h, px, ok := decode_sgi_rgba(data[:])
	defer delete(px)
	testing.expect(t, ok && w == 4 && h == 1, "rle decode ok")
	testing.expect_value(t, px[0], u8(200))
	testing.expect_value(t, px[1], u8(1))
	testing.expect_value(t, px[5], u8(2))
	testing.expect_value(t, px[2], u8(7))
	testing.expect_value(t, px[3], u8(255))
}

@(test)
test_sgi_garbage :: proc(t: ^testing.T) {
	_, _, _, ok := decode_sgi_rgba([]byte{1, 2, 3})
	testing.expect(t, !ok, "garbage rejected")
}
