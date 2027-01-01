package mln_engine

import "base:runtime"
import "core:slice"
@(require) import "core:sync" // feature: !mvt or !mlt
import mln_style "mln:style"
import "mln:support"
import geo_types "mln:third_party/geo_types"
import mln_wire "mln:wire"

// A feature in tile coordinates, as GeoJSON and custom geometry sources cut
// them.
//
// Its properties are a strong reference: a literal sets `destroy_p =
// mln_style.shared_property_map_release`, which releases them.
Geo_Json_Feature :: mln_style.Feature(i16, ^mln_style.Shared_Property_Map)

// The features of a tile that its data, their source and a worker share. Make
// one with `shared_geo_json_features_create`; release it with
// `support.arc_release`. Crosses threads.
Shared_Geo_Json_Features :: struct {
	using arc:         support.Arc,
	geo_json_features: [dynamic]Geo_Json_Feature, // Owned.
}

// Takes ownership of `features`, whose memory came from `allocator`. Returns a
// strong reference from `allocator`; release it with `support.arc_release`.
@(require_results)
shared_geo_json_features_create :: proc(
	features: [dynamic]Geo_Json_Feature,
	allocator := context.allocator,
) -> ^Shared_Geo_Json_Features {
	return support.arc_create(
		Shared_Geo_Json_Features{geo_json_features = features},
		proc(self: ^Shared_Geo_Json_Features) {
			support.destroy_list(&self.geo_json_features, geo_json_feature_destroy, self.allocator)
		},
		allocator,
	)
}

// Whether the features are equal, in the same order. nil has none.
@(require_results)
shared_geo_json_features_equal :: proc(a, b: ^Shared_Geo_Json_Features) -> bool {
	x, y := geo_json_features_items(a), geo_json_features_items(b)
	if len(x) != len(y) {
		return false
	}
	for &feature, i in x {
		mln_style.feature_equal(&feature, &y[i], mln_style.shared_property_map_equal) or_return
	}
	return true
}

// The features of `features`, borrowed from it; none for nil.
@(private = "file", require_results)
geo_json_features_items :: proc(features: ^Shared_Geo_Json_Features) -> []Geo_Json_Feature {
	return features.geo_json_features[:] if features != nil else nil
}

// A feature without geometry, properties or id, whose (empty) property map is
// `allocator`'s. Free it with `geo_json_feature_destroy`.
@(require_results)
geo_json_feature_default :: proc(allocator := context.allocator) -> Geo_Json_Feature {
	return {
		properties = mln_style.shared_property_map_create(mln_style.value_object_make(allocator), allocator),
		id = mln_style.Identifier_Null{},
		destroy_p = mln_style.shared_property_map_release,
	}
}

// A copy that shares the property map. Returns memory from `allocator`; free it
// with `geo_json_feature_destroy`.
@(require_results)
geo_json_feature_clone :: proc(self: ^Geo_Json_Feature, allocator := context.allocator) -> Geo_Json_Feature {
	return mln_style.feature_clone(self, mln_style.shared_property_map_retain, allocator)
}

// Releases the property map whether or not `destroy_p` is set. `allocator` is
// that of the id.
geo_json_feature_destroy :: proc(self: ^Geo_Json_Feature, allocator := context.allocator) {
	self.destroy_p = mln_style.shared_property_map_release
	mln_style.feature_destroy(self, allocator)
}

// Writes the features in full.
@(private = "file")
geo_json_features_write :: proc(features: ^Shared_Geo_Json_Features, w: ^mln_wire.Writer) {
	items := geo_json_features_items(features)
	len_ := len(items)
	mln_wire.int_write(&len_, w)
	for &feature in items {
		mln_wire.maybe_write(&feature.geometry, w)
		properties: mln_style.Property_Map
		if feature.properties != nil {
			properties = feature.properties.property_map
		}
		mln_style.sorted_map_write(&properties, w)
		mln_style.identifier_write(&feature.id, w)
	}
}

// Reads what `geo_json_features_write` wrote: a new strong reference, from
// `context.allocator`.
@(private = "file")
geo_json_features_read :: proc(r: ^mln_wire.Reader) -> (features: ^Shared_Geo_Json_Features, ok: bool) {
	read_feature :: proc(r: ^mln_wire.Reader) -> (feature: Geo_Json_Feature, ok: bool) {
		result := Geo_Json_Feature {
			destroy_p = mln_style.shared_property_map_release,
		}
		defer if !ok {
			geo_json_feature_destroy(&result)
		}
		result.geometry = mln_wire.maybe_read(type_of(result.geometry), r) or_return
		properties := mln_style.sorted_map_read(mln_style.Property_Map, r) or_return
		// A map read from the wire frees nothing it holds.
		properties.destroy_k = mln_style.value_object_destroy_key
		properties.destroy_v = mln_style.value_object_destroy_value
		result.properties = mln_style.shared_property_map_create(properties)
		result.id = mln_style.identifier_read(mln_style.Identifier, r) or_return
		return result, true
	}
	len_ := mln_wire.reader_length_of(r, Geo_Json_Feature) or_return
	items := make([dynamic]Geo_Json_Feature, 0, len_)
	defer if !ok {
		support.destroy_list(&items, geo_json_feature_destroy)
	}
	for _ in 0 ..< len_ {
		append(&items, read_feature(r) or_return)
	}
	return shared_geo_json_features_create(items), true
}

// A tile's features as their source cut them to the tile, in tile
// coordinates, and the polygons it cut through, whole.
//
// A shared one is a strong `^Feature_Parts` (`support.arc_create(parts,
// feature_parts_destroy, allocator)`); one held by value has a zero `arc`. Free
// it with `feature_parts_destroy`. Crosses threads.
Feature_Parts :: struct {
	using arc:      support.Arc,
	features:       ^Shared_Geo_Json_Features, // Strong; nil: no features.
	// The polygons of `features` that the source cut the tile through and
	// that are under `WHOLE_POLYGON_TILES` tiles across, whole
	// (`mln_style.geometry_tile_feature_whole_polygons`): in the order of
	// their features, and of the features' polygons.
	whole_polygons: [dynamic]Whole_Polygon, // Owned.
	// Heights in feature order, all in one mode, or empty for a 2D tile.
	heights:        [dynamic]mln_style.Heights, // Owned.
	// Source distances of clipped lines in feature order. Trailing
	// entries without distances are omitted.
	line_distances: [dynamic]Maybe(mln_style.Line_Distances), // Owned.
}

feature_parts_destroy :: proc(self: ^Feature_Parts) {
	support.arc_release(self.features)
	support.destroy_list(&self.whole_polygons, whole_polygon_destroy)
	support.destroy_list(&self.heights, mln_style.heights_destroy)
	delete(self.line_distances)
	self.line_distances = nil
}

@(require_results)
feature_parts_equal :: proc(a, b: ^Feature_Parts) -> bool {
	if !shared_geo_json_features_equal(a.features, b.features) {
		return false
	}
	if len(a.whole_polygons) != len(b.whole_polygons) || len(a.heights) != len(b.heights) {
		return false
	}
	for &whole, i in a.whole_polygons {
		whole_polygon_equal(&whole, &b.whole_polygons[i]) or_return
	}
	for &heights, i in a.heights {
		mln_style.heights_equal(&heights, &b.heights[i]) or_return
	}
	return slice.equal(a.line_distances[:], b.line_distances[:])
}

