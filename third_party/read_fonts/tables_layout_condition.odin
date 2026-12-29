package mln_third_party_read_fonts

// Shared evaluation of layout and VARC conditions.
//
// A `delta` proc resolves a variation index and gets the caller's `data`.

import font_types "mln:third_party/font_types"

// What `store_deltas_call` reads the deltas from.
Store_Deltas :: struct {
	// Borrowed; nil for a missing store.
	store:  ^Item_Variation_Store,
	// Borrowed: valid while the deltas are used.
	coords: []font_types.F2_Dot14,
}

// The data with which `condition_evaluate` and its like read deltas from `store`, usually the GDEF variation store: pass
// `store_deltas_call` and a pointer to the result.
//
// A missing store or delta set has a delta of zero.
store_deltas :: proc(store: ^Item_Variation_Store, coords: []font_types.F2_Dot14) -> Store_Deltas {
	return {store = store, coords = coords}
}

// The delta for `index`, for `condition_evaluate`.
store_deltas_call :: proc(index: u32, self: ^Store_Deltas) -> (delta: f64, err: Error) {
	if self.store == nil {
		return 0, .None
	}
	value := item_variation_store_compute_delta(self.store, {u16(index >> 16), u16(index)}, self.coords) or_else 0
	return font_types.f48_dot16_to_f64(value), .None
}

// Evaluates this condition at the given normalized coordinates.
//
// Missing coordinates are zero. `delta` resolves format-2 variation
// indices using the caller's variation store; it is not called for
// `NO_VARIATION_INDEX`. The value is tested before rounding.
//
// A condition of an unknown format is false. Malformed children and
// evaluation limits return errors, including beneath a NOT condition.
// AND and OR conditions short-circuit.
condition_evaluate :: proc(
	self: ^Condition,
	coords: []font_types.F2_Dot14,
	delta: proc(index: u32, data: ^$D) -> (delta: f64, err: Error),
	data: ^D,
) -> (
	value: bool,
	err: Error,
) {
	evaluator := evaluator_make(coords, delta, data)
	return evaluator_evaluate(&evaluator, self, MAX_RECURSION_DEPTH)
}

// Evaluates all conditions in this set, sharing one total-work budget.
//
// A null condition offset is unconditional. See `condition_evaluate`
// for variation-delta resolution and error handling.
condition_set_evaluate :: proc(
	self: ^Condition_Set,
	coords: []font_types.F2_Dot14,
	delta: proc(index: u32, data: ^$D) -> (delta: f64, err: Error),
	data: ^D,
) -> (
	value: bool,
	err: Error,
) {
	offsets := condition_set_condition_offsets(self)
	if len(offsets) != int(condition_set_condition_count(self)) {
		return false, .Malformed
	}
	evaluator := evaluator_make(coords, delta, data)
	for offset in offsets {
		holds := evaluator_evaluate_offset(
			&evaluator,
			condition_set_offset_data(self),
			u32(font_types.big_endian_get(offset)),
			MAX_RECURSION_DEPTH,
		) or_return
		if !holds {
			return false, .None
		}
	}
	return true, .None
}

// Evaluates this record's condition, relative to its FeatureLookups table.
//
// A null offset is unconditional. See `condition_evaluate` for
// variation-delta resolution and error handling.
lookup_condition_record_evaluate :: proc(
	self: Lookup_Condition_Record,
	table: Font_Data,
	coords: []font_types.F2_Dot14,
	delta: proc(index: u32, data: ^$D) -> (delta: f64, err: Error),
	data: ^D,
) -> (
	value: bool,
	err: Error,
) {
	evaluator := evaluator_make(coords, delta, data)
	return evaluator_evaluate_record(&evaluator, table, self)
}

// Evaluates conditions under one total-work budget.
@(private)
Evaluator :: struct {
	coords:        []font_types.F2_Dot14, // Borrowed.
	delta:         proc(index: u32, data: rawptr) -> (delta: f64, err: Error),
	data:          rawptr, // Borrowed.
	remaining_ops: int,
}

