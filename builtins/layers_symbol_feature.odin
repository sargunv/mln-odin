package mln_builtins

import "base:runtime"
import "core:slice"
import "core:strings"
import mln_engine "mln:engine"
import mln_style "mln:style"

// A symbol layout waits for glyphs and images across worker messages, so a
// `Symbol_Feature` keeps the geometry that line merging changes and the source
// index that lets expressions read the tile's feature again when they arrive.

// A line outside the tile can extend a label inside it. Expressions see
// its attributes but no geometry in this tile's coordinate system.
//
// Make it with `joining_line_make`, which sets the vtable.
@(private)
Joining_Line :: struct {
	geometry_tile_feature: mln_style.Geometry_Tile_Feature,
	line:                  ^mln_style.Geometry_Tile_Feature, // Borrowed: valid while the joining line is read.
}

// `line` as expressions read it.
@(private, require_results)
joining_line_make :: proc(line: ^mln_style.Geometry_Tile_Feature) -> Joining_Line {
	return {geometry_tile_feature = {vtable = &joining_line_vtable}, line = line}
}

@(private = "file", rodata)
joining_line_vtable := mln_style.Geometry_Tile_Feature_VTable {
	feature_type = joining_line_feature_type,
	value_ref    = joining_line_value_ref,
	properties   = joining_line_properties,
	id           = joining_line_id,
}

@(private = "file")
joining_line_feature_type :: proc(f: ^mln_style.Geometry_Tile_Feature) -> mln_style.Feature_Type {
	return mln_style.geometry_tile_feature_feature_type(container_of(f, Joining_Line, "geometry_tile_feature").line)
}

@(private = "file")
joining_line_value_ref :: proc(
	f: ^mln_style.Geometry_Tile_Feature,
	key: string,
) -> (
	value: mln_style.Value_Ref,
	ok: bool,
) {
	return mln_style.geometry_tile_feature_value_ref(container_of(f, Joining_Line, "geometry_tile_feature").line, key)
}

@(private = "file")
joining_line_properties :: proc(f: ^mln_style.Geometry_Tile_Feature) -> ^mln_style.Property_Map {
	return mln_style.geometry_tile_feature_properties(container_of(f, Joining_Line, "geometry_tile_feature").line)
}

@(private = "file")
joining_line_id :: proc(f: ^mln_style.Geometry_Tile_Feature, allocator: runtime.Allocator) -> mln_style.Identifier {
	return mln_style.geometry_tile_feature_id(container_of(f, Joining_Line, "geometry_tile_feature").line, allocator)
}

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

// The icon of a feature. Its id comes from the feature's allocator.
@(private)
Symbol_Icon :: struct {
	id:    string, // Owned.
	// The size one zoom above the tile's, which layout and the collision boxes use.
	size:  f32,
	// The highest physical scale that the tile draws it at while the map zooms, for
	// a sprite that is made for it.
	scale: f32,
}

// A feature of a symbol layout, with what the layout finds for it.
//
// Make it with `symbol_feature_make`; free it with `symbol_feature_destroy`.
@(private)
Symbol_Feature :: struct {
	feature_type:      mln_style.Feature_Type,
	// The geometry to lay out along, which `merge_lines` merges; empty where
	// `reads_geometry`.
	geometry:          mln_style.Tile_Feature_Geometry_Collection, // Owned.
	// Whether the bucket reads the geometry from the source layer.
	reads_geometry:    bool,
	// The text sizes at the tile's zoom and one zoom higher, which pick the
	// scale of color glyphs and shape the label.
	text_sizes:        [2]f32,
	// The language the label shapes in, a BCP 47 tag; nil for the map's.
	text_language:     Maybe(string), // Owned.
	formatted_text:    Maybe(mln_engine.Tagged_String), // Owned.
	// What laying out `formatted_text` vertically takes, for a label that font
	// faces shape and that may be laid out vertically; else nil.
	vertical_text:     ^Vertical_Text, // Owned.
	icon:              Maybe(Symbol_Icon), // Owned.
	sort_key:          f32,
	index:             int,
	// Whether the geometry is in an overzoomed ancestor tile's
	// units (from `mln_engine.Uncut`) rather than this tile's units.
	in_ancestor_units: bool,
	// What the language, the icon and `vertical_text`'s box are from.
	allocator:         runtime.Allocator,
}

// A layout feature of `feature_type`, whose geometry is `geometry`.
//
// Takes ownership of `geometry`. Returns memory from `allocator`; free it with
// `symbol_feature_destroy`.
@(private)
symbol_feature_make :: proc(
	feature_type: mln_style.Feature_Type,
	geometry: mln_style.Tile_Feature_Geometry_Collection,
	allocator := context.allocator,
) -> Symbol_Feature {
	return {feature_type = feature_type, geometry = geometry, allocator = allocator}
}

// Returns memory from `allocator`; free it with `symbol_feature_destroy`.
@(private, require_results)
symbol_feature_clone :: proc(self: ^Symbol_Feature, allocator := context.allocator) -> Symbol_Feature {
	copied := Symbol_Feature {
		feature_type      = self.feature_type,
		geometry          = mln_style.tile_feature_geometry_collection_clone(&self.geometry, allocator),
		text_sizes        = self.text_sizes,
		sort_key          = self.sort_key,
		index             = self.index,
		in_ancestor_units = self.in_ancestor_units,
		reads_geometry    = self.reads_geometry,
		allocator         = allocator,
	}
	if language, ok := self.text_language.?; ok {
		copied.text_language = strings.clone(language, allocator)
	}
	if text, ok := &self.formatted_text.?; ok {
		copied.formatted_text = mln_engine.tagged_string_clone(text, allocator)
	}
	if self.vertical_text != nil {
		copied.vertical_text = new_clone(vertical_text_clone(self.vertical_text, allocator), allocator)
	}
	if icon, ok := &self.icon.?; ok {
		copied.icon = Symbol_Icon{strings.clone(icon.id, allocator), icon.size, icon.scale}
	}
	return copied
}

@(private)
symbol_feature_destroy :: proc(self: ^Symbol_Feature) {
	mln_style.tile_feature_geometry_collection_destroy(&self.geometry)
	if language, ok := self.text_language.?; ok {
		delete(language, self.allocator)
	}
	if text, ok := &self.formatted_text.?; ok {
		mln_engine.tagged_string_destroy(text)
	}
	if self.vertical_text != nil {
		vertical_text_destroy(self.vertical_text)
		free(self.vertical_text, self.allocator)
	}
	if icon, ok := &self.icon.?; ok {
		delete(icon.id, self.allocator)
	}
	self^ = {}
}