// A polygon that a tile holds a part of, whole.
//
// Free it with `whole_polygon_destroy`.
// derive(Wire)
Whole_Polygon :: struct {
	// The index of the polygon's feature among the tile's.
	feature: u32,
	// The index of the tile's part of the polygon among the polygons of
	// the feature's geometry.
	part:    u32,
	polygon: geo_types.Polygon(i16) `wire:"with=mln_wire.polygon"`, // Owned.
}

whole_polygon_destroy :: proc(self: ^Whole_Polygon) {
	geo_types.polygon_destroy(&self.polygon)
	self^ = {}
}

@(require_results)
whole_polygon_equal :: proc(a, b: ^Whole_Polygon) -> bool {
	return a.feature == b.feature && a.part == b.part && geo_types.polygon_equal(&a.polygon, &b.polygon)
}

// The data of a vector tile. Cloning is cheap: each kind shares what it is
// made from, and what has been decoded of it (`tile_tile_data_clone`; free it
// with `tile_tile_data_destroy`). Crosses threads.
//
// It is written (`mln_wire`'s `Wire`) as what it is made from: the bytes of an
// MVT or MLT tile, as a payload (`mln_wire.shared_bytes_write`), or the
// features.
Tile_Tile_Data :: union #no_nil {
	^Mvt_Tile, // Strong.
	^Mlt_Tile, // Strong.
	// One layer, which every layer name finds.
	^Shared_Geo_Json_Features, // Strong.
	// One layer, which every layer name finds: of features that their source
	// cut to the tile, with the polygons it cut through.
	^Feature_Parts, // Strong.
	// A tile past its tileset's last zoom: the part of its ancestor's data
	// there that reaches it.
	^Cut_Data, // Strong.
}

// Odin has no way to leave a variant out of a union by a feature, so without
// `mlt` the types of its variants stay, empty: nothing makes one. fast_mvt's stay
// whole without `mvt`. In both cases the code that decodes them is under `when`,
// so the binary has no decoder.
when !FEATURE_MLT {
	Mlt_Tile :: struct {
		using arc: support.Arc,
	}
	Mlt_Layer :: struct {}
	Mlt_Feature :: struct {}
}

when !FEATURE_MVT {
	// Logs once, on the first MVT tile, that this build can't decode it.
	@(private = "file")
	mvt_unsupported_logged: sync.Once
}

when !FEATURE_MLT {
	// Logs once, on the first MLT tile, that this build can't decode it.
	@(private = "file")
	mlt_unsupported_logged: sync.Once
}

// The data of an MVT tile, encoded in `bytes_`, whose features take their ids
// from the properties that `promote_id` names, or, for nil, keep the tile's own.
// In a build without the `mvt` feature, logs once and is not ok.
//
// Takes ownership of the references `bytes_` and `promote_id`. Returns memory
// from `allocator`; free it with `tile_tile_data_destroy`.
@(require_results)
tile_tile_data_from_mvt :: proc(
	bytes_: ^mln_wire.Shared_Bytes,
	promote_id: ^mln_style.Shared_Promote_Id,
	allocator := context.allocator,
) -> (
	data: Tile_Tile_Data,
	ok: bool,
) {
	when FEATURE_MVT {
		return mvt_tile_with_promote_id(bytes_, promote_id, allocator), true
	} else {
		support.arc_release(bytes_)
		support.arc_release(promote_id)
		sync.once_do(&mvt_unsupported_logged, proc() {
			support.log_event(.Warn, LOG_TARGET_PARSE_TILE, "MVT tiles draw nothing: built without the mvt feature")
		})
		return
	}
}

// `tile_tile_data_from_mvt` for an MLT tile and the `mlt` feature.
@(require_results)
tile_tile_data_from_mlt :: proc(
	bytes_: ^mln_wire.Shared_Bytes,
	promote_id: ^mln_style.Shared_Promote_Id,
	allocator := context.allocator,
) -> (
	data: Tile_Tile_Data,
	ok: bool,
) {
	when FEATURE_MLT {
		return mlt_tile_with_promote_id(bytes_, promote_id, allocator), true
	} else {
		support.arc_release(bytes_)
		support.arc_release(promote_id)
		sync.once_do(&mlt_unsupported_logged, proc() {
			support.log_event(.Warn, LOG_TARGET_PARSE_TILE, "MLT tiles draw nothing: built without the mlt feature")
		})
		return
	}
}

// The encoded bytes that the data was made from, if it is an encoded vector tile
// (MVT or MLT). Borrowed: valid while the data lives.
@(require_results)
tile_tile_data_encoded_bytes :: proc(self: ^Tile_Tile_Data) -> (bytes_: []u8, ok: bool) {
	switch &v in self {
	case ^Mvt_Tile:
		when FEATURE_MVT {
			return v.bytes.bytes[:], true
		}
	case ^Mlt_Tile:
		when FEATURE_MLT {
			return v.bytes.bytes[:], true
		}
	case ^Shared_Geo_Json_Features, ^Feature_Parts, ^Cut_Data:
	}
	return nil, false
}

// Whether the data's layers can extract the keys planned for their filters in
// one scan: those of MVT data.
@(private, require_results)
tile_tile_data_supports_planned_filter_keys :: proc(self: ^Tile_Tile_Data) -> bool {
	when FEATURE_MVT {
		_, is_mvt := self.(^Mvt_Tile)
		return is_mvt
	} else {
		return false
	}
}

// Another reference to what the data is made from. Free it with
// `tile_tile_data_destroy`.
@(require_results)
tile_tile_data_clone :: proc(self: ^Tile_Tile_Data) -> Tile_Tile_Data {
	switch &v in self {
	case ^Mvt_Tile:
		return support.arc_clone(v)
	case ^Mlt_Tile:
		return support.arc_clone(v)
	case ^Shared_Geo_Json_Features:
		return support.arc_clone(v)
	case ^Feature_Parts:
		return support.arc_clone(v)
	case ^Cut_Data:
		return support.arc_clone(v)
	}
	return {}
}

tile_tile_data_destroy :: proc(self: ^Tile_Tile_Data) {
	switch &v in self {
	case ^Mvt_Tile:
		support.arc_release(v)
	case ^Mlt_Tile:
		support.arc_release(v)
	case ^Shared_Geo_Json_Features:
		support.arc_release(v)
	case ^Feature_Parts:
		support.arc_release(v)
	case ^Cut_Data:
		support.arc_release(v)
	}
	self^ = {}
}

// The first layer named `name`; not ok if the data has none. Fails for a tile
// whose layers can't be found, or a layer that can't be decoded: the error
// lives in temp memory.
//
// The layer borrows the data, which must not move or change while it lives.
// What it owns comes from `allocator`; free it with `tile_layer_destroy`.
tile_tile_data_layer :: proc(
	self: ^Tile_Tile_Data,
	name: string,
	allocator := context.allocator,
) -> (
	layer: Tile_Layer,
	ok: bool,
	err: Tile_Error,
) {
	switch &v in self {
	case ^Mvt_Tile:
		when FEATURE_MVT {
			if mvt, found := mvt_tile_layer(v, name, allocator) or_return; found {
				return Tile_Layer_Mvt{mvt, id_property(v.promote_id, name)}, true, nil
			}
		}
	case ^Mlt_Tile:
		when FEATURE_MLT {
			if mlt, found := mlt_tile_layer(v, name); found {
				return Tile_Layer_Mlt{mlt, id_property(v.promote_id, name)}, true, nil
			}
		}
	case ^Shared_Geo_Json_Features:
		return Tile_Layer_Features{features = geo_json_features_items(v)}, true, nil
	case ^Feature_Parts:
		return Tile_Layer_Features {
				features = geo_json_features_items(v.features),
				whole_polygons = v.whole_polygons[:],
				heights = v.heights[:],
				line_distances = v.line_distances[:],
			},
			true,
			nil
	case ^Cut_Data:
		if cut_ := cut_data_layer(v, name) or_return; cut_ != nil {
			return cut_, true, nil
		}
	}
	return
}

