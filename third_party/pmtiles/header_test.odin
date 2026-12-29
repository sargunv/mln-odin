#+test
#+private file
package mln_third_party_pmtiles

import "core:strings"
import "core:testing"

import "mln:support/testkit"

error_text :: proc(err: Pmt_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	pmt_error_format(&b, err)
	return strings.to_string(b)
}

// Data shorter than a v3 header is still identified by its magic number.
header_identifies_short_data :: proc(t: ^testing.T, data: []u8, error: Pmt_Error) {
	_, err := header_try_from_bytes(data)
	testing.expect(t, err != nil)
	testing.expect_value(t, error_text(err), error_text(error))
}

@(test)
port__header__tests__header_identifies_short_data__case_1_v2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	header_identifies_short_data(t, {'P', 'M', 0x02, 0x00}, Pmt_Error_Unsupported_Pm_Tiles_Version{})
}

@(test)
port__header__tests__header_identifies_short_data__case_2_not_pmtiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	header_identifies_short_data(t, transmute([]u8)string("GIF89a"), Pmt_Error_Invalid_Magic_Number{})
}

compression_from_u8 :: proc(t: ^testing.T, value: u8, compression: Maybe(Compression), encoding: Maybe(string)) {
	result, err := compression_try_from_u8(value)
	ok: Maybe(Compression)
	if err == nil {
		ok = result
	}
	testing.expect_value(t, ok, compression)
	if compression, ok := compression.?; ok {
		testing.expect_value(t, testkit.maybe(compression_content_encoding(compression)), encoding)
	}
}

@(test)
port__header__tests__compression_from_u8__case_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	compression_from_u8(t, 0, .Unknown, nil)
}

@(test)
port__header__tests__compression_from_u8__case_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	compression_from_u8(t, 1, .None, nil)
}

@(test)
port__header__tests__compression_from_u8__case_3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	compression_from_u8(t, 2, .Gzip, "gzip")
}

@(test)
port__header__tests__compression_from_u8__case_4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	compression_from_u8(t, 3, .Brotli, "br")
}

@(test)
port__header__tests__compression_from_u8__case_5 :: proc(t: ^testing.T) {
	testkit.begin(t)
	compression_from_u8(t, 4, .Zstd, "zstd")
}

@(test)
port__header__tests__compression_from_u8__case_6 :: proc(t: ^testing.T) {
	testkit.begin(t)
	compression_from_u8(t, 5, nil, nil)
}

tile_type_from_u8 :: proc(t: ^testing.T, value: u8, tile_type: Maybe(Tile_Type), content_type: string) {
	result, err := tile_type_try_from_u8(value)
	ok: Maybe(Tile_Type)
	if err == nil {
		ok = result
	}
	testing.expect_value(t, ok, tile_type)
	if tile_type, ok := tile_type.?; ok {
		testing.expect_value(t, tile_type_content_type(tile_type), content_type)
	}
}

@(test)
port__header__tests__tile_type_from_u8__case_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_type_from_u8(t, 0, .Unknown, "application/octet-stream")
}

@(test)
port__header__tests__tile_type_from_u8__case_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_type_from_u8(t, 1, .Mvt, "application/vnd.mapbox-vector-tile")
}

@(test)
port__header__tests__tile_type_from_u8__case_3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_type_from_u8(t, 2, .Png, "image/png")
}

@(test)
port__header__tests__tile_type_from_u8__case_4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_type_from_u8(t, 3, .Jpeg, "image/jpeg")
}

@(test)
port__header__tests__tile_type_from_u8__case_5 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_type_from_u8(t, 4, .Webp, "image/webp")
}

@(test)
port__header__tests__tile_type_from_u8__case_6 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_type_from_u8(t, 5, .Avif, "image/avif")
}

@(test)
port__header__tests__tile_type_from_u8__case_7 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_type_from_u8(t, 6, .Mlt, "application/vnd.maplibre-vector-tile")
}

@(test)
port__header__tests__tile_type_from_u8__case_8 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_type_from_u8(t, 7, nil, "")
}
