package mln_third_party_mlt_core

// A layer written one feature at a time into columns, then encoded without building a
// `Tile_Layer` or any value per feature.

import "base:runtime"
import "core:slice"

import "mln:support"

// A layer written feature by feature, straight from borrowed values, and encoded exactly as the
// same features in a `Tile_Layer` would be.
//
// Names and string values are borrowed until the writer is reset or destroyed.
// `layer_writer_reset` keeps the buffers for the next layer.
// A `Property_Key` means nothing after `layer_writer_reset`.
//
// Free with `layer_writer_destroy`.
//
// ```odin
// layer := layer_writer_make("pois", 4096) or_return
// defer layer_writer_destroy(&layer)
// name := layer_writer_add_property(&layer, "name", .Str) or_return
// feature := layer_writer_feature(&layer, .Point)
// defer feature_writer_destroy(&feature)
// feature_writer_id(&feature, 1)
// feature_writer_points(&feature, {{x = 10, y = 20}}) or_return
// feature_writer_property(&feature, name, "Cafe") or_return
// feature_writer_finish(&feature) or_return
// mlt := layer_writer_encode(&layer, encoder_config_from_profile(Profile_Native(.Cellular4_G))) or_return
// ```
Layer_Writer :: struct {
	name:           string, // Borrowed: valid until the writer is reset or destroyed.
	extent:         Extent,
	property_names: [dynamic]string, // Owned; each name borrowed until the writer is reset or destroyed.
	property_kinds: [dynamic]Prop_Kind, // Owned.
	columns:        [dynamic]Layer_Writer_Column, // Owned.
	// Columns of an earlier layer, kept for their buffers.
	spare_columns:  [dynamic]Layer_Writer_Column, // Owned.
	ids:            [dynamic]Maybe(u64), // Owned.
	geometry:       Geometries, // Owned.
	allocator:      runtime.Allocator,
}

// One value or none per feature. Strings are kept as references, and every other kind as the
// bits of its value.
@(private = "file")
Layer_Writer_Column :: struct {
	kind:    Prop_Kind,
	values:  Column_Values, // Owned.
	// Whether each feature has a value.
	present: [dynamic]bool, // Owned.
}

@(private = "file")
Column_Values :: union #no_nil {
	// The bits of scalars.
	[dynamic]u64,
	// Each borrowed until the writer is reset or destroyed.
	[dynamic]string,
}

@(private = "file", require_results)
column_values_make :: proc(kind: Prop_Kind, allocator := context.allocator) -> Column_Values {
	if kind == .Str {
		return make([dynamic]string, allocator)
	}
	return make([dynamic]u64, allocator)
}

@(private = "file")
column_values_destroy :: proc(self: ^Column_Values) {
	switch v in self {
	case [dynamic]u64:
		delete(v)
	case [dynamic]string:
		delete(v)
	}
	self^ = [dynamic]u64{}
}

// Empties the values and makes them hold values of `kind`.
//
// A new array comes from `allocator`.
@(private = "file")
column_values_restart :: proc(self: ^Column_Values, kind: Prop_Kind, allocator := context.allocator) {
	column_values_truncate(self, 0)
	_, strs := self.([dynamic]string)
	if (kind == .Str) != strs {
		column_values_destroy(self)
		self^ = column_values_make(kind, allocator)
	}
}

@(private = "file")
column_values_truncate :: proc(self: ^Column_Values, len_: int) {
	switch &v in self {
	case [dynamic]u64:
		resize(&v, min(len(v), len_))
	case [dynamic]string:
		resize(&v, min(len(v), len_))
	}
}

// Free with `layer_writer_column_destroy`.
@(private = "file", require_results)
layer_writer_column_make :: proc(kind: Prop_Kind, allocator := context.allocator) -> Layer_Writer_Column {
	return {kind = kind, values = column_values_make(kind, allocator), present = make([dynamic]bool, allocator)}
}

@(private = "file")
layer_writer_column_destroy :: proc(self: ^Layer_Writer_Column) {
	column_values_destroy(&self.values)
	delete(self.present)
	self^ = {}
}

