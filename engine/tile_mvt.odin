package mln_engine

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:sync"
import mln_style "mln:style"
import "mln:support"
import fast_mvt "mln:third_party/fast_mvt"
import mln_wire "mln:wire"

// Tiles are read with fast_mvt's lazy reader: a layer is decoded when it is
// asked for (once per `Mvt_Layers`) and a feature when it is read, and tags
// and geometry are read from the tile's bytes.
//
// Errors: a tile whose layers can't be found, or a layer that fast_mvt can't
// decode, fails `mvt_tile_layer`; a feature it can't decode (including
// malformed packed tags or geometry varints) or whose tags are malformed fails
// `mvt_layer_feature`, so reading a value afterwards can't fail; a malformed
// geometry command stream fails `mvt_feature_geometry`.

// The MVT geometry types, as fast_mvt reads a feature's type.
@(private = "file")
Mvt_Geometry_Type :: enum i32 {
	Point       = 1,
	Line_String = 2,
	Polygon     = 3,
}

@(private = "file", require_results)
mvt_geometry_type_from_i32 :: proc(value: i32) -> (type: Mvt_Geometry_Type, ok: bool) {
	switch value {
	case 1:
		return .Point, true
	case 2:
		return .Line_String, true
	case 3:
		return .Polygon, true
	}
	return
}

// A layer of the tile: its name and its message, as ranges of the tile's
// bytes.
@(private = "file")
Layer_Entry :: struct {
	name: support.Range(int),
	data: support.Range(int),
}

// Mapbox Vector Tile data, counted: its references share the bytes and the
// layers found in them. Lives only behind its refcount. Crosses threads.
Mvt_Tile :: struct {
	using arc:          support.Arc,
	bytes:              ^mln_wire.Shared_Bytes, // Strong.
	promote_id:         ^mln_style.Shared_Promote_Id, // Strong. May be nil.
	mutex:              sync.Mutex,
	// The tile's layers in tile order, found on the first lookup, and nil until
	// then. Once set, they never change, so a slice of them that was taken
	// under the lock is read without it.
	layers:             Maybe([dynamic]Layer_Entry), // Owned; guarded by mutex.
	contents_allocator: runtime.Allocator,
}

// Releases the bytes and the promoted id and frees the layers, in that order.
@(private = "file")
mvt_tile_destroy :: proc(self: ^Mvt_Tile) {
	support.arc_release(self.bytes)
	support.arc_release(self.promote_id)
	if layers, ok := self.layers.?; ok {
		delete(layers)
	}
}

// Takes ownership of the reference `bytes_`. Returns memory from `allocator`;
// free it with `support.arc_release`.
@(require_results)
mvt_tile_create :: proc(bytes_: ^mln_wire.Shared_Bytes, allocator := context.allocator) -> ^Mvt_Tile {
	return mvt_tile_with_promote_id(bytes_, nil, allocator)
}

// Tile data whose features take their ids from the properties that `promote_id`
// names, or, for nil, keep the tile's own. Takes ownership of the references
// `bytes_` and `promote_id`. Returns memory from `allocator`; free it with
// `support.arc_release`.
@(require_results)
mvt_tile_with_promote_id :: proc(
	bytes_: ^mln_wire.Shared_Bytes,
	promote_id: ^mln_style.Shared_Promote_Id,
	allocator := context.allocator,
) -> ^Mvt_Tile {
	return support.arc_create(
		Mvt_Tile{bytes = bytes_, promote_id = promote_id, contents_allocator = allocator},
		mvt_tile_destroy,
		allocator,
	)
}

// The tile's layers. Only a successful search is kept: a tile that
// fails is searched again next time. Borrowed: valid while the tile lives.
@(private = "file")
mvt_tile_layers :: proc(self: ^Mvt_Tile) -> (layers: []Layer_Entry, err: Tile_Error) {
	{
		sync.guard(&self.mutex)
		if found, ok := self.layers.?; ok {
			return found[:], nil
		}
	}
	bytes_ := self.bytes.bytes[:]
	range :: proc(slice_: []u8, bytes_: []u8) -> support.Range(int) {
		start := int(uintptr(raw_data(slice_)) - uintptr(raw_data(bytes_)))
		return {start, start + len(slice_)}
	}
	reader, reader_err := fast_mvt.mvt_lazy_reader_make(bytes_, self.contents_allocator)
	defer fast_mvt.mvt_lazy_reader_destroy(&reader)
	reader_err or_return
	entries := reader.layers[:]
	found := make([dynamic]Layer_Entry, 0, len(entries), self.contents_allocator)
	for layer in entries {
		append(&found, Layer_Entry{name = range(transmute([]u8)layer.name, bytes_), data = range(layer.data, bytes_)})
	}
	sync.guard(&self.mutex)
	if first, ok := self.layers.?; ok {
		// Another thread found them first.
		delete(found)
		return first[:], nil
	}
	self.layers = found
	return found[:], nil
}

// The first layer named `name`: its place among `mvt_tile_layers` and its
// message, borrowed from the tile's bytes. `ok` is false for no such layer.
@(private = "file")
mvt_tile_find :: proc(self: ^Mvt_Tile, name: string) -> (index: int, data: []u8, ok: bool, err: Tile_Error) {
	bytes_ := self.bytes.bytes[:]
	layers := mvt_tile_layers(self) or_return
	for entry, i in layers {
		if string(bytes_[entry.name.start:entry.name.end]) == name {
			return i, bytes_[entry.data.start:entry.data.end], true, nil
		}
	}
	return 0, nil, false, nil
}

