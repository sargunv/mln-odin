package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:math"
import "core:slice"
import "core:strings"
import mln_style "mln:style"
import "mln:support"

// Evaluates layer filters once per group of features they can't
// tell apart, or once per feature for all the layers that compare the same
// value, rather than once per feature for each layer.

// Which features of a source layer a filter selected, stored sparsely so
// layouts don't scan rejected features or allocate a per-feature `[]bool`.
//
// Free it with `selected_destroy`.
@(private)
Selected :: union #no_nil {
	// No feature matched.
	Selected_Empty,
	// Every feature matched.
	Selected_All,
	// Sorted matching feature indices in a range of a shared list.
	Selected_Slice,
	// Packed bitset of matching features (bit `i` in word `i / 64`).
	[dynamic]u64, // Owned.
}

@(private)
Selected_Empty :: struct {}

@(private)
Selected_All :: struct {}

// The indices at `range` of the shared list.
@(private)
Selected_Slice :: struct {
	indices: ^support.Shared_Slice(u32), // Strong.
	range:   support.Range(int),
}

@(private)
selected_destroy :: proc(self: ^Selected) {
	switch s in self {
	case Selected_Empty, Selected_All:
	case Selected_Slice:
		support.arc_release(s.indices)
	case [dynamic]u64:
		delete(s)
	}
	self^ = Selected_Empty{}
}

@(private, require_results)
selected_contains :: #force_inline proc(self: ^Selected, index: int) -> bool {
	switch &s in self {
	case Selected_Empty:
		return false
	case Selected_All:
		return true
	case Selected_Slice:
		_, found := slice.binary_search(s.indices.items[s.range.start:s.range.end], u32(index))
		return found
	case [dynamic]u64:
		// A negative index is past the end.
		at := uint(index)
		return at / 64 < uint(len(s)) && (s[at / 64] >> (at % 64)) & 1 != 0
	}
	return false
}

// The matching features' indices, of a layer of `len_` features. The cursor
// borrows `self`: loop with `for index in selected_iter_next(&it)`.
@(private, require_results)
selected_candidates :: #force_inline proc(self: ^Selected, len_: int) -> Selected_Iter {
	switch &s in self {
	case Selected_Empty:
		return support.Range(int){0, 0}
	case Selected_All:
		return support.Range(int){0, len_}
	case Selected_Slice:
		return Selected_Iter_Slice(s.indices.items[s.range.start:s.range.end])
	case [dynamic]u64:
		return Selected_Iter_Bits{words = s[:], current = s[0] if len(s) > 0 else 0, len = len_}
	}
	return {}
}

// Iterates candidate feature indices in ascending order.
@(private)
Selected_Iter :: union #no_nil {
	support.Range(int),
	Selected_Iter_Slice,
	Selected_Iter_Bits,
}

// The indices still to give.
@(private)
Selected_Iter_Slice :: distinct []u32 // Borrowed: valid while the `Selected` lives.

@(private)
Selected_Iter_Bits :: struct {
	words:      []u64, // Borrowed: valid while the `Selected` lives.
	word_index: int,
	current:    u64,
	len:        int `debug:"len"`,
}

@(private)
selected_iter_next :: #force_inline proc(self: ^Selected_Iter) -> (index: int, ok: bool) {
	switch &it in self {
	case support.Range(int):
		if it.start >= it.end {
			return 0, false
		}
		index = it.start
		it.start += 1
	case Selected_Iter_Slice:
		if len(it) == 0 {
			return 0, false
		}
		index = int(it[0])
		it = it[1:]
	case Selected_Iter_Bits:
		for it.current == 0 {
			it.word_index += 1
			if it.word_index >= len(it.words) {
				return 0, false
			}
			it.current = it.words[it.word_index]
		}
		tz := int(intrinsics.count_trailing_zeros(it.current))
		it.current &= it.current - 1
		index = it.word_index * 64 + tz
		if index >= it.len {
			return 0, false
		}
	}
	return index, true
}

// Inverted index from scalar operand values to matching feature indices,
// packed into one shared slice so equality lookups allocate nothing. Free it
// with `filter_groups_feature_index_destroy`.
@(private = "file")
Filter_Groups_Feature_Index :: struct {
	null:      support.Range(int),
	bools:     [2]support.Range(int),
	// By the bits of the number.
	numbers:   map[u64]support.Range(int), // Owned.
	strings:   map[string]support.Range(int), // Owned, with its keys.
	indices:   ^support.Shared_Slice(u32), // Strong.
	len:       int `debug:"len"`,
	allocator: runtime.Allocator, // The maps' and the keys'.
}

