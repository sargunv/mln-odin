package mln_third_party_skrifa

// Axes of variation in a variable font.

import "core:slice"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Collection of axes in a variable font.
//
// Converts user ([fvar](https://learn.microsoft.com/en-us/typography/opentype/spec/fvar))
// locations to normalized locations. See `axis_collection_location`.
//
// Borrows the font's data: valid until it is freed.
Axis_Collection :: struct {
	fvar: Maybe(read_fonts.Fvar),
	avar: Maybe(read_fonts.Avar),
}

// Creates a new axis collection from the given font.
axis_collection_make :: proc(font: ^read_fonts.Font_Ref) -> Axis_Collection {
	self: Axis_Collection
	if fvar, err := read_fonts.table_provider_fvar(font); err == nil {
		self.fvar = fvar
	}
	if avar, err := read_fonts.table_provider_avar(font); err == nil {
		self.avar = avar
	}
	return self
}

// Returns the number of variation axes in the font.
axis_collection_len :: proc(self: ^Axis_Collection) -> int {
	if fvar, ok := &self.fvar.?; ok {
		return int(read_fonts.fvar_axis_count(fvar))
	}
	return 0
}

// Given a list of variation settings in user space, computes an
// ordered sequence of normalized coordinates.
//
// * Setting selectors that don't match an axis are ignored.
// * Setting values are clamped to the range of their associated axis
//   before normalization.
// * If more than one setting for an axis is provided, the last one is
//   used.
// * Omitted settings are set to 0.0, representing the default position
//   in variation space.
//
// Returns memory from `allocator`; free with `location_destroy`.
//
// # Examples
//
//	axes := font_ref_axes(&font)
//	location := axis_collection_location(
//		&axes,
//		{variation_setting_from_string("wght", 250), variation_setting_from_string("wdth", 75)},
//	)
//	defer location_destroy(&location)
axis_collection_location :: proc(
	self: ^Axis_Collection,
	settings: []Variation_Setting,
	allocator := context.allocator,
) -> Location {
	location := location_make(axis_collection_len(self), allocator)
	axis_collection_location_to_slice(self, settings, location.coords[:])
	return location
}

// Given a list of variation settings in user space, computes an
// ordered sequence of normalized coordinates and stores them in the
// target slice.
//
// * Setting selectors that don't match an axis are ignored.
// * Setting values are clamped to the range of their associated axis
//   before normalization.
// * If more than one setting for an axis is provided, the last one is
//   used.
// * If no setting for an axis is provided, the associated coordinate is
//   set to the normalized value 0.0, representing the default position
//   in variation space.
//
// # Examples
//
//	axes := font_ref_axes(&font)
//	location := make([]Normalized_Coord, axis_collection_len(&axes))
//	axis_collection_location_to_slice(
//		&axes,
//		{variation_setting_from_string("wght", 250), variation_setting_from_string("wdth", 75)},
//		location,
//	)
axis_collection_location_to_slice :: proc(
	self: ^Axis_Collection,
	settings: []Variation_Setting,
	location: []Normalized_Coord,
) {
	fvar, ok := &self.fvar.?
	if !ok {
		slice.zero(location)
		return
	}
	avar, _ := &self.avar.?
	user_coords := make([]read_fonts.Fvar_User_Coord, len(settings), context.temp_allocator)
	for setting, i in settings {
		user_coords[i] = {setting.selector, font_types.fixed_from_f64(f64(setting.value))}
	}
	read_fonts.fvar_user_to_normalized(fvar, avar, user_coords, location)
}