// The first layer named `name`, decoded; `ok` is false if there is none. The
// layer borrows the tile. What it owns comes from `allocator`; free it with
// `mvt_layer_destroy`.
@(private)
mvt_tile_layer :: proc(
	self: ^Mvt_Tile,
	name: string,
	allocator := context.allocator,
) -> (
	layer: Mvt_Layer,
	ok: bool,
	err: Tile_Error,
) {
	_, data, found := mvt_tile_find(self, name) or_return
	if !found {
		return {}, false, nil
	}
	decoded := fast_mvt.mvt_lazy_layer_decode(data, allocator) or_return
	return {layer = Decoded_Owned(decoded)}, true, nil
}

// Whether the tile has a layer named `name`, found without decoding it.
@(private)
mvt_tile_has_layer :: proc(self: ^Mvt_Tile, name: string) -> (has: bool, err: Tile_Error) {
	_, _, found := mvt_tile_find(self, name) or_return
	return found, nil
}

when ODIN_TEST {
	// The names of the tile's layers, each once, in byte order. Returns memory
	// from `allocator`, the names too.
	@(private)
	mvt_tile_layer_names :: proc(
		self: ^Mvt_Tile,
		allocator := context.allocator,
	) -> (
		names: []string,
		err: Tile_Error,
	) {
		bytes_ := self.bytes.bytes[:]
		layers := mvt_tile_layers(self) or_return
		// The names sorted, each once.
		sorted := make([dynamic]string, 0, len(layers), context.temp_allocator)
		for entry in layers {
			append(&sorted, string(bytes_[entry.name.start:entry.name.end]))
		}
		slice.sort(sorted[:])
		distinct_names := make([dynamic]string, allocator)
		for name, i in sorted {
			if i == 0 || name != sorted[i - 1] {
				append(&distinct_names, strings.clone(support.string_from_utf8_lossy(transmute([]u8)name), allocator))
			}
		}
		return distinct_names[:], nil
	}
}

// The layers of an `Mvt_Tile`, each decoded on its first lookup and kept
// for the next. Borrows the tile; free it with `mvt_layers_destroy`. One
// thread uses it at a time.
@(private)
Mvt_Layers :: struct {
	tile:      ^Mvt_Tile, // Borrowed: valid until the pass over the tile ends.
	// By place among the tile's layers. nil: not decoded yet.
	decoded:   []Maybe(fast_mvt.Mvt_Lazy_Layer), // Owned.
	allocator: runtime.Allocator,
}

// Returns memory from `allocator`; free it with `mvt_layers_destroy`.
@(private, require_results)
mvt_layers_make :: proc(tile: ^Mvt_Tile, allocator := context.allocator) -> Mvt_Layers {
	// A tile whose layers can't be found keeps none: `mvt_layers_layer` fails.
	count := 0
	if layers, err := mvt_tile_layers(tile); err == nil {
		count = len(layers)
	}
	return {tile = tile, decoded = make([]Maybe(fast_mvt.Mvt_Lazy_Layer), count, allocator), allocator = allocator}
}

// Frees the decoded layers.
@(private)
mvt_layers_destroy :: proc(self: ^Mvt_Layers) {
	for &cell in self.decoded {
		if layer, ok := &cell.?; ok {
			fast_mvt.mvt_lazy_layer_destroy(layer)
		}
	}
	delete(self.decoded, self.allocator)
	self^ = {}
}

// `mvt_tile_layer`, decoded once. The layer borrows `self`, which keeps it.
@(private)
mvt_layers_layer :: proc(self: ^Mvt_Layers, name: string) -> (layer: Mvt_Layer, ok: bool, err: Tile_Error) {
	index, data, found := mvt_tile_find(self.tile, name) or_return
	if !found {
		return {}, false, nil
	}
	// `mvt_tile_find` succeeded, so the tile's layers, which sized `decoded`,
	// were found.
	cell := &self.decoded[index]
	if cell^ == nil {
		cell^ = fast_mvt.mvt_lazy_layer_decode(data, self.allocator) or_return
	}
	kept, _ := &cell.?
	return {layer = Decoded_Kept(kept)}, true, nil
}

// A layer of an `Mvt_Tile`, decoded.
//
// Its features point into it: it must not move while one lives. Free it with
// `mvt_layer_destroy`.
Mvt_Layer :: struct {
	layer: Decoded, // Owned.
}

// Frees a decoded layer of its own.
mvt_layer_destroy :: proc(self: ^Mvt_Layer) {
	if owned, ok := &self.layer.(Decoded_Owned); ok {
		fast_mvt.mvt_lazy_layer_destroy((^fast_mvt.Mvt_Lazy_Layer)(owned))
	}
	self.layer = Decoded_Owned{}
}

// A decoded layer, its own or one that `Mvt_Layers` keeps.
@(private = "file")
Decoded :: union #no_nil {
	Decoded_Owned,
	Decoded_Kept,
}

@(private = "file")
Decoded_Owned :: distinct fast_mvt.Mvt_Lazy_Layer

@(private = "file")
Decoded_Kept :: distinct ^fast_mvt.Mvt_Lazy_Layer // Borrowed: valid while the `Mvt_Layers` lives.

// The layer, whoever owns it. Borrowed: valid while `self` stays in place.
@(private, require_results)
decoded_layer :: proc(self: ^Decoded) -> ^fast_mvt.Mvt_Lazy_Layer {
	switch &v in self {
	case Decoded_Owned:
		return (^fast_mvt.Mvt_Lazy_Layer)(&v)
	case Decoded_Kept:
		return (^fast_mvt.Mvt_Lazy_Layer)(v)
	}
	return nil
}