@(private = "file")
filter_groups_feature_index_destroy :: proc(self: ^Filter_Groups_Feature_Index) {
	delete(self.numbers)
	for key in self.strings {
		delete(key, self.allocator)
	}
	delete(self.strings)
	support.arc_release(self.indices)
	self^ = {}
}

// The features whose operand equals `value`, sharing the index's list; not
// ok for a value that isn't indexed.
@(private = "file", require_results)
filter_groups_feature_index_select :: proc(
	self: ^Filter_Groups_Feature_Index,
	value: ^mln_style.Expression_Value,
) -> (
	selected: Selected,
	ok: bool,
) {
	range: support.Range(int)
	#partial switch v in value {
	case mln_style.Expression_Value_Null:
		range = self.null
	case bool:
		range = self.bools[int(v)]
	case f64:
		if math.is_nan(v) {
			return {}, false
		}
		// A number that no feature has reads the empty range.
		range = self.numbers[number_bits(v)]
	case string:
		range = self.strings[v]
	case:
		return {}, false
	}
	if range.start >= range.end {
		return Selected_Empty{}, true
	}
	if range.end - range.start == self.len {
		return Selected_All{}, true
	}
	return Selected_Slice{support.arc_clone(self.indices), range}, true
}

// The key of a number in an index: its bits, 0 for both zeros.
@(private = "file", require_results)
number_bits :: proc(n: f64) -> u64 {
	return 0 if n == 0.0 else transmute(u64)n
}

// Made by `feature_index_builder_default`. Finish it with
// `filter_groups_feature_index_builder_finish`, or free it with
// `feature_index_builder_destroy`.
@(private = "file")
Feature_Index_Builder :: struct {
	null:      [dynamic]u32, // Owned.
	bools:     [2][dynamic]u32, // Owned.
	numbers:   map[u64][dynamic]u32, // Owned, with its lists.
	strings:   map[string][dynamic]u32, // Owned, with its keys and lists.
	allocator: runtime.Allocator,
}

// Returns memory from `allocator`; free it with
// `feature_index_builder_destroy`.
@(private = "file", require_results)
feature_index_builder_default :: proc(allocator := context.allocator) -> Feature_Index_Builder {
	return {
		null = make([dynamic]u32, allocator),
		bools = {make([dynamic]u32, allocator), make([dynamic]u32, allocator)},
		numbers = make(map[u64][dynamic]u32, allocator),
		strings = make(map[string][dynamic]u32, allocator),
		allocator = allocator,
	}
}

@(private = "file")
feature_index_builder_destroy :: proc(self: ^Feature_Index_Builder) {
	delete(self.null)
	for list in self.bools {
		delete(list)
	}
	for _, list in self.numbers {
		delete(list)
	}
	delete(self.numbers)
	for key, list in self.strings {
		delete(key, self.allocator)
		delete(list)
	}
	delete(self.strings)
	self^ = {}
}

@(private = "file")
feature_index_builder_push_number :: proc(self: ^Feature_Index_Builder, n: f64, i: u32) {
	if math.is_nan(n) {
		return
	}
	bits := number_bits(n)
	if bits not_in self.numbers {
		self.numbers[bits] = make([dynamic]u32, self.allocator)
	}
	append(&self.numbers[bits], i)
}

// Copies `s` if it is new.
@(private = "file")
feature_index_builder_push_str :: proc(self: ^Feature_Index_Builder, s: string, i: u32) {
	if bucket, known := &self.strings[s]; known {
		append(bucket, i)
	} else {
		feature_index_builder_push_owned_str(self, strings.clone(s, self.allocator), i)
	}
}

// Takes ownership of `s`, which must come from the builder's allocator.
@(private = "file")
feature_index_builder_push_owned_str :: proc(self: ^Feature_Index_Builder, s: string, i: u32) {
	if bucket, known := &self.strings[s]; known {
		append(bucket, i)
		delete(s, self.allocator)
	} else {
		list := make([dynamic]u32, 0, 1, self.allocator)
		append(&list, i)
		self.strings[s] = list
	}
}