@(private)
evaluator_make :: proc(
	coords: []font_types.F2_Dot14,
	delta: proc(index: u32, data: ^$D) -> (delta: f64, err: Error),
	data: ^D,
) -> Evaluator {
	return Evaluator {
		coords        = coords,
		// A `^D` and a `rawptr` are passed alike, so one evaluator serves every `D`.
		delta         = transmute(proc(index: u32, data: rawptr) -> (delta: f64, err: Error))delta,
		data          = data,
		// Enough for a full flat ConditionSet, while bounding repeated
		// visits when several offsets refer to the same child.
		remaining_ops = int(max(u16)) + 1,
	}
}

// Evaluates a lookup condition record, relative to its FeatureLookups
// table.
@(private)
evaluator_evaluate_record :: proc(
	self: ^Evaluator,
	data: Font_Data,
	record: Lookup_Condition_Record,
) -> (
	value: bool,
	err: Error,
) {
	return evaluator_evaluate_offset(
		self,
		data,
		u32(lookup_condition_record_condition_offset(record).offset),
		MAX_RECURSION_DEPTH,
	)
}

@(private = "file")
evaluator_evaluate_offset :: proc(
	self: ^Evaluator,
	data: Font_Data,
	offset: u32,
	depth: int,
) -> (
	value: bool,
	err: Error,
) {
	if offset == 0 {
		return true, .None
	}
	child, ok := font_data_split_off(data, int(offset))
	if !ok {
		return false, .Malformed
	}
	condition, read_err := font_read_read(Condition, child)
	if read_err != nil {
		// The spec treats a condition of an unknown format as false.
		if _, invalid_format := read_err.(Read_Error_Invalid_Format); invalid_format {
			return false, .None
		}
		return false, error_from_read_error(read_err)
	}
	return evaluator_evaluate(self, &condition, depth)
}

@(private = "file")
evaluator_evaluate :: proc(self: ^Evaluator, cond: ^Condition, depth: int) -> (value: bool, err: Error) {
	if depth == 0 || self.remaining_ops == 0 {
		return false, .Limit_Exceeded
	}
	self.remaining_ops -= 1
	switch &condition in cond {
	case Condition_Format1:
		axis := int(condition_format1_axis_index(&condition))
		coord := self.coords[axis] if axis < len(self.coords) else font_types.F2_Dot14(0)
		return coord >= condition_format1_filter_range_min_value(&condition) &&
			coord <= condition_format1_filter_range_max_value(&condition),
			.None
	case Condition_Format2:
		index := condition_format2_var_index(&condition)
		delta := 0.0
		if index != NO_VARIATION_INDEX {
			delta = self.delta(index, self.data) or_return
		}
		return f64(condition_format2_default_value(&condition)) + delta > 0.0, .None
	case Condition_Format3:
		offsets := condition_format3_condition_offsets(&condition)
		if len(offsets) != int(condition_format3_condition_count(&condition)) {
			return false, .Malformed
		}
		for offset in offsets {
			holds := evaluator_evaluate_offset(
				self,
				condition_format3_offset_data(&condition),
				font_types.offset24_to_u32(font_types.big_endian_get(offset)),
				depth - 1,
			) or_return
			if !holds {
				return false, .None
			}
		}
		return true, .None
	case Condition_Format4:
		offsets := condition_format4_condition_offsets(&condition)
		if len(offsets) != int(condition_format4_condition_count(&condition)) {
			return false, .Malformed
		}
		for offset in offsets {
			holds := evaluator_evaluate_offset(
				self,
				condition_format4_offset_data(&condition),
				font_types.offset24_to_u32(font_types.big_endian_get(offset)),
				depth - 1,
			) or_return
			if holds {
				return true, .None
			}
		}
		return false, .None
	case Condition_Format5:
		holds := evaluator_evaluate_offset(
			self,
			condition_format5_offset_data(&condition),
			font_types.offset24_to_u32(condition_format5_condition_offset(&condition)),
			depth - 1,
		) or_return
		return !holds, .None
	}
	return false, .None
}
