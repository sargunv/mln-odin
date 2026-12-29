package mln_third_party_read_fonts

// The [Font Variations](https://docs.microsoft.com/en-us/typography/opentype/spec/fvar) table

import "base:intrinsics"
import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"

@(private = "file")
MAX_INLINE_AVAR2_AXES :: 64
// Maximum number of axes for which we will use a quadratic path to normalize user coordinates.
@(private)
MAX_NORMALIZE_QUADRATIC_AXES :: 64
@(private = "file")
MAX_INLINE_NORMALIZE_AXES :: 128

// A user coordinate: the axis tag and the user-space value.
Fvar_User_Coord :: struct {
	tag:   font_types.Tag,
	coord: font_types.Fixed,
}

@(private = "file")
round_f64_to_i32 :: #force_inline proc(value: f64) -> i32 {
	return support.saturating_cast(i32, value + 0.5 if value >= 0.0 else value - 0.5)
}

@(private)
apply_avar2_delta :: #force_inline proc(coord: font_types.Fixed, delta_2dot14: f64) -> font_types.Fixed {
	// HarfBuzz keeps the avar1 result in 16.16 through the avar2 add, and
	// converts the avar2 delta from 2.14 units by multiplying by four.
	return coord + font_types.Fixed(round_f64_to_i32(delta_2dot14 * 4.0))
}

@(private = "file")
sort_axis_order :: proc(axes: []Variation_Axis_Record, axis_order: []u16) {
	axes := axes
	support.sort_unstable_by_with_data(axis_order, proc(a, b: u16, data: rawptr) -> bool {
			axes := (^[]Variation_Axis_Record)(data)^
			return(
				font_types.tag_cmp(variation_axis_record_axis_tag(axes[a]), variation_axis_record_axis_tag(axes[b])) ==
				.Less \
			)
		}, &axes)
}

// The key of `axis_order_partition_point`: the axes and the tag.
@(private = "file")
Axis_Order_Key :: struct {
	axes:      []Variation_Axis_Record,
	tag:       font_types.Tag,
	inclusive: bool,
}

// The number of axes in `axis_order`, which is sorted by tag, whose tag is less
// than the key's, or equal to it where `key.inclusive`.
@(private = "file")
axis_order_partition_point :: proc(axis_order: []u16, key: Axis_Order_Key) -> int {
	index, _ := support.binary_search_by(axis_order, key, proc(i: u16, key: Axis_Order_Key) -> slice.Ordering {
		ordering := font_types.tag_cmp(variation_axis_record_axis_tag(key.axes[i]), key.tag)
		pred := ordering == .Less || (key.inclusive && ordering == .Equal)
		return .Less if pred else .Greater
	})
	return index
}

@(private)
normalize_user_coords :: proc(
	axes: []Variation_Axis_Record,
	user_coords: []Fvar_User_Coord,
	coords: []font_types.Fixed,
) {
	axis_count := min(len(axes), len(coords))
	axes, coords := axes, coords
	axes, coords = axes[:axis_count], coords[:axis_count]
	if axis_count <= MAX_NORMALIZE_QUADRATIC_AXES {
		for user in user_coords {
			tag, user_coord := user.tag, user.coord
			// To permit non-linear interpolation, iterate over all axes to
			// ensure we match multiple axes with the same tag:
			// https://github.com/PeterConstable/OT_Drafts/blob/master/NLI/UnderstandingNLI.md
			for &axis, i in axes {
				if variation_axis_record_axis_tag(axis) == tag {
					coords[i] = variation_axis_record_normalize(&axis, user_coord)
				}
			}
		}
		return
	}
	// Above MAX_NORMALIZE_QUADRATIC_AXES, use an indexed path to avoid O(n^2) behavior
	inline_order: [MAX_INLINE_NORMALIZE_AXES]u16
	spilled_order: []u16
	defer delete(spilled_order)
	axis_order: []u16
	if axis_count <= MAX_INLINE_NORMALIZE_AXES {
		axis_order = inline_order[:axis_count]
	} else {
		spilled_order = make([]u16, axis_count)
		axis_order = spilled_order
	}
	// Initialize axis_order with the identity mapping
	for &axis_index, i in axis_order {
		axis_index = u16(i) // truncates
	}
	// Then sort by tag to group axes with the same tag together, so we can use
	// partition_point to find the range of axes for each tag
	sort_axis_order(axes, axis_order)
	for user in user_coords {
		tag, user_coord := user.tag, user.coord
		start := axis_order_partition_point(axis_order, Axis_Order_Key{axes, tag, false})
		end := axis_order_partition_point(axis_order, Axis_Order_Key{axes, tag, true})
		for i in axis_order[start:end] {
			coords[i] = variation_axis_record_normalize(&axes[i], user_coord)
		}
	}
}