// Empties the column and makes it hold values of `kind`.
//
// A new array comes from `allocator`.
@(private = "file")
layer_writer_column_restart :: proc(self: ^Layer_Writer_Column, kind: Prop_Kind, allocator := context.allocator) {
	self.kind = kind
	column_values_restart(&self.values, kind, allocator)
	clear(&self.present)
}

// Makes the column hold exactly `len_` features, the ones it had or none.
@(private = "file")
layer_writer_column_resize :: proc(self: ^Layer_Writer_Column, len_: int) {
	switch &v in self.values {
	case [dynamic]u64:
		resize_amortized(&v, len_)
	case [dynamic]string:
		resize_amortized(&v, len_)
	}
	resize_amortized(&self.present, len_)
}

// The builtin `resize` makes the capacity `len_` exactly, so a column that grows
// one feature at a time would move at every feature.
@(private = "file")
resize_amortized :: proc(v: ^[dynamic]$T, len_: int) {
	if len_ > cap(v) {
		reserve(v, max(len_, 2 * cap(v)))
	}
	resize(v, len_)
}

// Sets the value of `feature`, replacing the one it already has.
//
// Asserts that `value` is of the column's kind, which the writer checked.
@(private = "file")
layer_writer_column_set :: proc(self: ^Layer_Writer_Column, feature: int, value: Prop_Value_Ref) {
	if feature >= len(self.present) {
		layer_writer_column_resize(self, feature + 1)
	}
	bits_, text := scalar_bits(value)
	switch &v in self.values {
	case [dynamic]u64:
		assert(text == nil, "the writer checked the value is of the column's kind")
		v[feature] = bits_
	case [dynamic]string:
		s, ok := text.?
		assert(ok, "the writer checked the value is of the column's kind")
		v[feature] = s
	}
	self.present[feature] = true
}

// Drops every feature from `len_` on.
@(private = "file")
layer_writer_column_truncate :: proc(self: ^Layer_Writer_Column, len_: int) {
	column_values_truncate(&self.values, len_)
	resize(&self.present, min(len(self.present), len_))
}

@(private = "file", require_results)
layer_writer_column_get :: proc(self: ^Layer_Writer_Column, feature: int) -> (value: Prop_Value_Ref, ok: bool) {
	if !self.present[feature] {
		return
	}
	switch v in self.values {
	case [dynamic]u64:
		return value_of_bits(self.kind, v[feature])
	case [dynamic]string:
		return Prop_Value_Ref(v[feature]), true
	}
	return
}

// Every feature's geometry as groups of parts of coordinates, each level holding the cumulative
// end of its children.
//
// Free with `geometries_destroy`.
@(private = "file")
Geometries :: struct {
	types:        [dynamic]Geometry_Type, // Owned.
	feature_ends: [dynamic]u32, // Owned.
	group_ends:   [dynamic]u32, // Owned.
	part_ends:    [dynamic]u32, // Owned.
	coords:       [dynamic][2]i32, // Owned.
}

// Borrows `name`. Returns memory from `allocator`; free it with
// `layer_writer_destroy`.
layer_writer_make :: proc(
	name: string,
	extent: u32,
	allocator := context.allocator,
) -> (
	writer: Layer_Writer,
	err: Mlt_Error,
) {
	validate_layer_name(name) or_return
	extent_ := extent_make(extent) or_return
	return {
			name = name,
			extent = extent_,
			property_names = make([dynamic]string, allocator),
			property_kinds = make([dynamic]Prop_Kind, allocator),
			columns = make([dynamic]Layer_Writer_Column, allocator),
			spare_columns = make([dynamic]Layer_Writer_Column, allocator),
			ids = make([dynamic]Maybe(u64), allocator),
			geometry = geometries_default(allocator),
			allocator = allocator,
		},
		nil
}

layer_writer_destroy :: proc(self: ^Layer_Writer) {
	delete(self.property_names)
	delete(self.property_kinds)
	support.destroy_list(&self.columns, layer_writer_column_destroy)
	support.destroy_list(&self.spare_columns, layer_writer_column_destroy)
	delete(self.ids)
	geometries_destroy(&self.geometry)
	self^ = {}
}

