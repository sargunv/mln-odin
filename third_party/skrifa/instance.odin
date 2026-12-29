package mln_third_party_skrifa

import "mln:support"
import font_types "mln:third_party/font_types"

// Type for a normalized variation coordinate.
Normalized_Coord :: font_types.F2_Dot14

// Font size in pixels per em units.
//
// Sizes in this package are represented as a ratio of pixels to the size of
// the em square defined by the font. This is equivalent to the `px` unit
// in CSS (assuming a DPI scale factor of 1.0).
//
// To retrieve metrics and outlines in font units, use the unscaled
// size `Size(nil)`.
Size :: distinct Maybe(f32)

// Computes a fixed point linear scale factor that matches FreeType.
@(private)
size_fixed_linear_scale :: proc(self: Size, units_per_em: u16) -> font_types.Fixed {
	// FreeType computes a 16.16 scale factor that converts to 26.6.
	// This is done in two steps, assuming use of FT_Set_Pixel_Size:
	// 1) height is multiplied by 64:
	//    <https://gitlab.freedesktop.org/freetype/freetype/-/blob/49781ab72b2dfd0f78172023921d08d08f323ade/src/base/ftobjs.c#L3596>
	// 2) this value is divided by UPEM:
	//    (here, scaled_h=height and h=upem)
	//    <https://gitlab.freedesktop.org/freetype/freetype/-/blob/49781ab72b2dfd0f78172023921d08d08f323ade/src/base/ftobjs.c#L3312>
	if ppem, ok := self.?; ok && units_per_em > 0 {
		return font_types.fixed_div(
			font_types.Fixed(support.saturating_cast(i32, ppem * 64.)),
			font_types.Fixed(i32(units_per_em)),
		)
	}
	// This is an identity scale for the pattern
	// `mul_div(value, scale, 64)`
	return font_types.Fixed(0x10000 * 64)
}

// Reference to an ordered sequence of normalized variation coordinates.
//
// This type represents a position in the variation space where each
// coordinate corresponds to an axis (in the same order as the `fvar` table)
// and is a normalized value in the range `[-1..1]`.
//
// See [Coordinate Scales and Normalization](https://learn.microsoft.com/en-us/typography/opentype/spec/otvaroverview#coordinate-scales-and-normalization)
// for further details.
//
// If the array is larger in length than the number of axes, extraneous
// values are ignored. If it is smaller, unrepresented axes are assumed to be
// at their default positions (i.e. 0).
//
// The zero value represents the default position for each axis.
//
// Normalized coordinates are ignored for non-variable fonts.
Location_Ref :: distinct []Normalized_Coord // Borrowed: valid until the coordinates are freed.

// Returns true if this represents the default location in variation
// space.
//
// This is represented a set of normalized coordinates that is either
// empty or contains all zeroes.
location_ref_is_default :: proc(self: Location_Ref) -> bool {
	for coord in self {
		if coord != font_types.F2_DOT14_ZERO {
			return false
		}
	}
	return true
}

// Returns the underlying coordinate array if any of the entries are
// non-zero. Otherwise returns the empty slice.
//
// This allows internal routines to bypass expensive variation code
// paths by just checking for an empty slice.
@(private)
location_ref_effective_coords :: proc(self: Location_Ref) -> []Normalized_Coord {
	if location_ref_is_default(self) {
		return {}
	}
	return ([]Normalized_Coord)(self)
}

// How many coordinates a `Location` reserves at least.
@(private = "file")
MAX_INLINE_COORDS :: 8

// Ordered sequence of normalized variation coordinates.
//
// This is an owned version of `Location_Ref`. See the documentation on that
// type for more detail. Destroy with `location_destroy`.
Location :: struct {
	coords: [dynamic]Normalized_Coord, // Owned.
}

// Creates a new location with the given number of normalized coordinates.
//
// Each element will be initialized to the default value (0.0). Returns
// memory from `allocator`; free with `location_destroy`.
location_make :: proc(len_: int, allocator := context.allocator) -> Location {
	return {make([dynamic]Normalized_Coord, len_, max(len_, MAX_INLINE_COORDS), allocator)}
}

// Frees the coordinates.
location_destroy :: proc(self: ^Location) {
	delete(self.coords)
	self^ = {}
}

// Borrows the coordinates of `value`: valid until they are freed.
location_ref_from_location :: proc(value: ^Location) -> Location_Ref {
	return Location_Ref(value.coords[:])
}
