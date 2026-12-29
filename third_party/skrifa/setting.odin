package mln_third_party_skrifa

// Definitions for specifying variations.

import font_types "mln:third_party/font_types"

// Type for specifying a variation axis setting in user coordinates.
//
// The `selector` field should contain a tag that corresponds to a
// variation axis while the `value` field specifies the desired position
// on the axis in user coordinates (i.e. within the range defined by
// the minimum and maximum values of the axis).
//
// # Example
//
//	// For convenience, a conversion from a string is provided.
//	slightly_bolder := variation_setting_from_string("wght", 720)
//	assert(slightly_bolder == {{'w', 'g', 'h', 't'}, 720})
Variation_Setting :: struct {
	// Tag that specifies the target setting.
	selector: font_types.Tag,
	// The desired value for the setting.
	value:    f32,
}

// The setting of the axis with the tag `selector`. A selector that is not a
// valid tag is `font_types.TAG_DEFAULT`.
variation_setting_from_string :: proc(selector: string, value: f32) -> Variation_Setting {
	return {font_types.tag_from_str(selector) or_else font_types.TAG_DEFAULT, value}
}