@(private = "file")
apply_avar_mappings :: proc(avar: ^Avar, coords: []font_types.Fixed) {
	if avar == nil {
		return
	}
	maps := avar_axis_segment_maps(avar)
	it := var_len_array_iter(&maps)
	for &coord in coords {
		map_, err := var_len_array_iter_next(&it) or_break
		if err == nil {
			coord = segment_maps_apply(&map_, coord)
		}
	}
}

@(private = "file")
to_normalized_coords :: proc(fixed_coords: []font_types.Fixed, normalized_coords: []font_types.F2_Dot14) {
	for &target_coord, i in normalized_coords[:min(len(normalized_coords), len(fixed_coords))] {
		target_coord = font_types.fixed_to_f2dot14(fixed_coords[i])
	}
}

// Returns the array of variation axis records.
fvar_axes :: proc(self: ^Fvar) -> (axes: []Variation_Axis_Record, err: Read_Error) {
	arrays := fvar_axis_instance_arrays(self) or_return
	return axis_instance_arrays_axes(&arrays), nil
}

// Returns the array of instance records.
fvar_instances :: proc(
	self: ^Fvar,
) -> (
	instances: Computed_Array(Instance_Record, Instance_Record_Args),
	err: Read_Error,
) {
	arrays := fvar_axis_instance_arrays(self) or_return
	return axis_instance_arrays_instances(&arrays), nil
}

// Converts user space coordinates provided by an unordered list
// of `(tag, value)` pairs to normalized coordinates in axis list order.
//
// Stores the resulting normalized coordinates in the given slice.
//
// * User coordinate tags that don't match an axis are ignored.
// * User coordinate values are clamped to the range of their associated
//   axis before normalization.
// * If more than one user coordinate is provided for the same tag, the
//   last one is used.
// * If no user coordinate for an axis is provided, the associated
//   coordinate is set to the normalized value 0.0, representing the
//   default location in variation space.
// * The length of `normalized_coords` should equal the number of axes
//   present in the this table. If the length is smaller, axes at
//   out of bounds indices are ignored. If the length is larger, the
//   excess entries will be filled with zeros.
//
// If the `Avar` table is provided (`avar` not nil), applies remapping of
// coordinates according to the specification.
//
// A font of more than 64 axes allocates scratch from `context.allocator`,
// and frees it before returning.
fvar_user_to_normalized :: proc(
	self: ^Fvar,
	avar: ^Avar,
	user_coords: []Fvar_User_Coord,
	normalized_coords: []font_types.F2_Dot14,
) {
	slice.fill(normalized_coords, font_types.F2_DOT14_ZERO)
	axes, _ := fvar_axes(self)
	actual_len := min(len(axes), len(normalized_coords))
	normalized_coords := normalized_coords
	normalized_coords = normalized_coords[:actual_len]

	inline_fixed: [MAX_INLINE_AVAR2_AXES]font_types.Fixed
	spilled_fixed: []font_types.Fixed
	defer delete(spilled_fixed)
	fixed_coords: []font_types.Fixed
	if actual_len <= MAX_INLINE_AVAR2_AXES {
		fixed_coords = inline_fixed[:actual_len]
	} else {
		spilled_fixed = make([]font_types.Fixed, actual_len)
		fixed_coords = spilled_fixed
	}
	normalize_user_coords(axes, user_coords, fixed_coords)
	apply_avar_mappings(avar, fixed_coords)

	if avar == nil || avar_version(avar) == font_types.MAJOR_MINOR_VERSION_1_0 {
		to_normalized_coords(fixed_coords, normalized_coords)
		return
	}

	varstore, var_store_err, has_var_store := avar_var_store(avar)
	var_index_map, var_index_map_err, has_var_index_map := avar_axis_index_map(avar)

	inline_2dot14: [MAX_INLINE_AVAR2_AXES]font_types.F2_Dot14
	spilled_2dot14: []font_types.F2_Dot14
	defer delete(spilled_2dot14)
	coords_2dot14: []font_types.F2_Dot14
	if actual_len <= MAX_INLINE_AVAR2_AXES {
		coords_2dot14 = inline_2dot14[:actual_len]
	} else {
		spilled_2dot14 = make([]font_types.F2_Dot14, actual_len)
		coords_2dot14 = spilled_2dot14
	}
	to_normalized_coords(fixed_coords, coords_2dot14)

	if has_var_store && var_store_err == nil {
		for &coord, i in fixed_coords {
			var_index := Delta_Set_Index {
				inner = u16(i), // truncates
			}
			if has_var_index_map && var_index_map_err == nil {
				err: Read_Error
				var_index, err = delta_set_index_map_get(&var_index_map, u32(i))
				if err != nil {
					continue
				}
			}
			if delta, ok := item_variation_store_compute_delta(&varstore, var_index, coords_2dot14); ok {
				coord = clamp(
					apply_avar2_delta(coord, font_types.f48_dot16_to_f64(delta)),
					font_types.FIXED_NEG_ONE,
					font_types.FIXED_ONE,
				)
			}
		}
	}

	to_normalized_coords(fixed_coords, normalized_coords)
}