// Starts over as an empty layer, keeping the buffers of this one.
//
// Borrows `name`.
layer_writer_reset :: proc(self: ^Layer_Writer, name: string, extent: u32) -> Mlt_Error {
	validate_layer_name(name) or_return
	self.extent = extent_make(extent) or_return
	self.name = name
	clear(&self.property_kinds)
	clear(&self.property_names)
	append(&self.spare_columns, ..self.columns[:])
	clear(&self.columns)
	clear(&self.ids)
	geometries_clear(&self.geometry)
	return nil
}

// Every column name in use, with the kind of column that holds it. In temp
// memory; borrows the names.
@(private = "file", require_results)
layer_writer_taken_names :: proc(self: ^Layer_Writer) -> []Reject_Taken_Name_Taken {
	taken := make([]Reject_Taken_Name_Taken, len(self.property_names), context.temp_allocator)
	for n, i in self.property_names {
		taken[i] = {n, .Property}
	}
	return taken
}

// Adds a property column, which the features written so far have no value in.
//
// Borrows `name`.
layer_writer_add_property :: proc(
	self: ^Layer_Writer,
	name: string,
	kind: Prop_Kind,
) -> (
	key: Property_Key,
	err: Mlt_Error,
) {
	reject_taken_name(name, .Property, layer_writer_taken_names(self)) or_return
	column: Layer_Writer_Column
	if len(self.spare_columns) > 0 {
		column = pop(&self.spare_columns)
	} else {
		column = layer_writer_column_make(kind, self.allocator)
	}
	layer_writer_column_restart(&column, kind, self.allocator)
	layer_writer_column_resize(&column, len(self.ids))
	append(&self.columns, column)
	append(&self.property_names, name)
	append(&self.property_kinds, kind)
	return Property_Key(len(self.property_names) - 1), nil
}

// Starts a feature of `geometry_type`. It joins the layer when `feature_writer_finish`
// succeeds, and is discarded otherwise.
//
// The feature borrows `self`, which starts no other feature until this one is
// finished or destroyed.
@(require_results)
layer_writer_feature :: proc(self: ^Layer_Writer, geometry_type: Geometry_Type) -> Feature_Writer {
	return {start = geometries_start(&self.geometry), layer = self, geometry_type = geometry_type}
}

// Encodes the layer as MLT, choosing every encoding as `tile_layer_encode` does.
//
// Returns memory from `allocator`; free it with `delete`.
layer_writer_encode :: proc(
	self: ^Layer_Writer,
	cfg: Encoder_Config,
	allocator := context.allocator,
) -> (
	bytes_: [dynamic]u8,
	err: Mlt_Error,
) {
	return encode_layer(self, cfg, allocator)
}

// A feature being written into a `Layer_Writer`.
//
// Call `feature_writer_finish` to add the feature to the layer, and
// `feature_writer_destroy` on every other path, which discards it.
Feature_Writer :: struct {
	layer:         ^Layer_Writer, // Borrowed: valid until the feature is finished or destroyed; nil after.
	geometry_type: Geometry_Type,
	id:            Maybe(u64),
	// Where this feature's geometry starts, to check its shape and to discard it.
	start:         Feature_Start,
	finished:      bool,
}

feature_writer_id :: proc(self: ^Feature_Writer, id: Maybe(u64)) {
	self.id = id
}

// Sets the feature's value in the `key` column, which must be of the value's kind.
//
// Borrows a string `value` until the layer is reset or destroyed.
feature_writer_property :: proc(self: ^Feature_Writer, key: Property_Key, value: Prop_Value_Ref) -> Mlt_Error {
	index := int(key)
	layer := self.layer
	if index < 0 || index >= len(layer.property_kinds) {
		return Mlt_Error_Unknown_Property{index = index, count = len(layer.property_kinds)}
	}
	expected := layer.property_kinds[index]
	actual := prop_value_ref_kind(value)
	if actual != expected {
		return Mlt_Error_Property_Kind_Mismatch{index = index, expected = expected, actual = actual}
	}
	layer_writer_column_set(&layer.columns[index], len(layer.ids), value)
	return nil
}