// Extracted per-feature geometry type and MVT value-table indices for a
// subset of property keys in one MVT layer, shared across all filters on
// that source layer so features are scanned once rather than per key subset.
//
// An empty one is a literal with `columns =
// make(map[string]Maybe([]Value_Code), allocator)` and `allocator`. Free it
// with `mvt_key_codes_destroy`.
@(private)
Mvt_Key_Codes :: struct {
	// Raw MVT geometry type value per feature (`0` when absent).
	geom_types: []u8, // Owned.
	// For each extracted key: the codes when the key exists in the
	// layer's key table (each entry is the first tag's value-table index),
	// or nil when the layer does not contain the key at all.
	columns:    map[string]Maybe([]Value_Code), // Owned, its keys and codes too.
	allocator:  runtime.Allocator,
}

// Frees the geometry types and the columns, in that order.
@(private)
mvt_key_codes_destroy :: proc(self: ^Mvt_Key_Codes) {
	delete(self.geom_types, self.allocator)
	for key, column in self.columns {
		delete(key, self.allocator)
		if codes, ok := column.?; ok {
			delete(codes, self.allocator)
		}
	}
	delete(self.columns)
	self^ = {}
}

// A feature's value-table index for one key: the index of the first tag
// with that key, or `VALUE_CODE_ABSENT` for a feature without one.
@(private)
Value_Code :: distinct u32

@(private)
VALUE_CODE_ABSENT :: Value_Code(max(u32))

// The value-table index; not ok for `VALUE_CODE_ABSENT`.
@(private, require_results)
value_code_get :: proc(self: Value_Code) -> (index: u32, ok: bool) {
	return u32(self), self != VALUE_CODE_ABSENT
}

// Borrowed: valid while the tile lives.
@(private, require_results)
mvt_layer_name :: proc(self: ^Mvt_Layer) -> string {
	return decoded_layer(&self.layer).name
}

@(private, require_results)
mvt_layer_extent :: proc(self: ^Mvt_Layer) -> u32 {
	return fast_mvt.mvt_lazy_layer_extent(decoded_layer(&self.layer))
}

@(private, require_results)
mvt_layer_len :: proc(self: ^Mvt_Layer) -> int {
	return fast_mvt.mvt_lazy_layer_feature_count(decoded_layer(&self.layer))
}

// The decoded value-table entry at `index`; not ok for out-of-range or
// null. Borrows the tile.
@(private)
mvt_layer_value_at :: proc(self: ^Mvt_Layer, index: u32) -> (value: mln_style.Value_Ref, ok: bool) {
	values := decoded_layer(&self.layer).values[:]
	if u64(index) >= u64(len(values)) {
		return {}, false
	}
	value = to_value_ref(values[index])
	if _, is_null := value.(mln_style.Value_Ref_Null); is_null {
		return {}, false
	}
	return value, true
}

// The feature at `i`, with its tags checked. Fails with
// `Tile_Error_Out_Of_Range` past the end, and with fast_mvt's error for
// a feature it can't decode or a malformed tag.
//
// The feature borrows the layer. What it owns comes from `allocator`; free it
// with `mvt_feature_destroy`.
@(private)
mvt_layer_feature :: proc(
	self: ^Mvt_Layer,
	i: int,
	allocator := context.allocator,
) -> (
	feature: Mvt_Feature,
	err: Tile_Error,
) {
	layer := decoded_layer(&self.layer)
	decoded, decoded_err, found := fast_mvt.mvt_lazy_layer_feature(layer, i, allocator)
	if !found {
		return {}, tile_error_out_of_range(i, fast_mvt.mvt_lazy_layer_feature_count(layer))
	}
	decoded_err or_return
	properties := fast_mvt.mvt_lazy_feature_properties(&decoded)
	for _, _, property_err in fast_mvt.mvt_property_iter_next(&properties) {
		if property_err != nil {
			fast_mvt.mvt_lazy_feature_destroy(&decoded)
			return {}, property_err
		}
	}
	return {layer = layer, feature = decoded}, nil
}

// Extracts raw geometry types and value-table indices for every key in
// `keys` not yet present in `target`, scanning the layer's features at
// most once. Returns `false` if any feature or tag is malformed. What it adds
// comes from `target`'s allocator, its copies of `keys` too.
@(private, require_results)
mvt_layer_extract_key_codes :: proc(self: ^Mvt_Layer, keys: []string, target: ^Mvt_Key_Codes) -> (ok: bool) {
	// Sets the codes of `key` and frees those it replaces. Takes ownership of
	// `codes`.
	insert :: proc(target: ^Mvt_Key_Codes, key: string, codes: Maybe([]Value_Code)) {
		if column, found := &target.columns[key]; found {
			if previous, ok := column.?; ok {
				delete(previous, target.allocator)
			}
			column^ = codes
			return
		}
		target.columns[strings.clone(key, target.allocator)] = codes
	}

	layer := decoded_layer(&self.layer)
	allocator := target.allocator
	count := fast_mvt.mvt_lazy_layer_feature_count(layer)
	need_geom := len(target.geom_types) == 0 && count > 0
	// Borrowed from `keys`.
	missing_present := make([dynamic]string, allocator)
	defer delete(missing_present)
	layer_keys := layer.keys[:]
	for key in keys {
		if key in target.columns {
			continue
		}
		if slice.contains(layer_keys, key) {
			append(&missing_present, key)
		} else {
			insert(target, key, nil)
		}
	}
	if !need_geom && len(missing_present) == 0 {
		return true
	}
	value_count := len(layer.values)
	slots := key_slots(layer_keys, missing_present[:], allocator)
	defer delete(slots, allocator)
	geom_types := make([]u8, count if need_geom else 0, allocator)
	cols := make([][]Value_Code, len(missing_present), allocator)
	for &col in cols {
		col = make([]Value_Code, count, allocator)
		slice.fill(col, VALUE_CODE_ABSENT)
	}
	defer {
		if !ok {
			delete(geom_types, allocator)
			for col in cols {
				delete(col, allocator)
			}
		}
		delete(cols, allocator)
	}
	features := fast_mvt.mvt_lazy_layer_features(layer, allocator)
	for i := 0; true; i += 1 {
		feature, feature_err, more := fast_mvt.mvt_lazy_layer_features_next(&features)
		if !more {
			break
		}
		defer fast_mvt.mvt_lazy_feature_destroy(&feature)
		if feature_err != nil {
			return false
		}
		if need_geom {
			// 0 to 3: an unknown type reads as none.
			geom_types[i] = u8(fast_mvt.mvt_lazy_feature_geom_type_value(&feature) or_else 0)
		}
		tags := fast_mvt.mvt_lazy_feature_tags(&feature)
		for key in fast_mvt.packed_u32_next(&tags) {
			value := fast_mvt.packed_u32_next(&tags) or_return
			if u64(key) >= u64(len(slots)) || u64(value) >= u64(value_count) {
				return false
			}
			if slot, wanted := slots[key].?; wanted && cols[slot][i] == VALUE_CODE_ABSENT {
				cols[slot][i] = Value_Code(value)
			}
		}
	}
	if need_geom {
		delete(target.geom_types, allocator)
		target.geom_types = geom_types
	}
	for key, i in missing_present {
		insert(target, key, cols[i])
	}
	return true
}