@(private = "file")
feature_index_builder_push_ref :: proc(self: ^Feature_Index_Builder, value: Maybe(mln_style.Value_Ref), i: u32) {
	value_ref: mln_style.Value_Ref = value.? or_else mln_style.Value_Ref_Null{}
	switch v in value_ref {
	case mln_style.Value_Ref_Null:
		append(&self.null, i)
	case bool:
		append(&self.bools[int(v)], i)
	case f64:
		feature_index_builder_push_number(self, v, i)
	case i64:
		feature_index_builder_push_number(self, f64(v), i)
	case u64:
		feature_index_builder_push_number(self, f64(v), i)
	case string:
		feature_index_builder_push_str(self, v, i)
	case []mln_style.Feature_Value, ^mln_style.Value_Object:
	}
}

// Takes ownership of `value`, whose memory must come from the builder's
// allocator.
@(private = "file")
feature_index_builder_push_value :: proc(self: ^Feature_Index_Builder, value: mln_style.Expression_Value, i: u32) {
	value := value
	#partial switch v in value {
	case mln_style.Expression_Value_Null:
		append(&self.null, i)
	case bool:
		append(&self.bools[int(v)], i)
	case f64:
		feature_index_builder_push_number(self, v, i)
	case string:
		feature_index_builder_push_owned_str(self, v, i)
	case:
		mln_style.expression_value_destroy(&value, self.allocator)
	}
}

// The index of a layer of `len_` features. Takes ownership of `self`. Returns
// memory from the builder's allocator; free it with
// `filter_groups_feature_index_destroy`.
@(private = "file", require_results)
filter_groups_feature_index_builder_finish :: proc(
	self: Feature_Index_Builder,
	len_: int,
) -> Filter_Groups_Feature_Index {
	total := len(self.null) + len(self.bools[0]) + len(self.bools[1])
	for _, list in self.numbers {
		total += len(list)
	}
	for _, list in self.strings {
		total += len(list)
	}
	pack :: proc(indices: ^[dynamic]u32, v: [dynamic]u32) -> support.Range(int) {
		start := len(indices)
		append(indices, ..v[:])
		delete(v)
		return {start, len(indices)}
	}
	indices := make([dynamic]u32, 0, total, self.allocator)
	null := pack(&indices, self.null)
	bools := [2]support.Range(int){pack(&indices, self.bools[0]), pack(&indices, self.bools[1])}
	numbers := make(map[u64]support.Range(int), map_slots(len(self.numbers)), self.allocator)
	for k, v in self.numbers {
		numbers[k] = pack(&indices, v)
	}
	delete(self.numbers)
	strings_ := make(map[string]support.Range(int), map_slots(len(self.strings)), self.allocator)
	for k, v in self.strings {
		strings_[k] = pack(&indices, v)
	}
	delete(self.strings)
	return {
		null = null,
		bools = bools,
		numbers = numbers,
		strings = strings_,
		indices = support.shared_slice_from_dynamic(indices, nil, self.allocator),
		len = len_,
		allocator = self.allocator,
	}
}

@(private = "file", require_results)
is_indexable_literal :: proc(value: ^mln_style.Expression_Value) -> bool {
	#partial switch v in value {
	case mln_style.Expression_Value_Null, bool, string:
		return true
	case f64:
		return !math.is_nan(v)
	case:
		return false
	}
}

// The inputs apart from the feature that an operand is evaluated with:
// layouts evaluate with different ones (only symbols pass font faces), so
// an index serves only evaluations with the same ones. The global state,
// font faces and available images are compared by address, so a
// `Filter_Groups` serves only evaluations whose inputs outlive it.
//
// Free it with `inputs_destroy`.
@(private = "file")
Inputs :: struct {
	zoom:             Maybe(f64),
	canonical:        Maybe(Inputs_Canonical),
	world:            Maybe(mln_style.World_Mapping), // Owned.
	global_state:     Maybe(uintptr),
	font_faces:       Maybe(uintptr),
	available_images: Maybe(uintptr),
}

// A canonical tile's zoom, column and row.
@(private = "file")
Inputs_Canonical :: struct {
	z: u8,
	x: u32,
	y: u32,
}

@(private = "file")
inputs_destroy :: proc(self: ^Inputs) {
	if world, ok := &self.world.?; ok {
		mln_style.world_mapping_destroy(world)
	}
	self^ = {}
}

