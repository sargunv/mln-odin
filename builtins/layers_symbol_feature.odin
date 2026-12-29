package mln_builtins

import "base:runtime"
import "core:slice"
import mln_engine "mln:engine"
import mln_style "mln:style"

// A tile's features borrow their layer, and a symbol layout lives across
// worker messages while it waits for glyphs and images, so a `Symbol_Feature`
// keeps an owned copy of what the layout reads: type, id, properties and
// geometry, which line merging changes.

// What laying out a label that font faces shape vertically takes.
//
// Free it with `vertical_text_destroy`.
@(private)
Vertical_Text :: union #no_nil {
	// Before font faces shape it: which of its characters stand upright.
	[dynamic]bool, // Owned.
	// Once they did: the label laid out vertically, its font sections split
	// into runs that stand upright, shaped top to bottom, and runs that don't.
	mln_engine.Tagged_String, // Owned.
}

// Returns memory from `allocator`; free it with `vertical_text_destroy`.
@(private, require_results)
vertical_text_clone :: proc(self: ^Vertical_Text, allocator := context.allocator) -> Vertical_Text {
	switch &text in self {
	case [dynamic]bool:
		return slice.clone_to_dynamic(text[:], allocator)
	case mln_engine.Tagged_String:
		return mln_engine.tagged_string_clone(&text, allocator)
	}
	return {}
}

@(private)
vertical_text_destroy :: proc(self: ^Vertical_Text) {
	switch &text in self {
	case [dynamic]bool:
		delete(text)
	case mln_engine.Tagged_String:
		mln_engine.tagged_string_destroy(&text)
	}
	self^ = {}
}

// A feature of a symbol layout, with what the layout finds for it.
//
// Make it with `symbol_feature_make`, which sets the vtable. Free it with
// `symbol_feature_destroy`.
@(private)
Symbol_Feature :: struct {
	geometry_tile_feature: mln_style.Geometry_Tile_Feature,
	feature_type:          mln_style.Feature_Type,
	id:                    mln_style.Identifier, // Owned.
	properties:            mln_style.Property_Map, // Owned.
	// The feature's own geometry, once `geometry` is no longer it.
	original_geometry:     Maybe(mln_style.Tile_Feature_Geometry_Collection), // Owned.
	// The geometry to lay out, which `merge_lines` merges.
	geometry:              mln_style.Tile_Feature_Geometry_Collection, // Owned.
	formatted_text:        Maybe(mln_engine.Tagged_String), // Owned.
	// What laying out `formatted_text` vertically takes, for a label that font
	// faces shape and that may be laid out vertically; else nil.
	vertical_text:         ^Vertical_Text, // Owned.
	icon:                  Maybe(mln_style.Expression_Image), // Owned.
	sort_key:              f32,
	index:                 int,
	// Whether `geometry` is in an overzoomed ancestor tile's
	// units (from `mln_engine.Uncut`) rather than this tile's units.
	in_ancestor_units:     bool,
	// What the id, the icon and `vertical_text`'s box are from.
	allocator:             runtime.Allocator,
}

// A copy of `feature`, whose geometry is `geometry`.
//
// Takes ownership of `geometry`. Returns memory from `allocator`; free it with
// `symbol_feature_destroy`.
@(private)
symbol_feature_make :: proc(
	feature: ^mln_style.Geometry_Tile_Feature,
	geometry: mln_style.Tile_Feature_Geometry_Collection,
	allocator := context.allocator,
) -> Symbol_Feature {
	return {
		geometry_tile_feature = {vtable = &symbol_feature_vtable},
		feature_type = mln_style.geometry_tile_feature_feature_type(feature),
		id = mln_style.geometry_tile_feature_id(feature, allocator),
		properties = mln_style.value_object_clone(mln_style.geometry_tile_feature_properties(feature), allocator),
		geometry = geometry,
		allocator = allocator,
	}
}

