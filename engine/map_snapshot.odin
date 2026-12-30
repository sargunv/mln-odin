package mln_engine

import "core:math/linalg"
import mln_style "mln:style"
import "mln:support"

// A copy of a map's state, which `map_snapshot` takes.

// A map's state at one moment.
//
// Free it with `map_snapshot_destroy`.
Map_Snapshot :: struct {
	// Grows with each change to the map's state. Two snapshots with the same
	// generation show the same state.
	generation:                u64,
	// Counts the updates that the map has sent to its renderer. A frame shows
	// the map's state as of this snapshot once it renders this update.
	update_generation:         u64,
	// Whether the style and every resource that the view needs have loaded,
	// and the renderer has drawn them.
	fully_loaded:              bool,
	gesture_in_progress:       bool,
	// Whether any camera command is still animating.
	transition_in_progress:    bool,
	tile:                      Tile_Settings,
	camera_settings:           Camera_Settings, // Owned.
	free_camera:               Free_Camera,
	view:                      Map_View, // Owned.
	// Whether the map draws as a globe, alone or blending into Mercator.
	globe_rendering:           bool,
	// Where true geographic North points on screen at the camera's center,
	// ignoring pitch perspective.
	north_direction:           mln_style.North_Direction,
	// How the style's transitions run, as `map_set_host_transition_settings`
	// sets them.
	host_transition:           mln_style.Host_Transition_Settings,
	// The color the frame clears to before drawing sky and layers.
	clear_color:               mln_style.Color,
	// The samples per pixel asked for, 1 without multisample antialiasing.
	antialiasing_sample_count: u32,
}

// Returns memory from `allocator`; free it with `map_snapshot_destroy`.
@(require_results)
map_snapshot_clone :: proc(self: ^Map_Snapshot, allocator := context.allocator) -> Map_Snapshot {
	clone := self^
	clone.camera_settings = camera_settings_clone(&self.camera_settings)
	clone.view = map_view_clone(&self.view, allocator)
	return clone
}

map_snapshot_destroy :: proc(self: ^Map_Snapshot) {
	camera_settings_destroy(&self.camera_settings)
	map_view_destroy(&self.view)
	self^ = {}
}

@(require_results)
map_snapshot_equal :: proc(a, b: ^Map_Snapshot) -> bool {
	// Copies, so that a NaN differs from itself also where `a` is `b`.
	a_tile, b_tile := a.tile, b.tile
	a_free_camera, b_free_camera := a.free_camera, b.free_camera
	a_north, b_north := a.north_direction, b.north_direction
	a_transition, b_transition := a.host_transition, b.host_transition
	a_clear_color, b_clear_color := a.clear_color, b.clear_color
	return(
		a.generation == b.generation &&
		a.update_generation == b.update_generation &&
		a.fully_loaded == b.fully_loaded &&
		a.gesture_in_progress == b.gesture_in_progress &&
		a.transition_in_progress == b.transition_in_progress &&
		a_tile == b_tile &&
		camera_settings_equal(&a.camera_settings, &b.camera_settings) &&
		a_free_camera == b_free_camera &&
		map_view_equal(&a.view, &b.view) &&
		a.globe_rendering == b.globe_rendering &&
		a_north == b_north &&
		a_transition == b_transition &&
		a_clear_color == b_clear_color &&
		a.antialiasing_sample_count == b.antialiasing_sample_count \
	)
}

// How a map picks the tiles to load.
Tile_Settings :: struct {
	// How many zoom levels lower the map also loads tiles for, so it can show
	// a coarse map while the current tiles load.
	prefetch_zoom_delta: u8,
	// How many zoom levels a tile's zoom may be from the one its size on
	// screen calls for before the map loads it at another: finer for a tile
	// that the camera magnifies more than that, and coarser for one it
	// shrinks more. At 0 every tile loads at the zoom its size on screen
	// calls for; higher values keep more of a pitched view, a globe or
	// terrain at the map's zoom, with the layers and the detail that zoom
	// shows. On a globe zoomed out until a source's tiles are at zoom 4 or
	// below, it has no effect on that source: the view's tiles are all at
	// that zoom.
	lod_zoom_tolerance:  f64,
	// Zoom levels to add for picking the detail. Below 0 loads fewer tiles.
	lod_zoom_shift:      f64,
}

