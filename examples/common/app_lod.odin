package mln_examples_common

// The Level of detail popover's controls: how readily the map loads a tile
// at another zoom than its own, and the overlays that show the tiles it
// loads, available whatever showcase is active.

import mln_engine "mln:engine"
import "mln:support"

// The most zoom tolerance the slider sets, which keeps every tile of the
// views the demos show at the map's zoom.
@(private = "file")
MAX_ZOOM_TOLERANCE :: f64(8.0)

// A zoom tolerance by name.
// derive(Json)
Lod_Preset :: enum {
	// The tolerance a map starts with.
	Default,
	// What MapLibre GL JS does for the view: each tile at the zoom its
	// size on screen calls for over terrain, on the globe, and on a flat
	// map whose view reaches past 78.5 degrees from straight down or is
	// pitched past 60; any other view at one zoom.
	Gl_Js, // json:"gl-js"
	// Each tile at the zoom its size on screen calls for.
	By_Size, // json:"by-size"
	// Every tile at the map's zoom.
	One_Zoom, // json:"one-zoom"
}

// The presets that the control offers.
@(private = "file", rodata)
lod_presets := [?]Ui_Option(Maybe(Lod_Preset)) {
	{.Default, "default", "Default"},
	{.Gl_Js, "gl-js", "GL JS"},
	{.By_Size, "by-size", "By size"},
	{.One_Zoom, "one-zoom", "One zoom"},
}

// The preset's tolerance, where it is the same for every view.
@(private = "file")
lod_preset_fixed :: proc(self: Lod_Preset) -> (tolerance: f64, ok: bool) {
	switch self {
	case .Default:
		return mln_engine.DEFAULT_ZOOM_TOLERANCE, true
	case .Gl_Js:
		return 0, false
	case .By_Size:
		return 0.0, true
	case .One_Zoom:
		return MAX_ZOOM_TOLERANCE, true
	}
	return 0, false
}

// The preset's tolerance for the view `map_` shows.
@(private = "file")
lod_preset_zoom_tolerance :: proc(self: Lod_Preset, map_: ^mln_engine.Map) -> f64 {
	if tolerance, ok := lod_preset_fixed(self); ok {
		return tolerance
	}
	camera := mln_engine.map_camera(map_)
	one_zoom_pitch := support.clamp_nan(78.5 - camera.fov / 2.0, 0.0, 60.0)
	by_size := map_.style.style.terrain != nil
	if !by_size {
		snapshot := mln_engine.map_snapshot(map_, context.temp_allocator)
		defer mln_engine.map_snapshot_destroy(&snapshot)
		by_size = snapshot.globe_rendering
	}
	by_size ||= camera.pitch > one_zoom_pitch
	return 0.0 if by_size else MAX_ZOOM_TOLERANCE
}

// The map's level-of-detail settings, as the popover's controls show them.
//
// The default is `LOD_STATE_DEFAULT`, not the zero value.
// derive(Json)
Lod_State :: struct {
	zoom_tolerance: f64 `json:"zoomTolerance"`,
	zoom_shift:     f64 `json:"zoomShift"`,
	// The preset the tolerance is at; nil once the slider moves it off
	// every preset's.
	preset:         Maybe(Lod_Preset),
}

// The settings a map starts with.
LOD_STATE_DEFAULT :: Lod_State {
	zoom_tolerance = mln_engine.DEFAULT_ZOOM_TOLERANCE,
	zoom_shift     = 0.0,
	preset         = .Default,
}

// Sets `map_` to the settings, first bringing them to what the controls offer: a
// preset decides the tolerance.
@(private)
lod_state_apply :: proc(self: ^Lod_State, map_: ^mln_engine.Map) {
	if preset, ok := self.preset.?; ok {
		self.zoom_tolerance = lod_preset_zoom_tolerance(preset, map_)
	} else {
		self.zoom_tolerance = support.clamp_nan(self.zoom_tolerance, 0.0, MAX_ZOOM_TOLERANCE)
		self.preset = lod_state_matching_preset(self^)
	}
	self.zoom_shift = support.clamp_nan(self.zoom_shift, -3.0, 3.0)
	options := mln_engine.Tile_Options {
		lod_zoom_tolerance = self.zoom_tolerance,
		lod_zoom_shift     = self.zoom_shift,
	}
	mln_engine.map_set_tile_options(map_, &options)
}

// The preset whose tolerance the settings have, if any; one that follows the
// view is only ever picked by name.
@(private = "file", require_results)
lod_state_matching_preset :: proc(self: Lod_State) -> Maybe(Lod_Preset) {
	for preset in Lod_Preset {
		if tolerance, fixed := lod_preset_fixed(preset); fixed && tolerance == self.zoom_tolerance {
			return preset
		}
	}
	return nil
}

@(private)
lod_state_ui :: proc(self: ^Lod_State, ui: ^Ui, tools: ^Tool_State) {
	if cx := ui_select(ui, "preset", "Preset", &self.preset, lod_presets[:]); cx != nil {
		lod_state_apply(self, cx.map_)
	}
	if cx := ui_slider(ui, "zoom-tolerance", "Zoom tolerance", &self.zoom_tolerance, 0.0, MAX_ZOOM_TOLERANCE, 0.5, "");
	   cx != nil {
		self.preset = nil
		lod_state_apply(self, cx.map_)
	}
	if cx := ui_slider(ui, "zoom-shift", "Zoom shift", &self.zoom_shift, -3.0, 3.0, 0.5, ""); cx != nil {
		lod_state_apply(self, cx.map_)
	}
	if cx := ui_switch(ui, "tile-borders", "Tile borders", &tools.tile_borders); cx != nil {
		apply_tool_overlays(cx.map_, tools^)
	}
	if cx := ui_switch(ui, "tile-colors", "Tile colors", &tools.tile_colors); cx != nil {
		apply_tool_overlays(cx.map_, tools^)
	}
}

// Moves the tolerance to what the preset calls for in the view `map_`
// shows now, for a preset that follows the view. Returns whether the
// controls changed.
@(private)
lod_state_follow_view :: proc(self: ^Lod_State, map_: ^mln_engine.Map) -> bool {
	preset := self.preset.? or_return
	if _, fixed := lod_preset_fixed(preset); fixed {
		return false
	}
	tolerance := lod_preset_zoom_tolerance(preset, map_)
	if self.zoom_tolerance == tolerance {
		return false
	}
	self.zoom_tolerance = tolerance
	options := mln_engine.Tile_Options {
		lod_zoom_tolerance = tolerance,
	}
	mln_engine.map_set_tile_options(map_, &options)
	return true
}