// Whether the data has a layer named `name`, found without decoding the
// layer where the data can. Fails as `tile_tile_data_layer` does.
@(private)
tile_tile_data_has_layer :: proc(self: ^Tile_Tile_Data, name: string) -> (has: bool, err: Tile_Error) {
	switch &v in self {
	case ^Mvt_Tile:
		when FEATURE_MVT {
			return mvt_tile_has_layer(v, name)
		}
	case ^Mlt_Tile:
		when FEATURE_MLT {
			return mlt_tile_has_layer(v, name), nil
		}
	case ^Shared_Geo_Json_Features, ^Feature_Parts:
		return true, nil
	case ^Cut_Data:
		return cut_data_has_layer(v, name)
	}
	return
}

// Cheap check for whether the data is known to carry zero features across
// all layers (for example, an empty GeoJSON tile). Returns `false` for
// encoded vector tiles without decoding them.
@(private, require_results)
tile_tile_data_is_known_empty :: proc(self: ^Tile_Tile_Data) -> bool {
	switch &v in self {
	case ^Shared_Geo_Json_Features:
		return len(geo_json_features_items(v)) == 0
	case ^Feature_Parts:
		return len(geo_json_features_items(v.features)) == 0
	case ^Mvt_Tile:
		when FEATURE_MVT {
			return len(v.bytes.bytes) == 0
		}
	case ^Mlt_Tile:
		when FEATURE_MLT {
			return len(v.bytes.bytes) == 0
		}
	case ^Cut_Data:
		return tile_tile_data_is_known_empty(&v.ancestor.data)
	}
	return false
}

@(private = "file")
Tile_Layers_Inner :: union #no_nil {
	Tile_Layers_Inner_Raw,
	Tile_Layers_Inner_Overridden,
}

@(private = "file")
Tile_Layers_Inner_Raw :: struct {
	data: ^Tile_Tile_Data, // Borrowed: valid until the pass over the tile ends.
	// The layers of MVT data. Other data keeps what it decodes, or has
	// nothing to decode.
	mvt:  Maybe(Mvt_Layers), // Owned.
}

@(private = "file")
Tile_Layers_Inner_Overridden :: struct {
	data:  ^Tile_Tile_Data, // Borrowed: valid until the pass over the tile ends.
	inner: ^Tile_Layers, // Borrowed: valid until the pass over the tile ends.
	edits: ^Transformed_Features, // Strong.
}

@(private = "file")
tile_layers_inner_destroy :: proc(self: ^Tile_Layers_Inner) {
	switch &v in self {
	case Tile_Layers_Inner_Raw:
		when FEATURE_MVT {
			if layers, ok := &v.mvt.?; ok {
				mvt_layers_destroy(layers)
			}
		}
	case Tile_Layers_Inner_Overridden:
		support.arc_release(v.edits)
	}
	self^ = Tile_Layers_Inner_Raw{}
}

// The layers of a `Tile_Tile_Data` for a pass over the tile's layouts or a query
// of its features, each decoded once however often the pass reads it.
//
// Borrows the data. Free it with `tile_layers_destroy`. One thread uses it at a
// time, and it must not move while a layer or view of it lives.
@(private)
Tile_Layers :: struct {
	inner: Tile_Layers_Inner, // Owned.
}

// The layers of `data`, which it borrows. Returns memory from `allocator`,
// which the layers it decodes come from too; free it with
// `tile_layers_destroy`.
@(private, require_results)
tile_layers_make :: proc(data: ^Tile_Tile_Data, allocator := context.allocator) -> Tile_Layers {
	mvt: Maybe(Mvt_Layers)
	when FEATURE_MVT {
		if tile, ok := data.(^Mvt_Tile); ok {
			mvt = mvt_layers_make(tile, allocator)
		}
	}
	return {Tile_Layers_Inner_Raw{data, mvt}}
}

@(private)
tile_layers_destroy :: proc(self: ^Tile_Layers) {
	tile_layers_inner_destroy(&self.inner)
	self^ = {}
}

// Returns a view over `self` that applies sparse `Transformed_Features`
// edits without copying untouched features or re-decoding MVT layers. Takes
// ownership of the reference `edits`; the view borrows `self`, which must not
// move while it lives. Free it with `tile_layers_destroy`.
@(private, require_results)
tile_layers_with_edits :: proc(self: ^Tile_Layers, edits: ^Transformed_Features) -> Tile_Layers {
	return {Tile_Layers_Inner_Overridden{data = tile_layers_data(self), inner = self, edits = edits}}
}

// The data whose layers these are. Borrowed: valid until the pass over the
// tile ends.
@(private, require_results)
tile_layers_data :: proc(self: ^Tile_Layers) -> ^Tile_Tile_Data {
	switch &inner in self.inner {
	case Tile_Layers_Inner_Raw:
		return inner.data
	case Tile_Layers_Inner_Overridden:
		return inner.data
	}
	return nil
}

// `tile_tile_data_layer`. The layer borrows `self` too.
@(private)
tile_layers_layer :: proc(
	self: ^Tile_Layers,
	name: string,
	allocator := context.allocator,
) -> (
	layer: Tile_Layer,
	ok: bool,
	err: Tile_Error,
) {
	switch &inner in self.inner {
	case Tile_Layers_Inner_Raw:
		when FEATURE_MVT {
			tile, is_mvt := inner.data.(^Mvt_Tile)
			layers, kept := &inner.mvt.?
			if is_mvt && kept {
				if mvt, found := mvt_layers_layer(layers, name) or_return; found {
					return Tile_Layer_Mvt{mvt, id_property(tile.promote_id, name)}, true, nil
				}
				return
			}
		}
		return tile_tile_data_layer(inner.data, name, allocator)
	case Tile_Layers_Inner_Overridden:
		if base, found := tile_layers_layer(inner.inner, name, allocator) or_return; found {
			return tile_layer_with_edits(base, support.arc_clone(inner.edits), allocator), true, nil
		}
	}
	return
}

// The property whose value is the id of the features of source layer `name`, if
// `promote_id`, which may be nil, names one. Borrowed: valid while `promote_id`
// lives.
@(private = "file", require_results)
id_property :: proc(promote_id: ^mln_style.Shared_Promote_Id, name: string) -> Maybe(string) {
	if promote_id == nil {
		return nil
	}
	return mln_style.promote_id_property(&promote_id.promote_id, name)
}

// A layer of a `Tile_Tile_Data`. An MVT or MLT layer has the property whose
// value is its features' id, if its source promotes one.
//
// Borrows the data, or the `Tile_Layers` that decoded it. Free it with
// `tile_layer_destroy`. It must not move while a feature of it lives, as a
// feature of an MVT layer points into it.
Tile_Layer :: union #no_nil {
	Tile_Layer_Mvt,
	Tile_Layer_Mlt,
	Tile_Layer_Features,
	// The features of an ancestor's layer that reach a cut tile, with their
	// geometry there.
	^Cut_Layer, // Strong.
	Tile_Layer_Transformed,
}