// All camera limits, elasticity, detents, notches, and momentum rules on a map.
//
// Free it with `camera_settings_destroy`.
Camera_Settings :: struct {
	// The area that the camera's center stays within, or nil when no area
	// limits it.
	bounds:         Maybe(mln_style.Lat_Lng_Bounds),
	// How the map constrains the camera to the world or `bounds`.
	constrain_mode: Constrain_Mode,
	min_zoom:       f64,
	max_zoom:       f64,
	// The lowest pitch, in degrees.
	min_pitch:      f64,
	// The highest pitch ceiling, in degrees (fixed or zoom-curved).
	max_pitch:      Pitch_Limit,
	// Bearing constraint, in degrees.
	bearing:        Bearing_Limit,
	// How pan, fling, and anchored zoom move the camera on a globe.
	globe_pan_mode: Globe_Pan_Mode,
	// Interactive rubber-band and spring-back parameters (pitch and bearing
	// overscroll in degrees).
	elasticity:     Camera_Elasticity,
	// Preferred stops per axis: mid-gesture magnetic resistance and post-glide
	// settling snaps.
	detents:        Camera_Detents,
	// Feedback grids reported as camera notch events during interactive motion.
	notches:        ^Camera_Notches, // Strong.
	// Per-axis glide decay rules after a gesture releases.
	momentum:       Camera_Momentum,
}

// A copy that shares the notches. Free it with `camera_settings_destroy`.
@(require_results)
camera_settings_clone :: proc(self: ^Camera_Settings) -> Camera_Settings {
	clone := self^
	clone.notches = support.arc_clone(self.notches)
	return clone
}

camera_settings_destroy :: proc(self: ^Camera_Settings) {
	support.arc_release(self.notches)
	self^ = {}
}

// The notches compare by value.
@(require_results)
camera_settings_equal :: proc(a, b: ^Camera_Settings) -> bool {
	// Copies, so that a NaN differs from itself also where `a` is `b`.
	x, y := a^, b^
	x_bounds, x_bounded := &x.bounds.?
	y_bounds, y_bounded := &y.bounds.?
	return(
		x_bounded == y_bounded &&
		(!x_bounded || mln_style.lat_lng_bounds_equal(x_bounds, y_bounds)) &&
		x.constrain_mode == y.constrain_mode &&
		x.min_zoom == y.min_zoom &&
		x.max_zoom == y.max_zoom &&
		x.min_pitch == y.min_pitch &&
		x.max_pitch == y.max_pitch &&
		x.bearing == y.bearing &&
		x.globe_pan_mode == y.globe_pan_mode &&
		x.elasticity == y.elasticity &&
		x.detents == y.detents &&
		(x.notches == nil) == (y.notches == nil) &&
		(x.notches == nil || camera_notches_equal(x.notches, y.notches)) &&
		x.momentum == y.momentum \
	)
}

// Options that set every camera setting. Takes ownership of `settings`. The
// options own a copy of the notches, from `allocator`.
@(require_results)
camera_settings_options_from_camera_settings :: proc(
	settings: Camera_Settings,
	allocator := context.allocator,
) -> Camera_Settings_Options {
	settings := settings
	defer camera_settings_destroy(&settings)
	return {
		bounds = settings.bounds.? or_else mln_style.LAT_LNG_BOUNDS_INFINITE,
		constrain_mode = settings.constrain_mode,
		min_zoom = settings.min_zoom,
		max_zoom = settings.max_zoom,
		min_pitch = settings.min_pitch,
		max_pitch = settings.max_pitch,
		bearing = settings.bearing,
		globe_pan_mode = settings.globe_pan_mode,
		elasticity = settings.elasticity,
		detents = settings.detents,
		notches = camera_notches_clone(settings.notches, allocator),
		momentum = settings.momentum,
	}
}

// A camera's whole position and orientation in three dimensions.
//
// Start from `FREE_CAMERA_DEFAULT`, not from the zero value.
Free_Camera :: struct {
	// The position in the map's world square, which is 1 wide: (0, 0) is its
	// northwest corner and (1, 1) its southeast corner. `z` is the altitude
	// in the same units. These are Web Mercator units on a Mercator map, and
	// a registered projection's on a map drawn in one
	// (`Free_Camera_Options.position`).
	position:    [3]f64,
	// The rotation from looking straight down with north at the top of the
	// screen, as a unit quaternion.
	orientation: quaternion256,
}

// A camera at the origin that looks straight down, with north at the top.
FREE_CAMERA_DEFAULT :: Free_Camera {
	orientation = linalg.QUATERNIONF64_IDENTITY,
}

// Options that set the position and the orientation.
@(require_results)
free_camera_options_from_free_camera :: proc(camera: Free_Camera) -> Free_Camera_Options {
	return {position = camera.position, orientation = camera.orientation}
}