// For each of the layer's keys, its place among `keys`; nil for one that isn't.
// Returns memory from `allocator`.
@(private = "file", require_results)
key_slots :: proc(layer_keys: []string, keys: []string, allocator := context.allocator) -> []Maybe(int) {
	slots := make([]Maybe(int), len(layer_keys), allocator)
	for key, i in layer_keys {
		if slot, found := slice.linear_search(keys, key); found {
			slots[i] = slot
		}
	}
	return slots
}

// Numbers the distinct tuples of codes in the order they come, and keeps the
// first feature of each.
@(private = "file")
Code_Groups :: struct {
	index:      map[string]u32, // Owned, its keys too: each the bytes of a tuple.
	of_feature: [dynamic]u32, // Owned.
	first:      [dynamic]int, // Owned.
	limit:      int,
	allocator:  runtime.Allocator,
}

// Groups for `count` features. Returns memory from `allocator`; free it with
// `code_groups_destroy` or `code_groups_finish`.
@(private = "file", require_results)
code_groups_make :: proc(count: int, allocator: runtime.Allocator) -> Code_Groups {
	return {
		index      = make(map[string]u32, allocator),
		of_feature = make([dynamic]u32, 0, count, allocator),
		first      = make([dynamic]int, allocator),
		// Grouping costs about as much as evaluating each feature once.
		limit      = count / 4 + 8,
		allocator  = allocator,
	}
}

@(private = "file")
code_groups_destroy :: proc(self: ^Code_Groups) {
	for key in self.index {
		delete(key, self.allocator)
	}
	delete(self.index)
	delete(self.of_feature)
	delete(self.first)
	self^ = {}
}

// Adds the next feature, whose codes are `codes`; false past the limit of
// groups.
@(private = "file", require_results)
code_groups_add :: proc(self: ^Code_Groups, codes: []u32) -> bool {
	key := string(slice.reinterpret([]u8, codes))
	group, found := self.index[key]
	if !found {
		if len(self.first) == self.limit {
			return false
		}
		group = u32(len(self.first))
		self.index[strings.clone(key, self.allocator)] = group
		// Features come one after the other, so this one's index is their count.
		append(&self.first, len(self.of_feature))
	}
	append(&self.of_feature, group)
	return true
}

// The groups of the features added. Returns memory from the groups'
// allocator; `self` is then destroyed.
@(private = "file", require_results)
code_groups_finish :: proc(self: ^Code_Groups) -> Feature_Groups {
	first := self.first
	self.first = nil
	groups := feature_groups_from_assignments(self.of_feature[:], first, self.allocator)
	code_groups_destroy(self)
	return groups
}

// Groups by geometry type and by the value-table index of each key's
// first tag, as `mvt_feature_value_ref` reads it: equal indices are equal
// values. Equal values at distinct indices only split a group. Not ok for a
// malformed feature, leaving its error to `mvt_layer_feature`. Returns memory
// from `allocator`; free it with `feature_groups_destroy`.
@(private, require_results)
mvt_layer_group_features :: proc(
	self: ^Mvt_Layer,
	keys: []string,
	allocator := context.allocator,
) -> (
	groups: Feature_Groups,
	ok: bool,
) {
	ABSENT :: u32(VALUE_CODE_ABSENT)
	layer := decoded_layer(&self.layer)
	count := fast_mvt.mvt_lazy_layer_feature_count(layer)
	value_count := len(layer.values)
	slots := key_slots(layer.keys[:], keys, allocator)
	defer delete(slots, allocator)
	building := code_groups_make(count, allocator)
	defer code_groups_destroy(&building)
	codes := make([]u32, len(keys) + 1, allocator)
	defer delete(codes, allocator)
	features := fast_mvt.mvt_lazy_layer_features(layer, allocator)
	for {
		feature, feature_err, more := fast_mvt.mvt_lazy_layer_features_next(&features)
		if !more {
			break
		}
		defer fast_mvt.mvt_lazy_feature_destroy(&feature)
		if feature_err != nil {
			return {}, false
		}
		slice.fill(codes, ABSENT)
		codes[len(keys)] = u32(fast_mvt.mvt_lazy_feature_geom_type_value(&feature) or_else 0)
		tags := fast_mvt.mvt_lazy_feature_tags(&feature)
		for key in fast_mvt.packed_u32_next(&tags) {
			value := fast_mvt.packed_u32_next(&tags) or_return
			if u64(key) >= u64(len(slots)) || u64(value) >= u64(value_count) {
				return {}, false
			}
			if slot, wanted := slots[key].?; wanted && codes[slot] == ABSENT {
				codes[slot] = value
			}
		}
		if !code_groups_add(&building, codes) {
			return {}, false
		}
	}
	return code_groups_finish(&building), true
}