Tile_Layer_Mvt :: struct {
	layer:       Mvt_Layer, // Owned.
	id_property: Maybe(string), // Borrowed: valid while the data lives.
}

Tile_Layer_Mlt :: struct {
	layer:       ^Mlt_Layer, // Borrowed: valid while the data lives.
	id_property: Maybe(string), // Borrowed: valid while the data lives.
}

// Features with their source's whole polygons, heights and line distances.
Tile_Layer_Features :: struct {
	features:       []Geo_Json_Feature, // Borrowed: valid while the data lives.
	whole_polygons: []Whole_Polygon, // Borrowed: valid while the data lives.
	heights:        []mln_style.Heights, // Borrowed: valid while the data lives.
	line_distances: []Maybe(mln_style.Line_Distances), // Borrowed: valid while the data lives.
}

// A base layer overlaid with sparse feature-transform edits.
Tile_Layer_Transformed :: struct {
	base:      ^Tile_Layer, // Owned.
	edits:     ^Transformed_Features, // Strong.
	allocator: runtime.Allocator, // `base`'s.
}

tile_layer_destroy :: proc(self: ^Tile_Layer) {
	switch &v in self {
	case Tile_Layer_Mvt:
		when FEATURE_MVT {
			mvt_layer_destroy(&v.layer)
		}
	case Tile_Layer_Mlt, Tile_Layer_Features:
	case ^Cut_Layer:
		support.arc_release(v)
	case Tile_Layer_Transformed:
		if v.base != nil {
			tile_layer_destroy(v.base)
			free(v.base, v.allocator)
		}
		support.arc_release(v.edits)
	}
	self^ = Tile_Layer_Mvt{}
}

// Wraps this layer with sparse feature-transform `edits`. Even when
// `edits` is empty on this tile, wrapping marks the layer as transformed
// so whole polygons are suppressed consistently across tile seams.
//
// Takes ownership of `self` and of the reference `edits`. Returns memory from
// `allocator`; free it with `tile_layer_destroy`.
@(private, require_results)
tile_layer_with_edits :: proc(
	self: Tile_Layer,
	edits: ^Transformed_Features,
	allocator := context.allocator,
) -> Tile_Layer {
	return Tile_Layer_Transformed{base = new_clone(self, allocator), edits = edits, allocator = allocator}
}

// Whether this layer carries feature-transform edits.
@(private, require_results)
tile_layer_is_transformed :: proc(self: ^Tile_Layer) -> bool {
	_, transformed := self.(Tile_Layer_Transformed)
	return transformed
}

// Whether feature `index` was modified or dropped by a feature transform.
@(require_results)
tile_layer_is_feature_edited :: proc(self: ^Tile_Layer, index: int) -> bool {
	v, transformed := &self.(Tile_Layer_Transformed)
	return transformed && transformed_features_get(v.edits, index) != nil
}

// Whether the feature at `index` was dropped by a feature transform.
@(private, require_results)
tile_layer_is_dropped :: proc(self: ^Tile_Layer, index: int) -> bool {
	v, transformed := &self.(Tile_Layer_Transformed)
	return transformed && transformed_features_is_dropped(v.edits, index)
}

// The sparse edits overlaid on this layer, if any (nil: none). Borrowed: valid
// while the layer lives.
@(private, require_results)
tile_layer_edits :: proc(self: ^Tile_Layer) -> ^Transformed_Features {
	if v, transformed := &self.(Tile_Layer_Transformed); transformed {
		return v.edits
	}
	return nil
}

// The height mode of the layer's features, nil for two-dimensional ones.
// Replacements inherit the source layer's reference even when the
// transform replaces every feature or returns only XY coordinates.
@(private, require_results)
tile_layer_height_mode :: proc(self: ^Tile_Layer) -> Maybe(mln_style.Height_Mode) {
	switch &v in self {
	case Tile_Layer_Mvt:
	case Tile_Layer_Mlt:
		when FEATURE_MLT {
			return mlt_layer_height_mode(v.layer)
		}
	case Tile_Layer_Features:
		if len(v.heights) > 0 {
			return v.heights[0].mode
		}
	case ^Cut_Layer:
		return cut_layer_height_mode(v)
	case Tile_Layer_Transformed:
		return tile_layer_height_mode(v.base)
	}
	return nil
}

// The layer's name; empty for features. Borrowed: valid while the layer lives.
@(private, require_results)
tile_layer_name :: proc(self: ^Tile_Layer) -> string {
	switch &v in self {
	case Tile_Layer_Mvt:
		when FEATURE_MVT {
			return mvt_layer_name(&v.layer)
		}
	case Tile_Layer_Mlt:
		when FEATURE_MLT {
			return mlt_layer_name(v.layer)
		}
	case Tile_Layer_Features:
		return ""
	case ^Cut_Layer:
		return v.ancestor.name
	case Tile_Layer_Transformed:
		return tile_layer_name(v.base)
	}
	return ""
}

// The units across the tile of the layer as encoded; its features'
// geometry is in `mln_style.EXTENT`'s.
@(private, require_results)
tile_layer_extent :: proc(self: ^Tile_Layer) -> u32 {
	switch &v in self {
	case Tile_Layer_Mvt:
		when FEATURE_MVT {
			return mvt_layer_extent(&v.layer)
		}
	case Tile_Layer_Mlt:
		when FEATURE_MLT {
			return mlt_layer_extent(v.layer)
		}
	case Tile_Layer_Features, ^Cut_Layer:
		return u32(mln_style.EXTENT)
	case Tile_Layer_Transformed:
		return tile_layer_extent(v.base)
	}
	return 0
}

// The number of features.
@(require_results)
tile_layer_len :: proc(self: ^Tile_Layer) -> int {
	switch &v in self {
	case Tile_Layer_Mvt:
		when FEATURE_MVT {
			return mvt_layer_len(&v.layer)
		}
	case Tile_Layer_Mlt:
		when FEATURE_MLT {
			return mlt_layer_len(v.layer)
		}
	case Tile_Layer_Features:
		return len(v.features)
	case ^Cut_Layer:
		return len(v.ancestor_indices)
	case Tile_Layer_Transformed:
		return tile_layer_len(v.base)
	}
	return 0
}

@(require_results)
tile_layer_is_empty :: proc(self: ^Tile_Layer) -> bool {
	return tile_layer_len(self) == 0
}

// For a layer cut from an ancestor's, the ancestor's layer, which holds
// each feature whole. Forwarded for transformed layers so untouched
// features keep ancestor-based placement; callers check
// `tile_layer_is_feature_edited` before using ancestor geometry. Borrows the
// layer.
@(require_results)
tile_layer_uncut :: proc(self: ^Tile_Layer) -> (uncut: Uncut, ok: bool) {
	switch &v in self {
	case ^Cut_Layer:
		return {layer = v}, true
	case Tile_Layer_Transformed:
		return tile_layer_uncut(v.base)
	case Tile_Layer_Mvt, Tile_Layer_Mlt, Tile_Layer_Features:
	}
	return
}