@(private = "file", require_results)
inputs_equal :: proc(a, b: ^Inputs) -> bool {
	a_world, a_has_world := a.world.?
	b_world, b_has_world := b.world.?
	return(
		a.zoom == b.zoom &&
		a.canonical == b.canonical &&
		a_has_world == b_has_world &&
		(!a_has_world || mln_style.world_mapping_equal(a_world, b_world)) &&
		a.global_state == b.global_state &&
		a.font_faces == b.font_faces &&
		a.available_images == b.available_images \
	)
}

// Free it with `inputs_destroy`.
@(private = "file", require_results)
inputs_of :: proc(context_: ^mln_style.Evaluation_Context) -> Inputs {
	inputs := Inputs {
		zoom = context_.zoom,
	}
	if context_.canonical != nil {
		inputs.canonical = Inputs_Canonical{context_.canonical.z, context_.canonical.x, context_.canonical.y}
	}
	if context_.world != nil {
		inputs.world = mln_style.world_mapping_clone(context_.world)
	}
	if context_.global_state != nil {
		inputs.global_state = uintptr(context_.global_state)
	}
	if context_.font_faces.vtable != nil {
		inputs.font_faces = uintptr(context_.font_faces.data)
	}
	if context_.available_images != nil {
		inputs.available_images = uintptr(context_.available_images)
	}
	return inputs
}

// The features of a source layer by the value an operand gives each. Free it
// with `index_destroy`.
@(private = "file")
Index :: struct {
	layer:        string, // Owned.
	inputs:       Inputs, // Owned.
	operand:      ^mln_style.Shared_Expr, // Strong.
	operand_hash: u64,
	// nil when the layer can't be indexed: a feature was malformed.
	features:     Maybe(Filter_Groups_Feature_Index), // Owned.
}

// The layer's name came from `allocator`.
@(private = "file")
index_destroy :: proc(self: ^Index, allocator := context.allocator) {
	delete(self.layer, allocator)
	inputs_destroy(&self.inputs)
	support.arc_release(self.operand)
	if features, ok := &self.features.?; ok {
		filter_groups_feature_index_destroy(features)
	}
	self^ = {}
}

// A tile's feature groups (`tile_layer_group_features`) and
// equality indexes, made on first use and shared by the filters over the
// same source layer that read the same keys or compare the same operand.
//
// Make one with `filter_groups_default`; free it with `filter_groups_destroy`.
@(private)
Filter_Groups :: struct {
	// Per source layer and set of keys: its groups, or none when the layer
	// gave none.
	sets:         [dynamic]Filter_Groups_Set, // Owned.
	indexes:      [dynamic]Index, // Owned.
	// Union of filter property keys planned per source layer, so an MVT
	// layer extracts all needed columns in one scan instead of once per
	// distinct key subset.
	planned_keys: map[string][dynamic]string, // Owned, with its keys and lists.
	// Extracted MVT geometry types and value-table codes per source layer;
	// nil marks a layer with a malformed feature.
	mvt_codes:    map[string]Maybe(Mvt_Key_Codes), // Owned, with its keys and codes.
	allocator:    runtime.Allocator,
}

// A source layer, a set of keys and the layer's groups by them.
@(private)
Filter_Groups_Set :: struct {
	source_layer: string, // Owned.
	keys:         []string, // Owned, with its strings.
	groups:       Maybe(Feature_Groups), // Owned.
}

// Nothing grouped or planned. Returns memory from `allocator`; free it with
// `filter_groups_destroy`.
@(private, require_results)
filter_groups_default :: proc(allocator := context.allocator) -> Filter_Groups {
	return {
		sets = make([dynamic]Filter_Groups_Set, allocator),
		indexes = make([dynamic]Index, allocator),
		planned_keys = make(map[string][dynamic]string, allocator),
		mvt_codes = make(map[string]Maybe(Mvt_Key_Codes), allocator),
		allocator = allocator,
	}
}

@(private)
filter_groups_destroy :: proc(self: ^Filter_Groups) {
	for &set in self.sets {
		delete(set.source_layer, self.allocator)
		for key in set.keys {
			delete(key, self.allocator)
		}
		delete(set.keys, self.allocator)
		if groups, ok := &set.groups.?; ok {
			feature_groups_destroy(groups)
		}
	}
	delete(self.sets)
	support.destroy_list(&self.indexes, index_destroy, self.allocator)
	planned_keys_destroy(&self.planned_keys, self.allocator)
	for name, &codes in self.mvt_codes {
		delete(name, self.allocator)
		if extracted, ok := &codes.?; ok {
			mvt_key_codes_destroy(extracted)
		}
	}
	delete(self.mvt_codes)
	self^ = {}
}