// Groups features using previously extracted MVT geometry types and value
// indices (`Mvt_Key_Codes`), without re-decoding any MVT protobufs. Returns
// memory from `allocator`; free it with `feature_groups_destroy`.
@(private, require_results)
group_from_mvt_codes :: proc(
	codes: ^Mvt_Key_Codes,
	keys: []string,
	count: int,
	allocator := context.allocator,
) -> (
	groups: Feature_Groups,
	ok: bool,
) {
	active_cols := make([dynamic][]Value_Code, 0, len(keys), allocator)
	defer delete(active_cols)
	for key in keys {
		append(&active_cols, codes.columns[key].? or_continue)
	}
	building := code_groups_make(count, allocator)
	defer code_groups_destroy(&building)
	tuple := make([]u32, len(active_cols) + 1, allocator)
	defer delete(tuple, allocator)
	for i in 0 ..< count {
		// `count` is the length of the layer the codes are of.
		tuple[len(active_cols)] = u32(codes.geom_types[i])
		for col, slot in active_cols {
			tuple[slot] = u32(col[i])
		}
		if !code_groups_add(&building, tuple) {
			return {}, false
		}
	}
	return code_groups_finish(&building), true
}

// A feature of an `Mvt_Layer`, whose tags are known to be well formed. Free it
// with `mvt_feature_destroy`.
Mvt_Feature :: struct {
	layer:   ^fast_mvt.Mvt_Lazy_Layer, // Borrowed: valid while the layer stays in place.
	feature: fast_mvt.Mvt_Lazy_Feature, // Owned.
}

// Frees the decoded feature.
mvt_feature_destroy :: proc(self: ^Mvt_Feature) {
	fast_mvt.mvt_lazy_feature_destroy(&self.feature)
	self^ = {}
}

// A cursor over a feature's tags.
@(private = "file")
Mvt_Feature_Tags_Iter :: struct {
	properties: fast_mvt.Mvt_Property_Iter, // Borrowed: valid while the feature lives.
}

// The tags; `mvt_layer_feature` checked them. The cursor borrows the feature.
@(private = "file", require_results)
mvt_feature_tags :: proc(self: ^Mvt_Feature) -> Mvt_Feature_Tags_Iter {
	return {properties = fast_mvt.mvt_lazy_feature_properties(&self.feature)}
}

// The next tag's key and value, up to the first malformed one.
@(private = "file")
mvt_feature_tags_next :: #force_inline proc(
	it: ^Mvt_Feature_Tags_Iter,
) -> (
	key: string,
	value: fast_mvt.Mvt_Value_Ref,
	ok: bool,
) {
	tag_key, tag_value, err, more := fast_mvt.mvt_property_iter_next(&it.properties)
	if !more || err != nil {
		return "", {}, false
	}
	return tag_key, tag_value, true
}

@(private, require_results)
mvt_feature_feature_type :: proc(self: ^Mvt_Feature) -> mln_style.Feature_Type {
	type, ok := mvt_feature_geometry_type(self)
	if !ok {
		return .Unknown
	}
	switch type {
	case .Point:
		return .Point
	case .Line_String:
		return .Line_String
	case .Polygon:
		return .Polygon
	}
	return .Unknown
}

// The feature's geometry type; not ok for none or an unknown one.
@(private = "file", require_results)
mvt_feature_geometry_type :: proc(self: ^Mvt_Feature) -> (type: Mvt_Geometry_Type, ok: bool) {
	value := fast_mvt.mvt_lazy_feature_geom_type_value(&self.feature) or_return
	return mvt_geometry_type_from_i32(value)
}

// The feature's id: a number, which owns nothing, or `Identifier_Null`.
@(private, require_results)
mvt_feature_id :: proc(self: ^Mvt_Feature) -> mln_style.Identifier {
	if id, ok := self.feature.fields.id.?; ok {
		return id
	}
	return mln_style.Identifier_Null{}
}

// The value of the first tag whose key is `key`; not ok for none or a
// null value. Borrows the tile.
@(private)
mvt_feature_value_ref :: proc(self: ^Mvt_Feature, key: string) -> (value: mln_style.Value_Ref, ok: bool) {
	it := mvt_feature_tags(self)
	for tag_key, tag_value in mvt_feature_tags_next(&it) {
		if tag_key != key {
			continue
		}
		value = to_value_ref(tag_value)
		if _, is_null := value.(mln_style.Value_Ref_Null); is_null {
			break
		}
		return value, true
	}
	return {}, false
}

