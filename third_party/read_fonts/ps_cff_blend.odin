package mln_third_party_read_fonts

// Support for the dictionary and charstring blend operator.

import font_types "mln:third_party/font_types"

// The maximum number of region scalars that we precompute.
//
// Completely made up number chosen to balance size with trying to capture as
// many precomputed regions as possible.
//
// TODO: measure with a larger set of CFF2 fonts and adjust accordingly.
@(private = "file")
MAX_PRECOMPUTED_SCALARS :: 16

// State for processing the blend operator for DICTs and charstrings.
//
// To avoid allocation, scalars are computed on demand but this can be
// prohibitively expensive in charstrings where blends are applied to
// large numbers of elements. To amortize the cost, a fixed number of
// precomputed scalars are stored internally and the overflow is computed
// as needed.
//
// The `MAX_PRECOMPUTED_SCALARS` constant determines the size of the
// internal buffer (currently 16).
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/cff2charstr#45-variation-data-operators>
Blend_State :: struct {
	store:          Item_Variation_Store,
	coords:         []font_types.F2_Dot14, // Borrowed: valid until the caller's coordinates are freed.
	store_index:    u16,
	// The following are dependent on the current `store_index`
	data:           Maybe(Item_Variation_Data),
	region_indices: []font_types.Big_Endian(u16), // Borrowed: valid until the font data is freed.
	scalars:        [MAX_PRECOMPUTED_SCALARS]font_types.Fixed,
}

// A blend state over `store` at the normalized `coords`, for the
// ItemVariationData at `store_index`. The state borrows `coords`.
blend_state_make :: proc(
	store: Item_Variation_Store,
	coords: []font_types.F2_Dot14,
	store_index: u16,
) -> (
	state: Blend_State,
	err: Error,
) {
	state = {
		store       = store,
		coords      = coords,
		store_index = store_index,
	}
	blend_state_update_precomputed_scalars(&state) or_return
	return state, .None
}

// Sets the active variation store index.
//
// This should be called with the operand of the `vsindex` operator
// for both DICTs and charstrings.
blend_state_set_store_index :: proc(self: ^Blend_State, store_index: u16) -> Error {
	if self.store_index != store_index {
		self.store_index = store_index
		blend_state_update_precomputed_scalars(self) or_return
	}
	return .None
}

// Returns the number of variation regions for the currently active
// variation store index.
blend_state_region_count :: proc(self: ^Blend_State) -> (count: int, err: Error) {
	return len(self.region_indices), .None
}

// The cursor of `blend_state_scalars`: the precomputed scalars, then the
// scalars of the regions past them, computed as they are reached.
Blend_State_Scalars_Iter :: struct {
	state: ^Blend_State, // Borrowed: valid while the state is neither changed nor moved.
	index: int,
}

// Returns an iterator yielding scalars for each variation region of
// the currently active variation store index.
blend_state_scalars :: proc(self: ^Blend_State) -> (it: Blend_State_Scalars_Iter, err: Error) {
	return {state = self}, .None
}

// The next region's scalar, or its error; `ok` is false past the last
// region.
blend_state_scalars_iter_next :: proc(
	it: ^Blend_State_Scalars_Iter,
) -> (
	scalar: font_types.Fixed,
	err: Error,
	ok: bool,
) {
	self := it.state
	total_count := len(self.region_indices)
	cached_count := min(MAX_PRECOMPUTED_SCALARS, total_count)
	i := it.index
	if i < cached_count {
		it.index += 1
		return self.scalars[i], .None, true
	}
	// `remaining_regions` is empty unless there are more regions than the
	// cache holds.
	if total_count > MAX_PRECOMPUTED_SCALARS && i < total_count {
		it.index += 1
		scalar, err = blend_state_region_scalar(self, font_types.big_endian_get(self.region_indices[i]))
		return scalar, err, true
	}
	return
}

@(private = "file")
blend_state_update_precomputed_scalars :: proc(self: ^Blend_State) -> Error {
	self.data = nil
	self.region_indices = nil
	store := &self.store
	variation_data := item_variation_store_item_variation_data(store)
	data, data_err, ok := array_of_nullable_offsets_get(&variation_data, int(self.store_index))
	if !ok {
		return .Malformed
	}
	error_from_read_error(data_err) or_return
	region_indices := item_variation_data_region_indexes(&data)
	list, list_err := item_variation_store_variation_region_list(store)
	error_from_read_error(list_err) or_return
	regions := variation_region_list_variation_regions(&list)
	// Precompute scalars for all regions up to MAX_PRECOMPUTED_SCALARS
	for region_ix, i in region_indices {
		if i >= MAX_PRECOMPUTED_SCALARS {
			break
		}
		region, region_err := computed_array_get(&regions, int(font_types.big_endian_get(region_ix)))
		error_from_read_error(region_err) or_return
		self.scalars[i] = variation_region_compute_scalar(&region, self.coords)
	}
	self.data = data
	self.region_indices = region_indices
	return .None
}

@(private = "file")
blend_state_region_scalar :: proc(self: ^Blend_State, index: u16) -> (scalar: font_types.Fixed, err: Error) {
	list, list_err := item_variation_store_variation_region_list(&self.store)
	error_from_read_error(list_err) or_return
	regions := variation_region_list_variation_regions(&list)
	region, region_err := computed_array_get(&regions, int(index))
	if region_err != nil {
		return {}, .Malformed
	}
	return variation_region_compute_scalar(&region, self.coords), .None
}