// Frees the source layers and their keys, which came from `allocator`, and
// leaves an empty map.
@(private)
planned_keys_destroy :: proc(self: ^map[string][dynamic]string, allocator := context.allocator) {
	for name, keys in self {
		delete(name, allocator)
		for key in keys {
			delete(key, allocator)
		}
		delete(keys)
	}
	delete(self^)
	self^ = nil
}

// Creates a `Filter_Groups` pre-seeded with the union of property keys
// each source layer's filters read, so MVT layers scan features once. Takes
// ownership of `planned_keys`, whose keys and lists must come from `allocator`.
// Free it with `filter_groups_destroy`.
@(private, require_results)
filter_groups_with_planned_keys :: proc(
	planned_keys: map[string][dynamic]string,
	allocator := context.allocator,
) -> Filter_Groups {
	groups := filter_groups_default(allocator)
	delete(groups.planned_keys)
	groups.planned_keys = planned_keys
	return groups
}

// Ensures `mvt_codes` for `name` has extracted `keys` (plus any planned
// keys on first scan of `name`). Returns nil if a feature is malformed.
// Borrowed: valid until `self` changes.
@(private = "file")
filter_groups_mvt_codes_for :: proc(
	self: ^Filter_Groups,
	name: string,
	mvt: ^Mvt_Layer,
	keys: []string,
) -> ^Mvt_Key_Codes {
	if name not_in self.mvt_codes {
		extracted := Mvt_Key_Codes {
			columns   = make(map[string]Maybe([]Value_Code), self.allocator),
			allocator = self.allocator,
		}
		planned_name, planned := delete_key(&self.planned_keys, name)
		delete(planned_name, self.allocator)
		ok: bool
		if len(planned) == 0 {
			ok = mvt_layer_extract_key_codes(mvt, keys, &extracted)
		} else {
			for key in keys {
				if !slice.contains(planned[:], key) {
					append(&planned, strings.clone(key, self.allocator))
				}
			}
			ok = mvt_layer_extract_key_codes(mvt, planned[:], &extracted)
		}
		for key in planned {
			delete(key, self.allocator)
		}
		delete(planned)
		codes: Maybe(Mvt_Key_Codes)
		if ok {
			codes = extracted
		} else {
			mvt_key_codes_destroy(&extracted)
		}
		self.mvt_codes[strings.clone(name, self.allocator)] = codes
	} else {
		slot := &self.mvt_codes[name]
		if existing, ok := &slot.?; ok && !mvt_layer_extract_key_codes(mvt, keys, existing) {
			mvt_key_codes_destroy(existing)
			slot^ = nil
		}
	}
	slot := &self.mvt_codes[name]
	codes, _ := &slot.?
	return codes
}

// Whether `passes` holds for the feature at `index` of `layer`; not ok for a
// malformed feature. Frees the temp memory that the evaluation takes, as a layer
// can have many groups.
@(private = "file")
feature_passes :: proc(
	layer: ^Tile_Layer,
	index: int,
	passes: proc(feature: ^mln_style.Geometry_Tile_Feature, data: rawptr) -> bool,
	data: rawptr,
	allocator: runtime.Allocator,
) -> (
	passed: bool,
	ok: bool,
) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	feature, err := tile_layer_feature(layer, index, allocator)
	if err != nil {
		return false, false
	}
	defer tile_data_feature_destroy(&feature)
	return passes(&feature.geometry_tile_feature, data), true
}

// Which features of `layer`, the source layer `name`, `filter` selects,
// with `passes` evaluating it for one feature and `context_` the inputs it
// evaluates with, apart from the feature.
//
// A filter `["==", operand, literal]` evaluates its operand once per
// feature, for every filter of the layer that compares that operand. A
// filter that reads only property keys and the geometry type evaluates
// once per group. Not ok if the filter must evaluate each feature: it
// is neither, the layer has no groups, or a feature it evaluated was
// malformed.
//
// What `context_` points at must outlive `self` at its address (`Inputs`).
// Returns memory from `allocator`; free it with `selected_destroy`.
@(private, require_results)
filter_groups_select :: proc(
	self: ^Filter_Groups,
	name: string,
	layer: ^Tile_Layer,
	filter: ^mln_style.Filter,
	context_: ^mln_style.Evaluation_Context,
	passes: proc(feature: ^mln_style.Geometry_Tile_Feature, data: ^$D) -> bool,
	data: ^D,
	allocator := context.allocator,
) -> (
	selected: Selected,
	ok: bool,
) {
	return filter_groups_select_rawptr(
		self,
		name,
		layer,
		filter,
		context_,
		(proc(feature: ^mln_style.Geometry_Tile_Feature, data: rawptr) -> bool)(passes),
		data,
		allocator,
	)
}