// Adds points to a `.Point` (which holds exactly one) or
// `.Multi_Point` feature.
feature_writer_points :: proc(self: ^Feature_Writer, coords: [][2]i32) -> Mlt_Error {
	feature_writer_check_family(self, .Points, "points") or_return
	geometry := &self.layer.geometry
	if len(geometry.group_ends) == self.start.groups {
		geometries_begin_group(geometry) or_return
		geometries_begin_part(geometry) or_return
	}
	return geometries_extend(geometry, coords)
}

// Adds a line to a `.Line_String` (which holds exactly one) or
// `.Multi_Line_String` feature.
feature_writer_line :: proc(self: ^Feature_Writer, coords: [][2]i32) -> Mlt_Error {
	feature_writer_check_family(self, .Lines, "lines") or_return
	geometry := &self.layer.geometry
	if len(geometry.group_ends) == self.start.groups {
		geometries_begin_group(geometry) or_return
	}
	geometries_begin_part(geometry) or_return
	return geometries_extend(geometry, coords)
}

// Starts a polygon of a `.Polygon` (which holds exactly one) or
// `.Multi_Polygon` feature with its exterior ring, which may be open or closed.
feature_writer_exterior_ring :: proc(self: ^Feature_Writer, coords: [][2]i32) -> Mlt_Error {
	feature_writer_check_family(self, .Polygons, "rings") or_return
	geometries_begin_group(&self.layer.geometry) or_return
	return feature_writer_ring(self, coords)
}

// Adds a hole to the polygon the last `feature_writer_exterior_ring` started, which may be open or
// closed.
feature_writer_hole :: proc(self: ^Feature_Writer, coords: [][2]i32) -> Mlt_Error {
	feature_writer_check_family(self, .Polygons, "rings") or_return
	if len(self.layer.geometry.group_ends) == self.start.groups {
		return Mlt_Error_Invalid_Feature_Geometry{self.geometry_type, "starts with a hole instead of an exterior ring"}
	}
	return feature_writer_ring(self, coords)
}

@(private = "file")
feature_writer_ring :: proc(self: ^Feature_Writer, coords: [][2]i32) -> Mlt_Error {
	geometry := &self.layer.geometry
	geometries_begin_part(geometry) or_return
	return geometries_extend(geometry, coords)
}

@(private = "file")
feature_writer_check_family :: proc(self: ^Feature_Writer, family: Family, what: string) -> Mlt_Error {
	if of, _ := family_of(self.geometry_type); of == family {
		return nil
	}
	return Mlt_Error_Invalid_Feature_Geometry{self.geometry_type, what}
}

// Adds the feature to the layer, or discards it if its geometry is not of its type.
//
// Either way `self` is done with, and `feature_writer_destroy` after it does
// nothing.
feature_writer_finish :: proc(self: ^Feature_Writer) -> Mlt_Error {
	defer feature_writer_destroy(self)
	layer := self.layer
	geometry := &layer.geometry
	invalid := ""
	family, multi := family_of(self.geometry_type)
	switch {
	case geometry_type_is_mesh(self.geometry_type):
		invalid = "has triangles, which a layer writer cannot take"
	case multi:
	case family == .Points:
		if len(geometry.coords) - self.start.coords != 1 {
			invalid = "needs exactly one point"
		}
	case family == .Lines:
		if len(geometry.part_ends) - self.start.parts != 1 {
			invalid = "needs exactly one line"
		}
	case family == .Polygons:
		if len(geometry.group_ends) - self.start.groups != 1 {
			invalid = "needs exactly one polygon"
		}
	}
	if invalid != "" {
		return Mlt_Error_Invalid_Feature_Geometry{self.geometry_type, invalid}
	}
	// The last step that can fail, since a discarded feature leaves its geometry types behind.
	geometries_finish_feature(geometry, self.geometry_type) or_return
	len_ := len(layer.ids) + 1
	for &column in layer.columns {
		layer_writer_column_resize(&column, len_)
	}
	append(&layer.ids, self.id)
	self.finished = true
	return nil
}

