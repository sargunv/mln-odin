package mln_third_party_read_fonts

// The [MVAR (Metrics Variation)](https://docs.microsoft.com/en-us/typography/opentype/spec/mvar) table
//
// The generated part is generated_mvar.odin.

import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"

// ---- tags: Four-byte tags used to represent particular metric or other values. ----

// Horizontal ascender.
TAGS_HASC :: font_types.Tag{'h', 'a', 's', 'c'}
// Horizontal descender.
TAGS_HDSC :: font_types.Tag{'h', 'd', 's', 'c'}
// Horizontal line gap.
TAGS_HLGP :: font_types.Tag{'h', 'l', 'g', 'p'}

// Horizontal clipping ascent.
TAGS_HCLA :: font_types.Tag{'h', 'c', 'l', 'a'}
// Horizontal clipping descent.
TAGS_HCLD :: font_types.Tag{'h', 'c', 'l', 'd'}

// Vertical ascender.
TAGS_VASC :: font_types.Tag{'v', 'a', 's', 'c'}
// Vertical descender.
TAGS_VDSC :: font_types.Tag{'v', 'd', 's', 'c'}
// Vertical line gap.
TAGS_VLGP :: font_types.Tag{'v', 'l', 'g', 'p'}

// X-height.
TAGS_XHGT :: font_types.Tag{'x', 'h', 'g', 't'}
// Cap height.
TAGS_CPHT :: font_types.Tag{'c', 'p', 'h', 't'}

// Subscript em x-offset.
TAGS_SBXO :: font_types.Tag{'s', 'b', 'x', 'o'}
// Subscript em y-offset.
TAGS_SBYO :: font_types.Tag{'s', 'b', 'y', 'o'}
// Subscript em x-size.
TAGS_SBXS :: font_types.Tag{'s', 'b', 'x', 's'}
// Subscript em y-size.
TAGS_SBYS :: font_types.Tag{'s', 'b', 'y', 's'}

// Superscript em x-offset.
TAGS_SPXO :: font_types.Tag{'s', 'p', 'x', 'o'}
// Superscript em y-offset.
TAGS_SPYO :: font_types.Tag{'s', 'p', 'y', 'o'}
// Superscript em x-size.
TAGS_SPXS :: font_types.Tag{'s', 'p', 'x', 's'}
// Superscript em y-size.
TAGS_SPYS :: font_types.Tag{'s', 'p', 'y', 's'}

// Strikeout size.
TAGS_STRS :: font_types.Tag{'s', 't', 'r', 's'}
// Strikeout offset.
TAGS_STRO :: font_types.Tag{'s', 't', 'r', 'o'}

// Underline size.
TAGS_UNDS :: font_types.Tag{'u', 'n', 'd', 's'}
// Underline offset.
TAGS_UNDO :: font_types.Tag{'u', 'n', 'd', 'o'}

// `MVAR` at one location, with the variation store resolved once.
//
// Prefer this over `mvar_metric_delta` when reading more than one metric;
// that resolves the store on every lookup.
//
// Borrowed: `records` and the store point into the font data, and `coords`
// is the caller's; valid while both are.
Mvar_Instance :: struct {
	records: []Mvar_Value_Record,
	ivs:     Item_Variation_Store,
	coords:  []font_types.F2_Dot14,
}

// Returns the table at a location.
//
// `ok` is false at the default location, where every delta is zero, and for a
// font whose variation store cannot be read.
mvar_at :: proc(self: ^Mvar, coords: []font_types.F2_Dot14) -> (instance: Mvar_Instance, ok: bool) {
	if len(coords) == 0 {
		return {}, false
	}
	records := mvar_value_records(self)
	ivs, err := mvar_item_variation_store(self) or_return
	if err != nil {
		return {}, false
	}
	return {records = records, ivs = ivs, coords = coords}, true
}

// Returns the delta for a metric; `ok` is false for one the font does not vary.
//
// Tags are the `TAGS_*` constants. The delta is in design units, added to the
// value the metric's own table holds, and left unrounded so a caller can round
// it its own way.
mvar_instance_get :: proc(self: ^Mvar_Instance, tag: font_types.Tag) -> (delta: font_types.F48_Dot16, ok: bool) {
	index := support.binary_search_by(
		self.records,
		tag,
		proc(record: Mvar_Value_Record, tag: font_types.Tag) -> slice.Ordering {
			return font_types.tag_cmp(mvar_value_record_value_tag(record), tag)
		},
	) or_return
	record := self.records[index]
	return item_variation_store_compute_delta(
		&self.ivs,
		{
			outer = mvar_value_record_delta_set_outer_index(record),
			inner = mvar_value_record_delta_set_inner_index(record),
		},
		self.coords,
	)
}

// Returns the metric delta for the specified tag and normalized variation
// coordinates. Possible tags are the `TAGS_*` constants.
//
// `ok` is false for a metric the font does not vary, and for one it states
// unreadably.
mvar_metric_delta :: proc(
	self: ^Mvar,
	tag: font_types.Tag,
	coords: []font_types.F2_Dot14,
) -> (
	delta: font_types.Fixed,
	ok: bool,
) {
	records := mvar_value_records(self)
	lo := 0
	hi := len(records)
	for lo < hi {
		i := (lo + hi) / 2
		record := records[i]
		switch font_types.tag_cmp(tag, mvar_value_record_value_tag(record)) {
		case .Less:
			hi = i
		case .Greater:
			lo = i + 1
		case .Equal:
			ivs, err := mvar_item_variation_store(self) or_return
			if err != nil {
				return {}, false
			}
			value := item_variation_store_compute_delta(
				&ivs,
				{
					outer = mvar_value_record_delta_set_outer_index(record),
					inner = mvar_value_record_delta_set_inner_index(record),
				},
				coords,
			) or_return
			return font_types.fixed_from_i32(font_types.f48_dot16_to_i32(value)), true
		}
	}
	return {}, false
}
