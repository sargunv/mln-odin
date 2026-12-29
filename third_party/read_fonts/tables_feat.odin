package mln_third_party_read_fonts

// The [feature name](https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6feat.html) table.

import "core:slice"

import "mln:support"

// Returns the name for the given feature code.
feat_find :: proc(self: ^Feat, feature: u16) -> (name: Feature_Name, ok: bool) {
	names := feat_names(self)
	ix := support.binary_search_by(names, feature, proc(name: Feature_Name, feature: u16) -> slice.Ordering {
		return cmp_u16(feature_name_feature(name), feature)
	}) or_return
	return names[ix], true
}

// Returns true if the feature settings are mutually exclusive.
feature_name_is_exclusive :: proc(self: Feature_Name) -> bool {
	// Bit 31 signifies a mutually exclusive feature
	return feature_name_feature_flags(self) & 0x8000 != 0
}

// Returns the index of the default setting for the feature.
feature_name_default_setting_index :: proc(self: Feature_Name) -> u16 {
	// If bit 30 is set, the default setting index is in the low byte
	if feature_name_feature_flags(self) & 0x4000 != 0 {
		return feature_name_feature_flags(self) & 0xFF
	}
	return 0
}