// Every property. A repeated key keeps its first value. The tags are
// sorted by key before they are copied, so that the map is built by
// appending and a repeated key is copied once. Returns memory from
// `allocator`; free it with `mln_style.sorted_map_destroy`.
@(private, require_results)
mvt_feature_properties :: proc(self: ^Mvt_Feature, allocator := context.allocator) -> mln_style.Property_Map {
	Tag :: struct {
		key:   string,
		value: fast_mvt.Mvt_Value_Ref,
	}
	it := mvt_feature_tags(self)
	tags := make([dynamic]Tag, 0, it.properties.tags.remaining / 2, context.temp_allocator)
	for key, value in mvt_feature_tags_next(&it) {
		append(&tags, Tag{key, value})
	}
	// Stable, so the first of a repeated key stays first and is kept.
	slice.sort_by(tags[:], proc(a, b: Tag) -> bool {return a.key < b.key})
	properties := mln_style.value_object_make(allocator)
	reserve(&properties.keys, len(tags))
	reserve(&properties.values, len(tags))
	for tag, i in tags {
		if i > 0 && tag.key == tags[i - 1].key {
			continue
		}
		mln_style.sorted_map_insert(
			&properties,
			strings.clone(tag.key, allocator),
			mln_style.feature_value_from_value_ref(to_value_ref(tag.value), allocator),
		)
	}
	return properties
}

// The properties of an MVT layer's features, for the tiles cut from it: one copy
// of the layer's tables, and each feature's checked key and value indices in them,
// in key order with only the first tag for each name.
//
// Make one with `mvt_tag_pool_make`, add each feature in order, and then call
// `mvt_tag_pool_finish`.
@(private)
Mvt_Tag_Pool :: struct {
	keys:               []string, // Owned; each borrowed: valid while `texts` lives.
	// Numbers, booleans and nulls, or strings borrowed from `texts`.
	values:             []mln_style.Feature_Value, // Owned.
	texts:              []u8, // Owned.
	tags:               [dynamic][2]u32, // Owned.
	// Where each feature's tags end in `tags`.
	tag_ends:           [dynamic]u32, // Owned.
	// The place of each key in the order of their names, which a repeated name
	// shares. Only until the last feature is added.
	key_ranks:          []u32, // Owned.
	contents_allocator: runtime.Allocator,
}

@(private)
mvt_tag_pool_destroy :: proc(self: ^Mvt_Tag_Pool) {
	allocator := self.contents_allocator
	delete(self.keys, allocator)
	delete(self.values, allocator)
	delete(self.texts, allocator)
	delete(self.tags)
	delete(self.tag_ends)
	delete(self.key_ranks, allocator)
	self^ = {}
}

// Copies the tables of `layer_`. Returns memory from `allocator`; free it with
// `mvt_tag_pool_destroy`.
@(private, require_results)
mvt_tag_pool_make :: proc(layer_: ^Mvt_Layer, allocator := context.allocator) -> Mvt_Tag_Pool {
	keep :: proc(rest: ^[]u8, text: string) -> string {
		kept := rest[:copy(rest^, text)]
		rest^ = rest[len(kept):]
		return string(kept)
	}
	layer := decoded_layer(&layer_.layer)
	size := 0
	for key in layer.keys {
		size += len(key)
	}
	for value in layer.values {
		size += len(value.(string) or_else "")
	}
	pool := Mvt_Tag_Pool {
		keys               = make([]string, len(layer.keys), allocator),
		values             = make([]mln_style.Feature_Value, len(layer.values), allocator),
		texts              = make([]u8, size, allocator),
		tags               = make([dynamic][2]u32, allocator),
		tag_ends           = make([dynamic]u32, 0, mvt_layer_len(layer_), allocator),
		key_ranks          = make([]u32, len(layer.keys), allocator),
		contents_allocator = allocator,
	}
	rest := pool.texts
	for key, i in layer.keys {
		pool.keys[i] = keep(&rest, key)
	}
	for value, i in layer.values {
		if text, is_text := value.(string); is_text {
			pool.values[i] = keep(&rest, text)
		} else {
			pool.values[i] = mln_style.feature_value_from_value_ref(to_value_ref(value), allocator)
		}
	}

	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = allocator == context.temp_allocator)
	Key :: struct {
		name:  string,
		index: int,
	}
	sorted := make([]Key, len(pool.keys), context.temp_allocator)
	for name, i in pool.keys {
		sorted[i] = {name, i}
	}
	slice.sort_by(sorted, proc(a, b: Key) -> bool {return a.name < b.name})
	rank := u32(0)
	for key, i in sorted {
		if i > 0 && key.name != sorted[i - 1].name {
			rank += 1
		}
		pool.key_ranks[key.index] = rank
	}
	return pool
}

// Adds the tags of the layer's next feature.
@(private)
mvt_tag_pool_add :: proc(self: ^Mvt_Tag_Pool, feature: ^Mvt_Feature) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = self.contents_allocator == context.temp_allocator)
	it := fast_mvt.mvt_lazy_feature_tags(&feature.feature)
	// The tags, and their order: by the rank of their keys, and then by their
	// place, so that the first of a repeated key comes first and is kept.
	tags := make([dynamic][2]u32, 0, it.remaining / 2, context.temp_allocator)
	order := make([dynamic]u64, 0, it.remaining / 2, context.temp_allocator)
	for key in fast_mvt.packed_u32_next(&it) {
		value := fast_mvt.packed_u32_next(&it) or_break
		append(&order, u64(self.key_ranks[key]) << 32 | u64(len(tags)))
		append(&tags, [2]u32{key, value})
	}
	slice.sort(order[:])
	for at, i in order {
		if i == 0 || at >> 32 != order[i - 1] >> 32 {
			append(&self.tags, tags[u32(at)])
		}
	}
	append(&self.tag_ends, u32(len(self.tags)))
}

// Gives back what only adding features takes.
@(private)
mvt_tag_pool_finish :: proc(self: ^Mvt_Tag_Pool) {
	delete(self.key_ranks, self.contents_allocator)
	self.key_ranks = nil
	shrink(&self.tags)
}