@(private = "file", require_results)
filter_groups_select_rawptr :: proc(
	self: ^Filter_Groups,
	name: string,
	layer: ^Tile_Layer,
	filter: ^mln_style.Filter,
	context_: ^mln_style.Evaluation_Context,
	passes: proc(feature: ^mln_style.Geometry_Tile_Feature, data: rawptr) -> bool,
	data: rawptr,
	allocator := context.allocator,
) -> (
	selected: Selected,
	ok: bool,
) {
	if tile_layer_is_transformed(layer) {
		return {}, false
	}
	if equality, is_equality := mln_style.filter_equality(filter); is_equality {
		// A literal that no value equals (NaN) is left to the filter.
		if !is_indexable_literal(equality.value) {
			return {}, false
		}
		inputs := inputs_of(context_)
		at := len(self.indexes)
		for &index, i in self.indexes {
			if index.layer == name &&
			   inputs_equal(&index.inputs, &inputs) &&
			   index.operand_hash == equality.operand_hash &&
			   mln_style.expr_equal(&index.operand.expr, equality.operand) {
				at = i
				break
			}
		}
		if at < len(self.indexes) {
			inputs_destroy(&inputs)
		} else {
			features := filter_groups_build_index(self, name, layer, equality.operand, context_)
			append(
				&self.indexes,
				Index {
					layer = strings.clone(name, self.allocator),
					inputs = inputs,
					operand = mln_style.shared_expr_create(equality.operand^, self.allocator),
					operand_hash = equality.operand_hash,
					features = features,
				},
			)
		}
		features := (&self.indexes[at].features.?) or_return
		return filter_groups_feature_index_select(features, equality.value)
	}

	keys := mln_style.filter_property_keys(filter) or_return
	at := len(self.sets)
	for set, i in self.sets {
		if set.source_layer == name && slice.equal(set.keys, keys) {
			at = i
			break
		}
	}
	if at == len(self.sets) {
		grouped: Maybe(Feature_Groups)
		cached := false
		when FEATURE_MVT {
			mvt: ^Tile_Layer_Mvt
			mvt, cached = &layer.(Tile_Layer_Mvt)
			cached &&= name in self.planned_keys || name in self.mvt_codes
			if cached {
				if codes := filter_groups_mvt_codes_for(self, name, &mvt.layer, keys); codes != nil {
					count := mvt_layer_len(&mvt.layer)
					if groups, has_groups := group_from_mvt_codes(codes, keys, count, self.allocator); has_groups {
						grouped = groups
					}
				}
			}
		}
		if !cached {
			if groups, has_groups := tile_layer_group_features(layer, keys, self.allocator); has_groups {
				grouped = groups
			}
		}
		set_keys := make([]string, len(keys), self.allocator)
		for key, i in keys {
			set_keys[i] = strings.clone(key, self.allocator)
		}
		append(&self.sets, Filter_Groups_Set{strings.clone(name, self.allocator), set_keys, grouped})
	}
	groups := (&self.sets[at].groups.?) or_return
	if len(groups.first) <= 64 {
		passing_mask: u64
		passing_features := 0
		for first, g in groups.first {
			if feature_passes(layer, first, passes, data, allocator) or_return {
				passing_mask |= u64(1) << uint(g)
				passing_features += int(groups.offsets[g + 1] - groups.offsets[g])
			}
		}
		if passing_features == 0 {
			return Selected_Empty{}, true
		}
		if passing_features == groups.len {
			return Selected_All{}, true
		}
		if intrinsics.count_ones(passing_mask) == 1 {
			g := int(intrinsics.count_trailing_zeros(passing_mask))
			range := support.Range(int){int(groups.offsets[g]), int(groups.offsets[g + 1])}
			return Selected_Slice{support.arc_clone(groups.members), range}, true
		}
		bits := make([dynamic]u64, support.div_ceil(groups.len, 64), allocator)
		for passing_mask != 0 {
			g := int(intrinsics.count_trailing_zeros(passing_mask))
			passing_mask &= passing_mask - 1
			for idx in groups.members.items[groups.offsets[g]:groups.offsets[g + 1]] {
				bits[idx / 64] |= u64(1) << (idx % 64)
			}
		}
		return bits, true
	}
	passing_groups := make([dynamic]int, allocator)
	defer delete(passing_groups)
	passing_features := 0
	for first, g in groups.first {
		if feature_passes(layer, first, passes, data, allocator) or_return {
			append(&passing_groups, g)
			passing_features += int(groups.offsets[g + 1] - groups.offsets[g])
		}
	}
	if passing_features == 0 {
		return Selected_Empty{}, true
	}
	if passing_features == groups.len {
		return Selected_All{}, true
	}
	if len(passing_groups) == 1 {
		g := passing_groups[0]
		range := support.Range(int){int(groups.offsets[g]), int(groups.offsets[g + 1])}
		return Selected_Slice{support.arc_clone(groups.members), range}, true
	}
	bits := make([dynamic]u64, support.div_ceil(groups.len, 64), allocator)
	for g in passing_groups {
		for idx in groups.members.items[groups.offsets[g]:groups.offsets[g + 1]] {
			bits[idx / 64] |= u64(1) << (idx % 64)
		}
	}
	return bits, true
}