// The feature at `index`. Fails past the end, and for a feature that
// can't be decoded or whose properties are malformed, so that reading
// the feature's values can't fail. The error lives in temp memory.
//
// The feature borrows the layer, which must not move while it lives. What it
// owns comes from `allocator`; free it with `tile_data_feature_destroy`.
tile_layer_feature :: proc(
	self: ^Tile_Layer,
	index: int,
	allocator := context.allocator,
) -> (
	feature: Tile_Data_Feature,
	err: Tile_Error,
) {
	// How many of `whole` come before `index`: those for which `less` answers
	// `.Less`.
	partition_point :: proc(
		whole: []Whole_Polygon,
		index: int,
		less: proc(item: Whole_Polygon, index: int) -> slice.Ordering,
	) -> int {
		first, _ := support.binary_search_by(whole, index, less)
		return first
	}
	result := Tile_Data_Feature {
		geometry_tile_feature = {vtable = &tile_data_feature_vtable},
	}
	switch &v in self {
	case Tile_Layer_Mvt:
		when FEATURE_MVT {
			mvt := mvt_layer_feature(&v.layer, index, allocator) or_return
			result.variant = Tile_Data_Feature_Mvt{mvt, v.id_property}
		}
	case Tile_Layer_Mlt:
		when FEATURE_MLT {
			mlt := mlt_layer_feature(v.layer, index) or_return
			result.variant = Tile_Data_Feature_Mlt{mlt, v.id_property}
		}
	case Tile_Layer_Features:
		if index < 0 || index >= len(v.features) {
			return {}, tile_error_out_of_range(index, len(v.features))
		}
		start := partition_point(v.whole_polygons, index, proc(item: Whole_Polygon, index: int) -> slice.Ordering {
			return .Less if int(item.feature) < index else .Greater
		})
		whole := v.whole_polygons[start:]
		end := partition_point(whole, index, proc(item: Whole_Polygon, index: int) -> slice.Ordering {
			return .Less if int(item.feature) == index else .Greater
		})
		heights: ^mln_style.Heights
		if len(v.heights) > 0 {
			if index >= len(v.heights) || v.heights[index].mode != v.heights[0].mode {
				return {}, tile_error_geometry("inconsistent feature heights in tile layer")
			}
			heights = &v.heights[index]
		}
		distances: Maybe(mln_style.Line_Distances)
		if index < len(v.line_distances) {
			distances = v.line_distances[index]
		}
		result.variant = Tile_Data_Feature_Features{&v.features[index], whole[:end], heights, distances}
	case ^Cut_Layer:
		if count := len(v.ancestor_indices); index < 0 || index >= count {
			return {}, tile_error_out_of_range(index, count)
		}
		result.variant = Tile_Data_Feature_Cut{cut_layer_ancestor_feature(v, index), v, index}
	case Tile_Layer_Transformed:
		base := tile_layer_feature(v.base, index, allocator) or_return
		result.variant = Tile_Data_Feature_Transformed {
			feature   = new_clone(base, allocator),
			edit      = transformed_features_get(v.edits, index),
			allocator = allocator,
		}
	}
	return result, nil
}

// The features in groups whose members have the same geometry type and
// the same values under each of `keys` (or lack each alike), so that an
// expression reading only those of a feature gives every member the
// same result. Not ok if the layer can't group them cheaply, or nearly
// every feature would be a group of its own. Returns memory from `allocator`;
// free it with `feature_groups_destroy`.
@(private, require_results)
tile_layer_group_features :: proc(
	self: ^Tile_Layer,
	keys: []string,
	allocator := context.allocator,
) -> (
	groups: Feature_Groups,
	ok: bool,
) {
	switch &v in self {
	case Tile_Layer_Mvt:
		when FEATURE_MVT {
			return mvt_layer_group_features(&v.layer, keys, allocator)
		}
	case Tile_Layer_Mlt:
		when FEATURE_MLT {
			return mlt_layer_group_features(v.layer, keys, allocator)
		}
	case ^Cut_Layer:
		return cut_layer_group_features(v, keys, allocator)
	case Tile_Layer_Features, Tile_Layer_Transformed:
	}
	return
}

// `tile_layer_group_features`.
//
// Free it with `feature_groups_destroy`.
Feature_Groups :: struct {
	// Each group's first feature; groups are numbered in feature order.
	first:   [dynamic]int, // Owned.
	// Start index in `members` for each group, plus the number of members at
	// the end: group `g`'s features are the members
	// `offsets[g]..<offsets[g + 1]`, in ascending feature order.
	offsets: [dynamic]u32, // Owned.
	members: ^support.Shared_Slice(u32), // Strong; nil for none.
	// Total feature count in the layer.
	len:     int `debug:"len"`,
}

// A copy that shares the members. Returns memory from `allocator`; free it with
// `feature_groups_destroy`.
@(require_results)
feature_groups_clone :: proc(self: ^Feature_Groups, allocator := context.allocator) -> Feature_Groups {
	return {
		first = slice.clone_to_dynamic(self.first[:], allocator),
		offsets = slice.clone_to_dynamic(self.offsets[:], allocator),
		members = support.arc_clone(self.members),
		len = self.len,
	}
}

feature_groups_destroy :: proc(self: ^Feature_Groups) {
	delete(self.first)
	delete(self.offsets)
	support.arc_release(self.members)
	self^ = {}
}

// The members are compared by value.
@(require_results)
feature_groups_equal :: proc(a, b: ^Feature_Groups) -> bool {
	return(
		slice.equal(a.first[:], b.first[:]) &&
		slice.equal(a.offsets[:], b.offsets[:]) &&
		slice.equal(support.shared_slice_items(a.members), support.shared_slice_items(b.members)) &&
		a.len == b.len \
	)
}

// Packs per-feature group assignments into CSR-style per-group member
// slices, preserving ascending feature order within each group. Takes
// ownership of `first`. Returns memory from `allocator`; free it with
// `feature_groups_destroy`.
@(private, require_results)
feature_groups_from_assignments :: proc(
	of_feature: []u32,
	first: [dynamic]int,
	allocator := context.allocator,
) -> Feature_Groups {
	group_count := len(first)
	offsets := make([dynamic]u32, group_count + 1, allocator)
	for g in of_feature {
		offsets[int(g) + 1] += 1
	}
	for g in 1 ..= group_count {
		offsets[g] += offsets[g - 1]
	}
	members := make([]u32, len(of_feature), allocator)
	defer delete(members, allocator)
	stack_cursors: [64]u32
	heap_cursors: []u32
	defer delete(heap_cursors, allocator)
	cursors: []u32
	if group_count <= len(stack_cursors) {
		cursors = stack_cursors[:group_count]
	} else {
		heap_cursors = make([]u32, group_count, allocator)
		cursors = heap_cursors
	}
	copy(cursors, offsets[:group_count])
	for g, i in of_feature {
		slot := &cursors[g]
		members[slot^] = u32(i)
		slot^ += 1
	}
	return {
		first = first,
		offsets = offsets,
		members = support.shared_slice_create(members, nil, allocator),
		len = len(of_feature),
	}
}

// A feature of a `Tile_Layer`. Expressions and buckets read it as a
// `mln_style.Geometry_Tile_Feature`: pass `&feature.geometry_tile_feature`. An
// MVT or MLT feature has the property whose value is its id, if its source
// promotes one.
//
// Borrows its layer. Free it with `tile_data_feature_destroy`.
Tile_Data_Feature :: struct {
	geometry_tile_feature: mln_style.Geometry_Tile_Feature,
	variant:               union #no_nil {
		Tile_Data_Feature_Mvt,
		Tile_Data_Feature_Mlt,
		Tile_Data_Feature_Features,
		Tile_Data_Feature_Cut,
		Tile_Data_Feature_Transformed,
	},
}

Tile_Data_Feature_Mvt :: struct {
	feature:     Mvt_Feature, // Owned.
	id_property: Maybe(string), // Borrowed: valid while the data lives.
}