// Returns memory from `allocator`; free it with `symbol_feature_destroy`.
@(private, require_results)
symbol_feature_clone :: proc(self: ^Symbol_Feature, allocator := context.allocator) -> Symbol_Feature {
	copied := Symbol_Feature {
		geometry_tile_feature = self.geometry_tile_feature,
		feature_type          = self.feature_type,
		id                    = mln_style.identifier_clone(&self.id, allocator),
		properties            = mln_style.value_object_clone(&self.properties, allocator),
		geometry              = mln_style.tile_feature_geometry_collection_clone(&self.geometry, allocator),
		sort_key              = self.sort_key,
		index                 = self.index,
		in_ancestor_units     = self.in_ancestor_units,
		allocator             = allocator,
	}
	if geometry, ok := &self.original_geometry.?; ok {
		copied.original_geometry = mln_style.tile_feature_geometry_collection_clone(geometry, allocator)
	}
	if text, ok := &self.formatted_text.?; ok {
		copied.formatted_text = mln_engine.tagged_string_clone(text, allocator)
	}
	if self.vertical_text != nil {
		copied.vertical_text = new_clone(vertical_text_clone(self.vertical_text, allocator), allocator)
	}
	if icon, ok := &self.icon.?; ok {
		copied.icon = mln_style.expression_image_clone(icon, allocator)
	}
	return copied
}

@(private)
symbol_feature_destroy :: proc(self: ^Symbol_Feature) {
	mln_style.identifier_destroy(&self.id, self.allocator)
	mln_style.sorted_map_destroy(&self.properties)
	if geometry, ok := &self.original_geometry.?; ok {
		mln_style.tile_feature_geometry_collection_destroy(geometry)
	}
	mln_style.tile_feature_geometry_collection_destroy(&self.geometry)
	if text, ok := &self.formatted_text.?; ok {
		mln_engine.tagged_string_destroy(text)
	}
	if self.vertical_text != nil {
		vertical_text_destroy(self.vertical_text)
		free(self.vertical_text, self.allocator)
	}
	if icon, ok := &self.icon.?; ok {
		mln_style.expression_image_destroy(icon, self.allocator)
	}
	self^ = {}
}

// The geometry to lay out, to change. The feature keeps its own. Borrowed:
// valid until the feature changes.
@(private)
symbol_feature_geometry_to_edit :: proc(self: ^Symbol_Feature) -> ^mln_style.Tile_Feature_Geometry_Collection {
	if self.original_geometry == nil {
		self.original_geometry = mln_style.tile_feature_geometry_collection_clone(&self.geometry, self.allocator)
	}
	return &self.geometry
}

// Lays out `geometry` in place of the geometry to lay out. The feature
// keeps its own. Takes ownership of `geometry`.
@(private)
symbol_feature_set_geometry :: proc(self: ^Symbol_Feature, geometry: mln_style.Tile_Feature_Geometry_Collection) {
	replaced := self.geometry
	self.geometry = geometry
	if self.original_geometry == nil {
		self.original_geometry = replaced
	} else {
		mln_style.tile_feature_geometry_collection_destroy(&replaced)
	}
}

@(private = "file", rodata)
symbol_feature_vtable := mln_style.Geometry_Tile_Feature_VTable {
	feature_type = symbol_feature_feature_type,
	value_ref    = symbol_feature_value_ref,
	properties   = symbol_feature_properties,
	id           = symbol_feature_id,
	geometries   = symbol_feature_geometries,
}

@(private = "file")
symbol_feature_feature_type :: proc(f: ^mln_style.Geometry_Tile_Feature) -> mln_style.Feature_Type {
	return container_of(f, Symbol_Feature, "geometry_tile_feature").feature_type
}

@(private = "file")
symbol_feature_value_ref :: proc(
	f: ^mln_style.Geometry_Tile_Feature,
	key: string,
) -> (
	value: mln_style.Value_Ref,
	ok: bool,
) {
	self := container_of(f, Symbol_Feature, "geometry_tile_feature")
	property := mln_style.sorted_map_get(&self.properties, key) or_return
	return mln_style.value_ref_from_value(property), true
}

@(private = "file")
symbol_feature_properties :: proc(f: ^mln_style.Geometry_Tile_Feature) -> ^mln_style.Property_Map {
	return &container_of(f, Symbol_Feature, "geometry_tile_feature").properties
}

@(private = "file")
symbol_feature_id :: proc(f: ^mln_style.Geometry_Tile_Feature, allocator: runtime.Allocator) -> mln_style.Identifier {
	return mln_style.identifier_clone(&container_of(f, Symbol_Feature, "geometry_tile_feature").id, allocator)
}

@(private = "file")
symbol_feature_geometries :: proc(
	f: ^mln_style.Geometry_Tile_Feature,
) -> (
	geometries: ^mln_style.Tile_Feature_Geometry_Collection,
	err: mln_style.Error,
) {
	self := container_of(f, Symbol_Feature, "geometry_tile_feature")
	if original, ok := &self.original_geometry.?; ok {
		return original, nil
	}
	return &self.geometry, nil
}