// Returns a normalized coordinate for the given value.
variation_axis_record_normalize :: proc(self: ^Variation_Axis_Record, value: font_types.Fixed) -> font_types.Fixed {
	value := value
	min_value := variation_axis_record_min_value(self^)
	default_value := variation_axis_record_default_value(self^)
	// A malformed axis may have a maximum below its minimum.
	max_value := max(variation_axis_record_max_value(self^), min_value)
	value = clamp(value, min_value, max_value)
	switch {
	case value < default_value:
		value = -font_types.fixed_div(
			font_types.fixed_saturating_sub(default_value, value),
			font_types.fixed_saturating_sub(default_value, min_value),
		)
	case value > default_value:
		value = font_types.fixed_div(
			font_types.fixed_saturating_sub(value, default_value),
			font_types.fixed_saturating_sub(max_value, default_value),
		)
	case:
		value = font_types.FIXED_ZERO
	}
	return clamp(value, font_types.FIXED_NEG_ONE, font_types.FIXED_ONE)
}

// The [InstanceRecord](https://learn.microsoft.com/en-us/typography/opentype/spec/fvar#instancerecord)
Instance_Record :: struct {
	// The name ID for entries in the 'name' table that provide subfamily names for this instance.
	subfamily_name_id:   font_types.Name_Id,
	// Reserved for future use — set to 0.
	flags:               u16,
	// The coordinates array for this instance.
	coordinates:         []font_types.Big_Endian(font_types.Fixed), // Borrowed: valid until the font data is freed.
	// Optional. The name ID for entries in the 'name' table that provide PostScript names for this instance.
	post_script_name_id: Maybe(font_types.Name_Id),
}

// impl(FontReadAt)
instance_record_read_at :: proc(
	$T: typeid,
	data: Font_Data,
	offset: int,
	args: Instance_Record_Args,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Instance_Record {
	return impl_font_read_at(Instance_Record, data, offset, args)
}

Instance_Record_Args :: struct {
	axis_count:    u16,
	instance_size: u16,
}

// impl(FontRead)
instance_record_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: Instance_Record_Args,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Instance_Record {
	axis_count := int(args.axis_count)
	instance_size := int(args.instance_size)
	cursor := font_data_cursor(data)
	subfamily_name_id := cursor_read(&cursor, font_types.Name_Id) or_return
	flags := cursor_read(&cursor, u16) or_return
	coordinates := cursor_read_array(&cursor, font_types.Big_Endian(font_types.Fixed), axis_count) or_return
	// Size of common fields (subfamily_name_id and flags) plus axis coordinates.
	common_byte_len := size_of(u16) * 2 + (axis_count * size_of(font_types.Fixed))
	// The instance contains a post_script_name_id field if the instance size is greater than
	// or equal to the common size plus the 2 bytes for the optional field.
	post_script_name_id: Maybe(font_types.Name_Id)
	if instance_size >= common_byte_len + size_of(u16) {
		id := cursor_read(&cursor, font_types.Name_Id) or_return
		// From <https://learn.microsoft.com/en-us/typography/opentype/spec/fvar#instancerecord>:
		// "If the value is 0xFFFF, then the value is ignored, and no
		// PostScript name equivalent is provided for the instance."
		if u16(id) != 0xFFFF {
			post_script_name_id = id
		}
	}
	return Instance_Record {
			subfamily_name_id = subfamily_name_id,
			flags = flags,
			coordinates = coordinates,
			post_script_name_id = post_script_name_id,
		},
		nil
}

// impl(ComputeSize)
instance_record_compute_size :: proc(
	$T: typeid,
	args: Instance_Record_Args,
) -> (
	size: int,
	err: Read_Error,
) where T ==
	Instance_Record {
	return int(args.instance_size), nil
}