Tile_Data_Feature_Mlt :: struct {
	feature:     Mlt_Feature, // Borrowed: valid while the data lives.
	id_property: Maybe(string), // Borrowed: valid while the data lives.
}

// A feature with its source's whole polygons, heights and line distances.
Tile_Data_Feature_Features :: struct {
	feature:        ^Geo_Json_Feature, // Borrowed: valid while the data lives.
	whole_polygons: []Whole_Polygon, // Borrowed: valid while the data lives.
	heights:        ^mln_style.Heights, // Borrowed: valid while the data lives. May be nil.
	line_distances: Maybe(mln_style.Line_Distances),
}

// A feature of a cut layer.
Tile_Data_Feature_Cut :: struct {
	// The feature whole, which has its type, its id and its properties.
	feature: Ancestor_Feature,
	layer:   ^Cut_Layer, // Borrowed: valid while the layer lives.
	index:   int,
}

// A feature from a layer with active feature transforms, carrying an
// optional sparse edit. Suppresses whole polygons so an unedited
// neighbor tile cannot extrude a seam-crossing footprint back into a cut.
Tile_Data_Feature_Transformed :: struct {
	feature:   ^Tile_Data_Feature, // Owned.
	edit:      ^Feature_Edit, // Borrowed: valid while the layer lives. May be nil.
	allocator: runtime.Allocator, // `base`'s.
}

tile_data_feature_destroy :: proc(self: ^Tile_Data_Feature) {
	switch &v in self.variant {
	case Tile_Data_Feature_Mvt:
		when FEATURE_MVT {
			mvt_feature_destroy(&v.feature)
		}
	case Tile_Data_Feature_Mlt, Tile_Data_Feature_Features, Tile_Data_Feature_Cut:
	case Tile_Data_Feature_Transformed:
		if v.feature != nil {
			tile_data_feature_destroy(v.feature)
			free(v.feature, v.allocator)
		}
	}
	self^ = {}
}

// The feature's lines or rings, decoded, or borrowed if it holds them decoded.
// Fails for a geometry that can't be decoded. The result is borrowed from the
// feature, or in temp memory where it decodes them, as is the error.
tile_data_feature_geometry :: proc(
	self: ^Tile_Data_Feature,
) -> (
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	err: Tile_Error,
) {
	owned: mln_style.Tile_Feature_Geometry_Collection
	switch &v in self.variant {
	case Tile_Data_Feature_Mvt:
		when FEATURE_MVT {
			owned = mvt_feature_geometry(&v.feature, context.temp_allocator) or_return
		}
	case Tile_Data_Feature_Mlt:
		when FEATURE_MLT {
			owned = mlt_feature_geometry(&v.feature, context.temp_allocator) or_return
		}
	case Tile_Data_Feature_Features:
		owned = tile_data_feature_features_geometry(&v, context.temp_allocator) or_return
	case Tile_Data_Feature_Cut:
		return cut_layer_geometry(v.layer, v.index), nil
	case Tile_Data_Feature_Transformed:
		if v.edit == nil {
			return tile_data_feature_geometry(v.feature)
		}
		switch &edit in v.edit {
		case Feature_Edit_Dropped:
			owned = mln_style.tile_feature_geometry_collection_make(context.temp_allocator)
		case Feature_Edit_Geometry:
			return &edit.rings, nil
		}
	}
	return new_clone(owned, context.temp_allocator), nil
}

// The feature's lines or rings with a copy of its heights. Returns memory from
// `allocator`.
@(private = "file", require_results)
tile_data_feature_features_geometry :: proc(
	self: ^Tile_Data_Feature_Features,
	allocator: runtime.Allocator,
) -> (
	geometry: mln_style.Tile_Feature_Geometry_Collection,
	err: Tile_Error,
) {
	feature_geometry, _ := &self.feature.geometry.?
	geometry = mln_style.to_geometry_collection(feature_geometry, allocator)
	if self.heights != nil {
		heights := mln_style.heights_clone(self.heights, allocator)
		set_err := mln_style.tile_feature_geometry_collection_set_heights(&geometry, heights)
		if set_err != nil {
			mln_style.tile_feature_geometry_collection_destroy(&geometry)
			return {}, tile_error_geometry(set_err.message)
		}
	}
	return geometry, nil
}

// As `tile_data_feature_geometry`, for a caller that keeps the geometry.
// Returns memory from `allocator`; free it with
// `mln_style.tile_feature_geometry_collection_destroy`. The error lives in temp
// memory.
@(require_results)
tile_data_feature_owned_geometry :: proc(
	self: ^Tile_Data_Feature,
	allocator := context.allocator,
) -> (
	geometry: mln_style.Tile_Feature_Geometry_Collection,
	err: Tile_Error,
) {
	switch &v in self.variant {
	case Tile_Data_Feature_Mvt:
		when FEATURE_MVT {
			return mvt_feature_geometry(&v.feature, allocator)
		}
	case Tile_Data_Feature_Mlt:
		when FEATURE_MLT {
			return mlt_feature_geometry(&v.feature, allocator)
		}
	case Tile_Data_Feature_Features:
		return tile_data_feature_features_geometry(&v, allocator)
	case Tile_Data_Feature_Transformed:
		if v.edit == nil {
			return tile_data_feature_owned_geometry(v.feature, allocator)
		}
	case Tile_Data_Feature_Cut:
	}
	borrowed := tile_data_feature_geometry(self) or_return
	return mln_style.tile_feature_geometry_collection_clone(borrowed, allocator), nil
}

@(private = "file", rodata)
tile_data_feature_vtable := mln_style.Geometry_Tile_Feature_VTable {
	feature_type   = tile_data_feature_feature_type,
	value_ref      = tile_data_feature_value_ref,
	properties     = tile_data_feature_properties,
	own_properties = tile_data_feature_own_properties,
	id             = tile_data_feature_id,
	geometries     = tile_data_feature_geometries,
	line_distances = tile_data_feature_line_distances,
	whole_polygons = tile_data_feature_whole_polygons,
}

@(private = "file")
tile_data_feature_feature_type :: proc(f: ^mln_style.Geometry_Tile_Feature) -> mln_style.Feature_Type {
	self := container_of(f, Tile_Data_Feature, "geometry_tile_feature")
	switch &v in self.variant {
	case Tile_Data_Feature_Mvt:
		when FEATURE_MVT {
			return mvt_feature_feature_type(&v.feature)
		}
	case Tile_Data_Feature_Mlt:
		when FEATURE_MLT {
			return mlt_feature_feature_type(&v.feature)
		}
	case Tile_Data_Feature_Features:
		geometry, _ := &v.feature.geometry.?
		return mln_style.to_feature_type(geometry)
	case Tile_Data_Feature_Cut:
		return mln_style.geometry_tile_feature_feature_type(&v.feature.geometry_tile_feature)
	case Tile_Data_Feature_Transformed:
		if v.edit == nil {
			return mln_style.geometry_tile_feature_feature_type(&v.feature.geometry_tile_feature)
		}
		switch &edit in v.edit {
		case Feature_Edit_Dropped:
			return .Unknown
		case Feature_Edit_Geometry:
			return edit.feature_type
		}
	}
	return {}
}