// The tags of the feature `index`. Borrowed: valid while the pool lives.
@(private = "file", require_results)
mvt_tag_pool_tags :: proc(self: ^Mvt_Tag_Pool, index: int) -> [][2]u32 {
	return self.tags[self.tag_ends[index - 1] if index > 0 else 0:self.tag_ends[index]]
}

// The value of `key` of the feature `index`, or nil. Borrowed: valid while the
// pool lives.
@(private, require_results)
mvt_tag_pool_get :: proc(self: ^Mvt_Tag_Pool, index: int, key: string) -> ^mln_style.Feature_Value {
	Search :: struct {
		keys: []string,
		key:  string,
	}
	search := Search{self.keys, key}
	tags := mvt_tag_pool_tags(self, index)
	at, found := slice.binary_search_by(tags, search, proc(tag: [2]u32, search: Search) -> slice.Ordering {
		return slice.cmp(search.keys[tag[0]], search.key)
	})
	return &self.values[tags[at][1]] if found else nil
}

// Every property of the feature `index`. Returns memory from `allocator`; free it
// with `mln_style.sorted_map_destroy`.
@(private, require_results)
mvt_tag_pool_properties :: proc(
	self: ^Mvt_Tag_Pool,
	index: int,
	allocator := context.allocator,
) -> mln_style.Property_Map {
	tags := mvt_tag_pool_tags(self, index)
	properties := mln_style.value_object_make(allocator)
	reserve(&properties.keys, len(tags))
	reserve(&properties.values, len(tags))
	for tag in tags {
		mln_style.sorted_map_insert(
			&properties,
			strings.clone(self.keys[tag[0]], allocator),
			mln_style.feature_value_clone(&self.values[tag[1]], allocator),
		)
	}
	return properties
}

// Groups `features`, indices of the pool's, by the value-table index of each of
// `keys` and by their kind, which `kind` answers. Not ok for fewer than four, or
// where most would be a group of their own. Returns memory from `allocator`; free
// it with `feature_groups_destroy`.
@(private, require_results)
mvt_tag_pool_group_features :: proc(
	self: ^Mvt_Tag_Pool,
	keys: []string,
	features: []u32,
	kind: proc(feature: u32, data: ^$D) -> u32,
	data: ^D,
	allocator := context.allocator,
) -> (
	groups: Feature_Groups,
	ok: bool,
) {
	if len(features) < 4 {
		return {}, false
	}
	slots := key_slots(self.keys, keys, allocator)
	defer delete(slots, allocator)
	building := code_groups_make(len(features), allocator)
	building.limit = min(building.limit, len(features) / 2)
	defer code_groups_destroy(&building)
	codes := make([]u32, len(keys) + 1, allocator)
	defer delete(codes, allocator)
	for feature in features {
		slice.fill(codes, u32(VALUE_CODE_ABSENT))
		codes[len(keys)] = kind(feature, data)
		for tag in mvt_tag_pool_tags(self, int(feature)) {
			if slot, wanted := slots[tag[0]].?; wanted {
				codes[slot] = tag[1]
			}
		}
		if !code_groups_add(&building, codes) {
			return {}, false
		}
	}
	return code_groups_finish(&building), true
}

// The geometry, scaled to `mln_style.EXTENT`. Version 1 polygons go
// through `fixup_polygons`. Returns memory from `allocator`; free it with
// `mln_style.tile_feature_geometry_collection_destroy`.
@(private)
mvt_feature_geometry :: proc(
	self: ^Mvt_Feature,
	allocator := context.allocator,
) -> (
	geometry: mln_style.Tile_Feature_Geometry_Collection,
	err: Tile_Error,
) {
	scale := f32(mln_style.EXTENT) / f32(fast_mvt.mvt_lazy_layer_extent(self.layer))
	rings, rings_err := decode_geometry(
		fast_mvt.mvt_lazy_feature_geometry_commands(&self.feature),
		fast_mvt.packed_u32_next,
		scale,
		allocator,
	)
	if message, failed := rings_err.?; failed {
		return {}, tile_error_geometry(message)
	}
	lines := mln_style.Tile_Feature_Geometry_Collection {
		rings = rings,
	}
	type, has_type := mvt_feature_geometry_type(self)
	if self.layer.version < 2 && has_type && type == .Polygon {
		defer mln_style.tile_feature_geometry_collection_destroy(&lines)
		return fixup_polygons(&lines, allocator), nil
	}
	return lines, nil
}

// As `mvt_feature_geometry`, but adds the points and where each ring ends to
// lists. The error lives in temp memory.
@(private, require_results)
mvt_feature_decode_geometry_into :: proc(
	self: ^Mvt_Feature,
	points: ^[dynamic][2]i16,
	ring_ends: ^[dynamic]u32,
) -> Tile_Error {
	if type, _ := mvt_feature_geometry_type(self); self.layer.version < 2 && type == .Polygon {
		geometry := mvt_feature_geometry(self, context.temp_allocator) or_return
		for ring in geometry.rings {
			append(points, ..ring[:])
			append(ring_ends, u32(len(points)))
		}
		return nil
	}
	target := Flat_Rings{points, ring_ends, len(points)}
	message, failed := decode_commands(
		fast_mvt.mvt_lazy_feature_geometry_commands(&self.feature),
		fast_mvt.packed_u32_next,
		f32(mln_style.EXTENT) / f32(fast_mvt.mvt_lazy_layer_extent(self.layer)),
		&target,
	).?
	return tile_error_geometry(message) if failed else nil
}