// Takes an unfinished feature's values and geometry back out of the layer. Does
// nothing once finished. Nil is allowed.
feature_writer_destroy :: proc(self: ^Feature_Writer) {
	if self == nil || self.layer == nil {
		return
	}
	layer := self.layer
	self.layer = nil
	if self.finished {
		return
	}
	feature := len(layer.ids)
	for &column in layer.columns {
		layer_writer_column_truncate(&column, feature)
	}
	geometries_rewind(&layer.geometry, self.start)
}

// The kind of parts a geometry type is made of, and whether it repeats them.
@(private = "file")
Family :: enum u8 {
	Points,
	Lines,
	Polygons,
}

// The family of `geometry_type`, and whether the type repeats its parts.
@(private = "file", require_results)
family_of :: proc(geometry_type: Geometry_Type) -> (family: Family, multi: bool) {
	switch geometry_type {
	case .Point:
		return .Points, false
	case .Multi_Point:
		return .Points, true
	case .Line_String:
		return .Lines, false
	case .Multi_Line_String:
		return .Lines, true
	case .Polygon:
		return .Polygons, false
	case .Multi_Polygon:
		return .Polygons, true
	case .Mesh:
		return .Points, true
	}
	return .Points, false
}

// How much of each `Geometries` level was in use when a feature started.
@(private = "file")
Feature_Start :: struct {
	groups: int,
	parts:  int,
	coords: int,
}

// Free with `geometries_destroy`.
@(private = "file", require_results)
geometries_default :: proc(allocator := context.allocator) -> Geometries {
	return {
		types = make([dynamic]Geometry_Type, allocator),
		feature_ends = make([dynamic]u32, allocator),
		group_ends = make([dynamic]u32, allocator),
		part_ends = make([dynamic]u32, allocator),
		coords = make([dynamic][2]i32, allocator),
	}
}

@(private = "file")
geometries_destroy :: proc(self: ^Geometries) {
	delete(self.types)
	delete(self.feature_ends)
	delete(self.group_ends)
	delete(self.part_ends)
	delete(self.coords)
	self^ = {}
}

@(private = "file")
geometries_clear :: proc(self: ^Geometries) {
	geometries_rewind(self, {})
	clear(&self.types)
	clear(&self.feature_ends)
}

@(private = "file", require_results)
geometries_start :: proc(self: ^Geometries) -> Feature_Start {
	return {groups = len(self.group_ends), parts = len(self.part_ends), coords = len(self.coords)}
}

@(private = "file")
geometries_rewind :: proc(self: ^Geometries, start: Feature_Start) {
	resize(&self.group_ends, min(len(self.group_ends), start.groups))
	resize(&self.part_ends, min(len(self.part_ends), start.parts))
	resize(&self.coords, min(len(self.coords), start.coords))
}

@(private = "file")
geometries_begin_group :: proc(self: ^Geometries) -> Mlt_Error {
	append(&self.group_ends, len32(len(self.part_ends)) or_return)
	return nil
}

// Only after `geometries_begin_group`.
@(private = "file")
geometries_begin_part :: proc(self: ^Geometries) -> Mlt_Error {
	append(&self.part_ends, len32(len(self.coords)) or_return)
	self.group_ends[len(self.group_ends) - 1] += 1
	return nil
}

// Only after `geometries_begin_part`.
@(private = "file")
geometries_extend :: proc(self: ^Geometries, coords: [][2]i32) -> Mlt_Error {
	append(&self.coords, ..coords)
	self.part_ends[len(self.part_ends) - 1] = len32(len(self.coords)) or_return
	return nil
}

@(private = "file")
geometries_finish_feature :: proc(self: ^Geometries, geometry_type: Geometry_Type) -> Mlt_Error {
	append(&self.feature_ends, len32(len(self.group_ends)) or_return)
	append(&self.types, geometry_type)
	return nil
}