@(private = "file")
tile_data_feature_value_ref :: proc(
	f: ^mln_style.Geometry_Tile_Feature,
	key: string,
) -> (
	value: mln_style.Value_Ref,
	ok: bool,
) {
	self := container_of(f, Tile_Data_Feature, "geometry_tile_feature")
	switch &v in self.variant {
	case Tile_Data_Feature_Mvt:
		when FEATURE_MVT {
			return mvt_feature_value_ref(&v.feature, key)
		}
	case Tile_Data_Feature_Mlt:
		when FEATURE_MLT {
			return mlt_feature_value_ref(&v.feature, key)
		}
	case Tile_Data_Feature_Features:
		if v.feature.properties != nil {
			property := mln_style.sorted_map_get(&v.feature.properties.property_map, key) or_return
			return mln_style.value_ref_from_value(property), true
		}
	case Tile_Data_Feature_Cut:
		return mln_style.geometry_tile_feature_value_ref(&v.feature.geometry_tile_feature, key)
	case Tile_Data_Feature_Transformed:
		return mln_style.geometry_tile_feature_value_ref(&v.feature.geometry_tile_feature, key)
	}
	return
}

@(private = "file")
tile_data_feature_properties :: proc(f: ^mln_style.Geometry_Tile_Feature) -> ^mln_style.Property_Map {
	self := container_of(f, Tile_Data_Feature, "geometry_tile_feature")
	switch &v in self.variant {
	case Tile_Data_Feature_Mvt:
		when FEATURE_MVT {
			return new_clone(mvt_feature_properties(&v.feature, context.temp_allocator), context.temp_allocator)
		}
	case Tile_Data_Feature_Mlt:
		when FEATURE_MLT {
			return new_clone(mlt_feature_properties(&v.feature, context.temp_allocator), context.temp_allocator)
		}
	case Tile_Data_Feature_Features:
		if v.feature.properties == nil {
			return new(mln_style.Property_Map, context.temp_allocator)
		}
		return &v.feature.properties.property_map
	case Tile_Data_Feature_Cut:
		return mln_style.geometry_tile_feature_properties(&v.feature.geometry_tile_feature)
	case Tile_Data_Feature_Transformed:
		return mln_style.geometry_tile_feature_properties(&v.feature.geometry_tile_feature)
	}
	return nil
}

@(private = "file")
tile_data_feature_own_properties :: proc(
	f: ^mln_style.Geometry_Tile_Feature,
	allocator: runtime.Allocator,
) -> mln_style.Property_Map {
	self := container_of(f, Tile_Data_Feature, "geometry_tile_feature")
	switch &v in self.variant {
	case Tile_Data_Feature_Mvt:
		when FEATURE_MVT {
			return mvt_feature_properties(&v.feature, allocator)
		}
	case Tile_Data_Feature_Mlt:
		when FEATURE_MLT {
			return mlt_feature_properties(&v.feature, allocator)
		}
	case Tile_Data_Feature_Cut:
		return mln_style.geometry_tile_feature_own_properties(&v.feature.geometry_tile_feature, allocator)
	case Tile_Data_Feature_Transformed:
		return mln_style.geometry_tile_feature_own_properties(&v.feature.geometry_tile_feature, allocator)
	case Tile_Data_Feature_Features:
	}
	return mln_style.value_object_clone(tile_data_feature_properties(f), allocator)
}

@(private = "file")
tile_data_feature_id :: proc(
	f: ^mln_style.Geometry_Tile_Feature,
	allocator: runtime.Allocator,
) -> mln_style.Identifier {
	// The id that the value of `property` makes.
	promoted :: proc(
		f: ^mln_style.Geometry_Tile_Feature,
		property: string,
		allocator: runtime.Allocator,
	) -> mln_style.Identifier {
		value, ok := mln_style.geometry_tile_feature_value_ref(f, property)
		if !ok {
			return mln_style.identifier_promoted(nil, allocator)
		}
		owned: mln_style.Feature_Value
		if text, is_text := value.(string); is_text {
			// Borrowed: `identifier_promoted` makes the one copy.
			owned = text
		} else {
			owned = mln_style.feature_value_from_value_ref(value, context.temp_allocator)
		}
		return mln_style.identifier_promoted(&owned, allocator)
	}

	self := container_of(f, Tile_Data_Feature, "geometry_tile_feature")
	switch &v in self.variant {
	case Tile_Data_Feature_Mvt:
		when FEATURE_MVT {
			if property, ok := v.id_property.?; ok {
				return promoted(f, property, allocator)
			}
			return mvt_feature_id(&v.feature)
		}
	case Tile_Data_Feature_Mlt:
		when FEATURE_MLT {
			if property, ok := v.id_property.?; ok {
				return promoted(f, property, allocator)
			}
			return mlt_feature_id(&v.feature)
		}
	case Tile_Data_Feature_Features:
		return mln_style.identifier_clone(&v.feature.id, allocator)
	case Tile_Data_Feature_Cut:
		return mln_style.geometry_tile_feature_id(&v.feature.geometry_tile_feature, allocator)
	case Tile_Data_Feature_Transformed:
		return mln_style.geometry_tile_feature_id(&v.feature.geometry_tile_feature, allocator)
	}
	return {}
}

@(private = "file")
tile_data_feature_geometries :: proc(
	f: ^mln_style.Geometry_Tile_Feature,
) -> (
	geometries: ^mln_style.Tile_Feature_Geometry_Collection,
	err: mln_style.Error,
) {
	geometry, geometry_err := tile_data_feature_geometry(container_of(f, Tile_Data_Feature, "geometry_tile_feature"))
	error_from_tile_error(geometry_err) or_return
	return geometry, nil
}

@(private = "file")
tile_data_feature_line_distances :: proc(f: ^mln_style.Geometry_Tile_Feature) -> Maybe(mln_style.Line_Distances) {
	self := container_of(f, Tile_Data_Feature, "geometry_tile_feature")
	switch &v in self.variant {
	case Tile_Data_Feature_Features:
		return v.line_distances
	case Tile_Data_Feature_Transformed:
		if v.edit == nil {
			return mln_style.geometry_tile_feature_line_distances(&v.feature.geometry_tile_feature)
		}
	case Tile_Data_Feature_Mvt, Tile_Data_Feature_Mlt, Tile_Data_Feature_Cut:
	}
	return nil
}

@(private = "file")
tile_data_feature_whole_polygons :: proc(
	f: ^mln_style.Geometry_Tile_Feature,
) -> ^mln_style.Tile_Feature_Geometry_Collection {
	self := container_of(f, Tile_Data_Feature, "geometry_tile_feature")
	switch &v in self.variant {
	case Tile_Data_Feature_Mvt, Tile_Data_Feature_Mlt, Tile_Data_Feature_Transformed:
	case Tile_Data_Feature_Features:
		if polygons, ok := with_whole_polygons(v.feature, v.whole_polygons, context.temp_allocator); ok {
			return new_clone(polygons, context.temp_allocator)
		}
	case Tile_Data_Feature_Cut:
		return cut_layer_whole_polygons(v.layer, v.index)
	}
	return nil
}

// The geometry of `feature` with each of `whole`, the polygons that its
// tile holds whole beside its part of them, in place of that part; not
// ok if there are none. Returns memory from `allocator`; free it with
// `mln_style.tile_feature_geometry_collection_destroy`.
@(private = "file", require_results)
with_whole_polygons :: proc(
	feature: ^Geo_Json_Feature,
	whole: []Whole_Polygon,
	allocator := context.allocator,
) -> (
	whole_polygons: mln_style.Tile_Feature_Geometry_Collection,
	ok: bool,
) {
	geometry := (&feature.geometry.?) or_return
	parts: []geo_types.Polygon(i16)
	#partial switch &v in geometry {
	case geo_types.Polygon(i16):
		parts = slice.from_ptr(&v, 1)
	case geo_types.Multi_Polygon(i16):
		parts = v.polygons[:]
	case:
		return {}, false
	}
	if len(whole) == 0 {
		return {}, false
	}
	// Borrows the tile's polygons, for the conversion only.
	polygons := make([dynamic]geo_types.Polygon(i16), 0, len(parts), allocator)
	defer delete(polygons)
	for part, index in parts {
		polygon := part
		for candidate in whole {
			if int(candidate.part) == index {
				polygon = candidate.polygon
				break
			}
		}
		append(&polygons, polygon)
	}
	multi_polygon := geo_types.Geometry(i16)(geo_types.Multi_Polygon(i16){polygons})
	return mln_style.to_geometry_collection(&multi_polygon, allocator), true
}

