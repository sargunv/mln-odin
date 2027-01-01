package mln_engine

import "core:fmt"
import "core:strings"
import mln_style "mln:style"
import fast_mvt "mln:third_party/fast_mvt"

// An error reading tile data: a layer, a feature or a feature's geometry that
// can't be decoded; nil is success. The error lives in temp memory.
@(private)
Tile_Error :: union #shared_nil {
	// A tile, layer or feature fast_mvt can't decode, or a feature's malformed
	// tags.
	fast_mvt.Mvt_Error,
	Maybe(Tile_Error_Geometry),
	// An index past the end.
	mln_style.Out_Of_Range,
}

// A feature's geometry that can't be decoded.
@(private)
Tile_Error_Geometry :: distinct string

// The error for geometry that can't be decoded, for the reason `message`.
// Borrows `message`.
@(private, require_results)
tile_error_geometry :: proc(message: string) -> Tile_Error {
	return Maybe(Tile_Error_Geometry)(Tile_Error_Geometry(message))
}

// `tile_error_geometry` of a text formatted in temp memory.
@(private, require_results)
tile_error_geometryf :: proc(format: string, args: ..any) -> Tile_Error {
	return Maybe(Tile_Error_Geometry)(Tile_Error_Geometry(fmt.tprintf(format, ..args)))
}

// Leaves `err` nil. Its text and data live in temp memory, so there is nothing
// to free.
@(private)
tile_error_destroy :: proc(err: ^Tile_Error) {
	err^ = nil
}

// The text of the error it wraps, or the geometry's message.
@(private)
tile_error_format :: proc(b: ^strings.Builder, err: Tile_Error) {
	switch e in err {
	case fast_mvt.Mvt_Error:
		when FEATURE_MVT {
			fast_mvt.mvt_error_format(b, e)
		}
	case Maybe(Tile_Error_Geometry):
		strings.write_string(b, string(e.? or_else ""))
	case mln_style.Out_Of_Range:
		mln_style.out_of_range_format(b, e)
	}
}

// The error for index `n` of a list of `size` elements.
@(private, require_results)
tile_error_out_of_range :: proc(n: int, size: int) -> Tile_Error {
	return mln_style.Out_Of_Range(
		new_clone(mln_style.Out_Of_Range_Data{index = n, len = size}, context.temp_allocator),
	)
}

// A `.Failed` error with `err`'s text; nil stays nil.
@(require_results)
error_from_tile_error :: proc(err: Tile_Error) -> mln_style.Error {
	if err == nil {
		return nil
	}
	b := strings.builder_make(context.temp_allocator)
	tile_error_format(&b, err)
	return mln_style.error_failed(strings.to_string(b))
}
