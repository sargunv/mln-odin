package mln_engine

import "core:time"
import mln_style "mln:style"
import "mln:support"

// What a source's update gives its tiles.
//
// A value holds strong references to what its fields say, which
// `tile_parameters_clone` and `tile_parameters_with_view` share again and
// `tile_parameters_destroy` releases; the rest it borrows.
@(private)
Tile_Parameters :: struct {
	// Where a shadow falls per meter of height (`shadow_displacement`), for a
	// source whose layers cast any; zero for the others.
	shadow_displacement:     [2]f64,
	pixel_ratio:             f32,
	view:                    ^View, // Borrowed: valid until the update ends.
	// The map's zoom range, which tiles load within.
	min_zoom:                f64,
	max_zoom:                f64,
	file_source:             ^File_Source, // Strong; nil for none.
	mode:                    Map_Mode,
	// The update's time; nil in still modes, which fade no tiles.
	time:                    Maybe(time.Tick),
	prefetch_zoom_delta:     u8,
	tile_lod_zoom_tolerance: f64,
	tile_lod_zoom_shift:     f64,
	subdivision_granularity: mln_style.Subdivision_Granularity_Setting,
	global_state:            ^mln_style.Shared_Global_State_Map, // Strong; nil for none.
	// The style's font faces, which the tiles' layouts shape text with.
	font_faces:              ^Shared_Font_Faces, // Strong; nil for none.
	// The style's `glyphs` URL, or "" without one.
	glyph_url:               string, // Borrowed: valid until the update ends.
	// How many placements have committed before the update
	// (`Placement_Controller.commits`), which the tiles the view leaves
	// stay rendered for while their symbols fade out.
	placement_commits:       u64,
	// The terrain's cover while terrain draws, whose elevation ranges cull the
	// sources' covers. May be nil.
	terrain:                 ^Terrain_Cover, // Borrowed: valid until the update ends.
}

// Shares the references again. Free it with `tile_parameters_destroy`.
@(private)
tile_parameters_clone :: proc(self: ^Tile_Parameters) -> Tile_Parameters {
	clone := self^
	clone.file_source = file_source_retain(self.file_source)
	clone.global_state = support.arc_clone(self.global_state)
	clone.font_faces = support.arc_clone(self.font_faces)
	return clone
}

@(private)
tile_parameters_destroy :: proc(self: ^Tile_Parameters) {
	file_source_release(self.file_source)
	support.arc_release(self.global_state)
	support.arc_release(self.font_faces)
	self^ = {}
}

// A clone with `view`, which it borrows. Free it with
// `tile_parameters_destroy`.
@(private)
tile_parameters_with_view :: proc(self: ^Tile_Parameters, view: ^View) -> Tile_Parameters {
	clone := tile_parameters_clone(self)
	clone.view = view
	return clone
}