// impl(Wire)
tile_tile_data_write :: proc(self: ^Tile_Tile_Data, w: ^mln_wire.Writer) {
	switch &v in self {
	case ^Mvt_Tile:
		when FEATURE_MVT {
			mln_wire.writer_push(w, 0)
			promote_id_write(v.promote_id, w)
			mln_wire.shared_bytes_write(&v.bytes, w)
		}
	case ^Mlt_Tile:
		when FEATURE_MLT {
			mln_wire.writer_push(w, 1)
			promote_id_write(v.promote_id, w)
			mln_wire.shared_bytes_write(&v.bytes, w)
		}
	case ^Shared_Geo_Json_Features:
		mln_wire.writer_push(w, 2)
		geo_json_features_write(v, w)
	case ^Feature_Parts:
		mln_wire.writer_push(w, 4)
		geo_json_features_write(v.features, w)
		len_ := len(v.whole_polygons)
		mln_wire.int_write(&len_, w)
		for &whole in v.whole_polygons {
			whole_polygon_write(&whole, w)
		}
		len_ = len(v.heights)
		mln_wire.int_write(&len_, w)
		for &heights in v.heights {
			mln_style.heights_write(&heights, w)
		}
		len_ = len(v.line_distances)
		mln_wire.int_write(&len_, w)
		for &distances in v.line_distances {
			clipped, is_clipped := &distances.?
			mln_wire.bool_write(&is_clipped, w)
			if is_clipped {
				mln_style.line_distances_write(clipped, w)
			}
		}
	case ^Cut_Data:
		mln_wire.writer_push(w, 3)
		cut_data_write(v, w)
	}
}

// `promote_id` may be nil.
@(private = "file")
promote_id_write :: proc(promote_id: ^mln_style.Shared_Promote_Id, w: ^mln_wire.Writer) {
	if promote_id == nil {
		mln_wire.writer_push(w, 0)
		return
	}
	mln_wire.writer_push(w, 1)
	mln_style.promote_id_write(&promote_id.promote_id, w)
}

// Reads what `promote_id_write` wrote: a strong reference from
// `context.allocator`, or nil.
@(private = "file")
promote_id_read :: proc(r: ^mln_wire.Reader) -> (promote_id: ^mln_style.Shared_Promote_Id, ok: bool) {
	switch mln_wire.reader_byte(r) or_return {
	case 0:
		return nil, true
	case 1:
		value := mln_style.promote_id_read(mln_style.Promote_Id, r) or_return
		destroy :: proc(self: ^mln_style.Shared_Promote_Id) {
			mln_style.promote_id_destroy(&self.promote_id, self.allocator)
		}
		return support.arc_create(mln_style.Shared_Promote_Id{promote_id = value}, destroy), true
	case:
		mln_wire.reader_fail(r, "invalid option")
	}
	return
}

// Reads the whole polygons of a `Feature_Parts`.
@(private = "file")
whole_polygons_read :: proc(r: ^mln_wire.Reader) -> (whole_polygons: [dynamic]Whole_Polygon, ok: bool) {
	len_ := mln_wire.reader_length_of(r, Whole_Polygon) or_return
	items := make([dynamic]Whole_Polygon, 0, len_)
	defer if !ok {
		support.destroy_list(&items, whole_polygon_destroy)
	}
	for _ in 0 ..< len_ {
		append(&items, whole_polygon_read(Whole_Polygon, r) or_return)
	}
	return items, true
}

// Reads the heights of a `Feature_Parts`.
@(private = "file")
heights_list_read :: proc(r: ^mln_wire.Reader) -> (list: [dynamic]mln_style.Heights, ok: bool) {
	len_ := mln_wire.reader_length_of(r, mln_style.Heights) or_return
	items := make([dynamic]mln_style.Heights, 0, len_)
	defer if !ok {
		support.destroy_list(&items, mln_style.heights_destroy)
	}
	for _ in 0 ..< len_ {
		append(&items, mln_style.heights_read(mln_style.Heights, r) or_return)
	}
	return items, true
}

// Reads the line distances of a `Feature_Parts`.
@(private = "file")
line_distances_read :: proc(r: ^mln_wire.Reader) -> (list: [dynamic]Maybe(mln_style.Line_Distances), ok: bool) {
	len_ := mln_wire.reader_length_of(r, Maybe(mln_style.Line_Distances)) or_return
	items := make([dynamic]Maybe(mln_style.Line_Distances), 0, len_)
	defer if !ok {
		delete(items)
	}
	for _ in 0 ..< len_ {
		distances: Maybe(mln_style.Line_Distances)
		if mln_wire.bool_read(bool, r) or_return {
			distances = mln_style.line_distances_read(mln_style.Line_Distances, r) or_return
		}
		append(&items, distances)
	}
	return items, true
}

// What the data owns comes from `context.allocator`; free it with
// `tile_tile_data_destroy`.
// impl(Wire)
tile_tile_data_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Tile_Tile_Data {
	switch mln_wire.reader_byte(r) or_return {
	case 0:
		when FEATURE_MVT {
			promote_id := promote_id_read(r) or_return
			defer if !ok {
				support.arc_release(promote_id)
			}
			bytes_ := mln_wire.shared_bytes_read(^mln_wire.Shared_Bytes, r) or_return
			return mvt_tile_with_promote_id(bytes_, promote_id), true
		} else {
			mln_wire.reader_fail_tag(r)
		}
	case 1:
		when FEATURE_MLT {
			promote_id := promote_id_read(r) or_return
			defer if !ok {
				support.arc_release(promote_id)
			}
			bytes_ := mln_wire.shared_bytes_read(^mln_wire.Shared_Bytes, r) or_return
			return mlt_tile_with_promote_id(bytes_, promote_id), true
		} else {
			mln_wire.reader_fail_tag(r)
		}
	case 2:
		return geo_json_features_read(r) or_return, true
	case 3:
		return support.arc_create(cut_data_read(r) or_return, cut_data_destroy), true
	case 4:
		parts: Feature_Parts
		defer if !ok {
			feature_parts_destroy(&parts)
		}
		parts.features = geo_json_features_read(r) or_return
		parts.whole_polygons = whole_polygons_read(r) or_return
		parts.heights = heights_list_read(r) or_return
		if len(parts.heights) > 0 && len(parts.heights) != len(geo_json_features_items(parts.features)) {
			mln_wire.reader_fail(r, "invalid GeoJSON height count")
			return
		}
		parts.line_distances = line_distances_read(r) or_return
		if len(parts.line_distances) > len(geo_json_features_items(parts.features)) {
			mln_wire.reader_fail(r, "invalid GeoJSON line distance count")
			return
		}
		return support.arc_create(parts, feature_parts_destroy), true
	case:
		mln_wire.reader_fail_tag(r)
	}
	return
}
