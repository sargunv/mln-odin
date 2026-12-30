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
@(private = "file")
Preset :: enum {
	// The tolerance a map starts with.
	Default,
	// What MapLibre GL JS does for the view: each tile at the zoom its
	// size on screen calls for over terrain, on the globe, and on a flat
	// map whose view reaches past 78.5 degrees from straight down or is
	// pitched past 60; any other view at one zoom.
	Gl_Js,
	// Each tile at the zoom its size on screen calls for.
	By_Size,
	// Every tile at the map's zoom.
	One_Zoom,
}

@(private = "file")
preset_id :: proc(self: Preset) -> string {
	@(static, rodata)
	ids := [Preset]string {
		.Default  = "default",
		.Gl_Js    = "gl-js",
		.By_Size  = "by-size",
		.One_Zoom = "one-zoom",
	}
	return ids[self]
}

@(private = "file")
preset_label :: proc(self: Preset) -> string {
	@(static, rodata)
	labels := [Preset]string {
		.Default  = "Default",
		.Gl_Js    = "GL JS",
		.By_Size  = "By size",
		.One_Zoom = "One zoom",
	}
	return labels[self]
}

// The preset's tolerance, where it is the same for every view.
@(private = "file")
preset_fixed :: proc(self: Preset) -> (tolerance: f64, ok: bool) {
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
preset_zoom_tolerance :: proc(self: Preset, map_: ^mln_engine.Map) -> f64 {
	if tolerance, ok := preset_fixed(self); ok {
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
@(private)
Lod_State :: struct {
	zoom_tolerance: f64,
	zoom_shift:     f64,
	// The preset the tolerance is at; nil once the slider moves it off
	// every preset's.
	preset:         Maybe(Preset),
}

// The settings a map starts with.
@(private)
LOD_STATE_DEFAULT :: Lod_State {
	zoom_tolerance = mln_engine.DEFAULT_ZOOM_TOLERANCE,
	zoom_shift     = 0.0,
	preset         = .Default,
}

// The controls: the presets, the sliders at these settings, and the
// switches of the tile overlays in `tools`. All of it is from `allocator`, an
// arena or temp memory.
@(private, require_results)
lod_state_controls :: proc(self: Lod_State, tools: Tool_State, allocator := context.allocator) -> []Control {
	presets := make([dynamic]Segment_Option, 0, len(Preset), allocator)
	for preset in Preset {
		append(&presets, segment_option_make(preset_id(preset), preset_label(preset), allocator))
	}
	active := ""
	if preset, ok := self.preset.?; ok {
		active = preset_id(preset)
	}
	out := make([dynamic]Control, 0, 5, allocator)
	append(
		&out,
		control_segmented_compact("preset", "Preset", active, presets[:], allocator),
		control_slider(
			"zoom-tolerance",
			"Zoom tolerance",
			self.zoom_tolerance,
			0.0,
			MAX_ZOOM_TOLERANCE,
			0.5,
			"",
			allocator,
		),
		control_slider("zoom-shift", "Zoom shift", self.zoom_shift, -3.0, 3.0, 0.5, "", allocator),
		control_switch("tile-borders", "Tile borders", tools.tile_borders, allocator),
		control_switch("tile-colors", "Tile colors", tools.tile_colors, allocator),
	)
	return out[:]
}

// Sets the slider `id` to `value` on `map_`. Returns whether `id` names
// one of the sliders and the controls changed.
@(private)
lod_state_set :: proc(self: ^Lod_State, id: string, value: f64, map_: ^mln_engine.Map) -> bool {
	switch id {
	case "zoom-tolerance":
		// The preset whose tolerance the slider is at, if any; one
		// that follows the view is only ever picked by name.
		preset: Maybe(Preset)
		for candidate in Preset {
			if tolerance, fixed := preset_fixed(candidate); fixed && tolerance == value {
				preset = candidate
				break
			}
		}
		changed := self.preset != preset
		self.preset = preset
		return lod_state_set_zoom_tolerance(self, value, map_) || changed
	case "zoom-shift":
		if self.zoom_shift != value {
			self.zoom_shift = value
			options := mln_engine.Tile_Options {
				lod_zoom_shift = value,
			}
			mln_engine.map_set_tile_options(map_, &options)
			return true
		}
	}
	return false
}

// Picks the preset `id` on `map_`. Returns whether it names a preset
// and the controls changed.
@(private)
lod_state_set_preset :: proc(self: ^Lod_State, id: string, map_: ^mln_engine.Map) -> bool {
	for preset in Preset {
		if preset_id(preset) == id {
			changed := self.preset != preset
			self.preset = preset
			return lod_state_set_zoom_tolerance(self, preset_zoom_tolerance(preset, map_), map_) || changed
		}
	}
	return false
}

// Moves the tolerance to what the preset calls for in the view `map_`
// shows now, for a preset that follows the view. Returns whether the
// controls changed.
@(private)
lod_state_follow_view :: proc(self: ^Lod_State, map_: ^mln_engine.Map) -> bool {
	preset := self.preset.? or_return
	if _, fixed := preset_fixed(preset); !fixed {
		return lod_state_set_zoom_tolerance(self, preset_zoom_tolerance(preset, map_), map_)
	}
	return false
}

// Sets the tolerance on `map_`. Returns whether it differs from the one
// it had.
@(private = "file")
lod_state_set_zoom_tolerance :: proc(self: ^Lod_State, value: f64, map_: ^mln_engine.Map) -> bool {
	if self.zoom_tolerance == value {
		return false
	}
	self.zoom_tolerance = value
	options := mln_engine.Tile_Options {
		lod_zoom_tolerance = value,
	}
	mln_engine.map_set_tile_options(map_, &options)
	return true
}

// The tool that the switch `id` toggles, if it names one of the switches. A
// constant.
@(private, require_results)
tool :: proc(id: string) -> (name: string, ok: bool) {
	switch id {
	case "tile-borders":
		return "tile-borders", true
	case "tile-colors":
		return "tile-colors", true
	}
	return "", false
}