@(private = "file", require_results)
geometries_groups :: proc(self: ^Geometries, feature: int) -> support.Range(int) {
	return item_range(self.feature_ends[:], feature)
}

// The parts of consecutive `groups`.
@(private = "file", require_results)
geometries_parts :: proc(self: ^Geometries, groups: support.Range(int)) -> support.Range(int) {
	if support.range_is_empty(groups) {
		return {}
	}
	return {item_range(self.group_ends[:], groups.start).start, int(self.group_ends[groups.end - 1])}
}

// Borrowed: valid until the layer is changed.
@(private = "file", require_results)
geometries_part :: proc(self: ^Geometries, part: int) -> [][2]i32 {
	range := item_range(self.part_ends[:], part)
	return self.coords[range.start:range.end]
}

// Borrowed: valid until the layer is changed.
@(private = "file", require_results)
geometries_feature_coords :: proc(self: ^Geometries, feature: int) -> [][2]i32 {
	parts := geometries_parts(self, geometries_groups(self, feature))
	if support.range_is_empty(parts) {
		return nil
	}
	return self.coords[item_range(self.part_ends[:], parts.start).start:self.part_ends[parts.end - 1]]
}

// impl(LayerSource)
@(private)
layer_writer_layer_source_feature_count :: proc(self: ^Layer_Writer) -> int {
	return len(self.ids)
}

// impl(LayerSource)
@(private)
layer_writer_property_count :: proc(self: ^Layer_Writer) -> int {
	return len(self.property_names)
}

// impl(LayerSource)
@(private)
layer_writer_property_name :: proc(self: ^Layer_Writer, column: int) -> string {
	return self.property_names[column]
}

// impl(LayerSource)
@(private)
layer_writer_property_kinds :: proc(self: ^Layer_Writer) -> []Prop_Kind {
	return self.property_kinds[:]
}

// impl(LayerSource)
@(private)
layer_writer_id :: proc(self: ^Layer_Writer, feature: int) -> Maybe(u64) {
	return self.ids[feature]
}

// impl(LayerSource)
@(private)
layer_writer_property :: proc(self: ^Layer_Writer, feature: int, column: int) -> (value: Prop_Value_Ref, ok: bool) {
	return layer_writer_column_get(&self.columns[column], feature)
}

// Every coordinate of every feature, in no particular order. Borrows the writer.
@(private)
Layer_Writer_Coords_Iter :: struct {
	coords: [][2]i32,
	pos:    int,
}

// impl(LayerSource)
@(private, require_results)
layer_writer_coords :: proc(self: ^Layer_Writer) -> Layer_Writer_Coords_Iter {
	return {coords = self.geometry.coords[:]}
}

// impl(LayerSource, coords_next)
@(private)
layer_writer_coords_next :: proc(it: ^Layer_Writer_Coords_Iter) -> (coord: [2]i32, ok: bool) {
	if it.pos >= len(it.coords) {
		return {}, false
	}
	coord = it.coords[it.pos]
	it.pos += 1
	return coord, true
}

// impl(LayerSource)
@(private)
layer_writer_first_coord :: proc(self: ^Layer_Writer, feature: int) -> (coord: [2]i32, ok: bool) {
	coords := geometries_feature_coords(&self.geometry, feature)
	return slice.get(coords, 0)
}

// impl(LayerSource)
@(private)
layer_writer_coord_count :: proc(self: ^Layer_Writer, feature: int) -> int {
	return len(geometries_feature_coords(&self.geometry, feature))
}