// The index of `layer`, the source layer `name`, by the value of `operand`; nil
// if a feature is malformed. Its memory comes from the groups' allocator; free
// it with `filter_groups_feature_index_destroy`.
@(private = "file", require_results)
filter_groups_build_index :: proc(
	self: ^Filter_Groups,
	name: string,
	layer: ^Tile_Layer,
	operand: ^mln_style.Expr,
	context_: ^mln_style.Evaluation_Context,
) -> Maybe(Filter_Groups_Feature_Index) {
	if prop, is_get := mln_style.expr_as_property_get(operand); is_get {
		when FEATURE_MVT {
			if mvt, is_mvt := &layer.(Tile_Layer_Mvt);
			   is_mvt && (name in self.planned_keys || name in self.mvt_codes) {
				key_slice := [1]string{prop}
				codes := filter_groups_mvt_codes_for(self, name, &mvt.layer, key_slice[:])
				if codes == nil {
					return nil
				}
				builder := feature_index_builder_default(self.allocator)
				count := mvt_layer_len(&mvt.layer)
				if column, has_column := codes.columns[prop].?; has_column {
					for code, i in column {
						value: Maybe(mln_style.Value_Ref)
						if index, present := value_code_get(code); present {
							if v, ok := mvt_layer_value_at(&mvt.layer, index); ok {
								value = v
							}
						}
						feature_index_builder_push_ref(&builder, value, u32(i))
					}
				} else {
					reserve(&builder.null, count)
					for i in 0 ..< u32(count) {
						append(&builder.null, i)
					}
				}
				return filter_groups_feature_index_builder_finish(builder, count)
			}
		}
		builder := feature_index_builder_default(self.allocator)
		for i in 0 ..< tile_layer_len(layer) {
			// The builder's memory is its own allocator's, never the loop's temp memory.
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(self.allocator == context.temp_allocator)
			feature, err := tile_layer_feature(layer, i, self.allocator)
			if err != nil {
				feature_index_builder_destroy(&builder)
				return nil
			}
			defer tile_data_feature_destroy(&feature)
			value: Maybe(mln_style.Value_Ref)
			if v, ok := mln_style.geometry_tile_feature_value_ref(&feature.geometry_tile_feature, prop); ok {
				value = v
			}
			feature_index_builder_push_ref(&builder, value, u32(i))
		}
		return filter_groups_feature_index_builder_finish(builder, tile_layer_len(layer))
	}

	builder := feature_index_builder_default(self.allocator)
	for i in 0 ..< tile_layer_len(layer) {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(self.allocator == context.temp_allocator)
		feature, err := tile_layer_feature(layer, i, self.allocator)
		if err != nil {
			feature_index_builder_destroy(&builder)
			return nil
		}
		defer tile_data_feature_destroy(&feature)
		feature_context := context_^
		feature_context.feature = &feature.geometry_tile_feature
		if value, evaluation_err := mln_style.expr_evaluate(operand, &feature_context, self.allocator);
		   evaluation_err == nil {
			feature_index_builder_push_value(&builder, value, u32(i))
		}
	}
	return filter_groups_feature_index_builder_finish(builder, tile_layer_len(layer))
}