@(private = "file", require_results)
to_value_ref :: proc(value: fast_mvt.Mvt_Value_Ref) -> mln_style.Value_Ref {
	switch v in value {
	case string:
		return v
	case f32:
		return f64(v)
	case f64:
		return v
	case fast_mvt.Mvt_Value_Ref_Int:
		return i64(v)
	case fast_mvt.Mvt_Value_Ref_S_Int:
		return i64(v)
	case u64:
		return v
	case bool:
		return v
	case fast_mvt.Mvt_Value_Ref_Null:
		return mln_style.Value_Ref_Null{}
	}
	return {}
}

// What `decode_commands` fills: a list for each ring, or one of points with where
// each ring ends.
@(private = "file")
Nested_Rings :: struct {
	rings: [dynamic]mln_style.Geometry_Coordinates, // Owned.
	ring:  mln_style.Geometry_Coordinates, // Owned.
}

@(private = "file")
Flat_Rings :: struct {
	points:     ^[dynamic][2]i16, // Borrowed: valid during `decode_commands`.
	ring_ends:  ^[dynamic]u32, // Borrowed: as `points`.
	// Where the ring that is decoded now starts.
	ring_start: int,
}

// Decodes a feature's geometry commands into rings, scaling each
// coordinate by `scale` and rounding it. A `MoveTo` starts a new ring
// (each point of a multipoint is a ring of its own), a `ClosePath` repeats
// the ring's first point, and no commands give one empty ring. Fails for
// an unknown command, a command short of its parameters, or a coordinate
// outside the `i16` range.
//
// `commands` is a cursor by value and `next` its next proc, such as a
// `fast_mvt.Packed_U32` with `fast_mvt.packed_u32_next`. Returns memory from
// `allocator`; the error is a constant.
@(private)
decode_geometry :: proc(
	commands: $I,
	$next: proc(commands: ^I) -> (value: u32, ok: bool),
	scale: f32,
	allocator := context.allocator,
) -> (
	rings: [dynamic]mln_style.Geometry_Coordinates,
	err: Maybe(string),
) {
	target := Nested_Rings {
		// Most features have one ring.
		rings = make([dynamic]mln_style.Geometry_Coordinates, 0, 1, allocator),
		ring  = make(mln_style.Geometry_Coordinates, allocator),
	}
	err = decode_commands(commands, next, scale, &target)
	if err != nil {
		for decoded in target.rings {
			delete(decoded)
		}
		delete(target.rings)
		delete(target.ring)
		return nil, err
	}
	return target.rings, nil
}

// `decode_geometry` into `target`, a `Nested_Rings` or `Flat_Rings`, which after
// an error holds the rings up to it.
@(private = "file", require_results)
decode_commands :: proc(
	commands: $I,
	$next: proc(commands: ^I) -> (value: u32, ok: bool),
	scale: f32,
	target: ^$T,
) -> Maybe(string) {
	Mvt_Command :: enum u32 {
		Move_To    = 1,
		Line_To    = 2,
		Close_Path = 7,
	}

	// The most points a command reserves room for: its count comes from
	// the tile, unchecked, and a malformed tile mustn't reserve much more
	// than it holds.
	MAX_RESERVE :: 1024 * 1024 / 16

	// The list that the ring is decoded into, and its points there.
	list :: #force_inline proc(target: ^T) -> ^[dynamic][2]i16 {
		when T == Flat_Rings {
			return target.points
		} else {
			return &target.ring
		}
	}
	ring :: #force_inline proc(target: ^T) -> [][2]i16 {
		when T == Flat_Rings {
			return target.points[target.ring_start:]
		} else {
			return target.ring[:]
		}
	}
	end_ring :: proc(target: ^T) {
		when T == Flat_Rings {
			append(target.ring_ends, u32(len(target.points)))
			target.ring_start = len(target.points)
		} else {
			append(&target.rings, target.ring)
			target.ring = make(mln_style.Geometry_Coordinates, target.rings.allocator)
		}
	}

	commands := commands
	min_, max_ := f32(min(i16)), f32(max(i16))
	x, y: i64
	for command in next(&commands) {
		count := int(command >> 3)
		id := Mvt_Command(command & 0x7)
		#partial switch id {
		case .Move_To, .Line_To:
			if id == .Line_To {
				// Room for the ClosePath of a polygon ring.
				points := list(target)
				if room := len(points) + min(count, MAX_RESERVE) + 1; room > cap(points) {
					// At least doubles the room: a line may come a point at a
					// time.
					reserve(points, max(room, 2 * cap(points)))
				}
			}
			for _ in 0 ..< count {
				dx, has_dx := next(&commands)
				dy, has_dy := next(&commands)
				if !has_dx || !has_dy {
					return "geometry command parameters past the end"
				}
				if id == .Move_To && len(ring(target)) > 0 {
					end_ring(target)
				}
				x += i64(zigzag(dx))
				y += i64(zigzag(dy))
				px := support.round(f32(x) * scale)
				py := support.round(f32(y) * scale)
				if px > max_ || px < min_ || py > max_ || py < min_ {
					return "geometry coordinates outside the i16 range"
				}
				// A NaN scale passes the range check and becomes 0.
				append(list(target), [2]i16{support.saturating_cast(i16, px), support.saturating_cast(i16, py)})
			}
		case .Close_Path:
			if points := ring(target); len(points) > 0 {
				first := points[0]
				append(list(target), first)
			}
		case:
			return "unknown command"
		}
	}
	end_ring(target)
	return nil
}

@(private = "file", require_results)
zigzag :: proc(value: u32) -> i32 {
	return i32(value >> 1) ~ -i32(value & 1)
}