// impl(LayerSource)
@(private)
layer_writer_push_geometry :: proc(self: ^Layer_Writer, feature: int, values: ^Geometry_Stager) {
	rings_of :: proc(geometry: ^Geometries, parts: support.Range(int)) -> [][][2]i32 {
		out := make([][][2]i32, support.range_len(parts), context.temp_allocator)
		for &part, i in out {
			part = geometries_part(geometry, parts.start + i)
		}
		return out
	}
	geometry := &self.geometry
	groups := geometries_groups(geometry, feature)
	parts := geometries_parts(geometry, groups)
	switch geometry.types[feature] {
	case .Point:
		geometry_stager_point(values, geometries_feature_coords(geometry, feature)[0])
	case .Multi_Point:
		geometry_stager_multi_point(values, geometries_feature_coords(geometry, feature))
	case .Line_String:
		geometry_stager_line(values, geometries_part(geometry, parts.start))
	case .Multi_Line_String:
		geometry_stager_multi_line(values, rings_of(geometry, parts))
	case .Polygon:
		geometry_stager_polygon(values, rings_of(geometry, parts))
	case .Multi_Polygon:
		polygons := make([][][][2]i32, support.range_len(groups), context.temp_allocator)
		for &polygon, i in polygons {
			group := groups.start + i
			polygon = rings_of(geometry, geometries_parts(geometry, {group, group + 1}))
		}
		geometry_stager_multi_polygon(values, polygons)
	case .Mesh:
	// `feature_writer_finish` rejects meshes.
	}
}

// Borrows the writer's rings; the outer slices are from `allocator`.
//
// impl(LayerSource)
@(private, require_results)
layer_writer_polygons :: proc(self: ^Layer_Writer, feature: int, allocator := context.temp_allocator) -> [][][][2]i32 {
	geometry := &self.geometry
	// Each polygon is one group, whose parts are its rings.
	groups: support.Range(int)
	if family, _ := family_of(geometry.types[feature]); family == .Polygons {
		groups = geometries_groups(geometry, feature)
	}
	out := make([][][][2]i32, support.range_len(groups), allocator)
	for &polygon, i in out {
		group := groups.start + i
		parts := geometries_parts(geometry, {group, group + 1})
		polygon = make([][][2]i32, support.range_len(parts), allocator)
		for &ring, r in polygon {
			ring = geometries_part(geometry, parts.start + r)
		}
	}
	return out
}

// The bits of a scalar `value`, or its text.
@(private = "file", require_results)
scalar_bits :: proc(value: Prop_Value_Ref) -> (bits_: u64, text: Maybe(string)) {
	switch v in value {
	case bool:
		return u64(v), nil
	case i8:
		return u64(i64(v)), nil
	case u8:
		return u64(v), nil
	case i32:
		return u64(i64(v)), nil
	case u32:
		return u64(v), nil
	case i64:
		return u64(v), nil
	case u64:
		return v, nil
	case f32:
		return u64(transmute(u32)v), nil
	case f64:
		return transmute(u64)v, nil
	case string:
		return 0, v
	}
	return 0, nil
}

// The value of a scalar `kind` stored as `bits_`; `ok` is false for a string kind.
@(private = "file", require_results)
value_of_bits :: proc(kind: Prop_Kind, bits_: u64) -> (value: Prop_Value_Ref, ok: bool) {
	switch kind {
	case .Bool:
		return Prop_Value_Ref(bits_ != 0), true
	case .I8:
		return Prop_Value_Ref(i8(bits_)), true
	case .U8:
		return Prop_Value_Ref(u8(bits_)), true
	case .I32:
		return Prop_Value_Ref(i32(bits_)), true
	case .U32:
		return Prop_Value_Ref(u32(bits_)), true
	case .I64:
		return Prop_Value_Ref(i64(bits_)), true
	case .U64:
		return Prop_Value_Ref(bits_), true
	case .F32:
		return Prop_Value_Ref(transmute(f32)u32(bits_)), true
	case .F64:
		return Prop_Value_Ref(transmute(f64)bits_), true
	case .Str:
	}
	return
}

// The range of item `index` among cumulative `ends`.
@(private = "file", require_results)
item_range :: proc(ends: []u32, index: int) -> support.Range(int) {
	start := 0 if index == 0 else int(ends[index - 1])
	return {start, int(ends[index])}
}

// `len_` as the wire holds it: a layer has at most `max(u32)` vertices.
@(private = "file", require_results)
len32 :: proc(len_: int) -> (n: u32, err: Mlt_Error) {
	if len_ > int(max(u32)) {
		return 0, Mlt_Error_Integer_Overflow{}
	}
	return u32(len_), nil
}
