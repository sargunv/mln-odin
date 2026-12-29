package mln_engine

// The options of the camera commands that the core map takes as separate calls:
// fitting an area, the viewport and the tile settings.

import "core:slice"
import mln_style "mln:style"
import geo_types "mln:third_party/geo_types"

// An area for a camera to fit in the map's view.
//
// Free it with `camera_fit_area_destroy`.
Camera_Fit_Area :: union #no_nil {
	mln_style.Lat_Lng_Bounds,
	// At least one coordinate. Owned.
	[dynamic]mln_style.Lat_Lng,
	Camera_Fit_Area_Geometry,
}

// A geometry with at least one coordinate, whose points are longitude
// `x` and latitude `y`.
Camera_Fit_Area_Geometry :: struct {
	geometry: geo_types.Geometry(f64), // Owned.
}

// Returns memory from `allocator`; free it with `camera_fit_area_destroy`.
@(require_results)
camera_fit_area_clone :: proc(self: ^Camera_Fit_Area, allocator := context.allocator) -> Camera_Fit_Area {
	switch &area in self {
	case mln_style.Lat_Lng_Bounds:
		return area
	case [dynamic]mln_style.Lat_Lng:
		return slice.clone_to_dynamic(area[:], allocator)
	case Camera_Fit_Area_Geometry:
		return Camera_Fit_Area_Geometry{geo_types.geometry_clone(&area.geometry, allocator)}
	}
	return {}
}

camera_fit_area_destroy :: proc(self: ^Camera_Fit_Area) {
	switch &area in self {
	case mln_style.Lat_Lng_Bounds:
	case [dynamic]mln_style.Lat_Lng:
		delete(area)
	case Camera_Fit_Area_Geometry:
		geo_types.geometry_destroy(&area.geometry)
	}
	self^ = {}
}

// The same kind of area with equal contents.
@(require_results)
camera_fit_area_equal :: proc(a, b: ^Camera_Fit_Area) -> bool {
	switch &area in a {
	case mln_style.Lat_Lng_Bounds:
		other, ok := &b.(mln_style.Lat_Lng_Bounds)
		return ok && mln_style.lat_lng_bounds_equal(&area, other)
	case [dynamic]mln_style.Lat_Lng:
		other, ok := &b.([dynamic]mln_style.Lat_Lng)
		return ok && slice.equal(area[:], other[:])
	case Camera_Fit_Area_Geometry:
		other, ok := &b.(Camera_Fit_Area_Geometry)
		return ok && geo_types.geometry_equal(&area.geometry, &other.geometry)
	}
	return false
}

// Moves the camera to fit an area: `Camera_Update`'s counterpart for
// `map_fit_camera`.
Camera_Fit_Update :: struct {
	mode:      Camera_Update_Mode,
	fit:       Camera_Fit_Options,
	animation: Animation_Options,
}

// What a change of the viewport's padding keeps in place.
Padding_Keep :: enum {
	// The center's location, which moves with the focal point: what the
	// camera looks at stays in the middle of what the user can see, as when
	// a keyboard or a sheet opens.
	Center,
	// The picture at the new focal point: the location drawn there, over
	// terrain that clamps the center the ground drawn there, becomes the
	// center and stays where it is on screen, as when a panel slides over a
	// place the user is looking at. An unpitched flat map keeps what it
	// draws at the center's height in place too; what draws above or below
	// it, and the rest of the picture in a pitched view or on the globe,
	// shifts with the perspective. Where the new focal point shows no
	// location, as in the sky of a pitched view or in the space around the
	// globe, and while an animation moves the center along its own path, as
	// a flight does, the center stays where it is.
	Picture,
}

// How the map orients and projects its view. A setting that is nil
// keeps its value.
Viewport_Options :: struct {
	// As `Viewport.padding`.
	padding:                  Maybe(Edge_Insets),
	// What a change of `padding` keeps in place. Read only when `padding` is
	// set.
	padding_keep:             Padding_Keep,
	north_orientation:        Maybe(North_Orientation),
	frustum_offset:           Maybe(Edge_Insets),
	// As `Viewport.center_clamped_to_ground`.
	center_clamped_to_ground: Maybe(bool),
	// As `Viewport.camera_projection`.
	camera_projection:        Maybe(Camera_Projection),
}

// How the map picks the tiles to load, as its snapshot's
// `Tile_Settings` report it. A setting that is nil keeps its value.
Tile_Options :: struct {
	prefetch_zoom_delta: Maybe(u8),
	lod_zoom_tolerance:  Maybe(f64),
	lod_zoom_shift:      Maybe(f64),
}

// The camera that fits `area` in `map_`'s view. Fails with
// `mln_style.Error_Kind.Invalid_Argument` for an empty area,
// for a focus or a margin that isn't valid, and for a margin that leaves
// the focal point outside the frame, as `Camera_Fit_Options` describes.
camera_for :: proc(
	map_: ^Map,
	area: ^Camera_Fit_Area,
	options: ^Camera_Fit_Options,
) -> (
	camera: Camera_Options,
	err: mln_style.Error,
) {
	switch &a in area {
	case mln_style.Lat_Lng_Bounds:
		return map_camera_for_lat_lng_bounds(map_, &a, options)
	case [dynamic]mln_style.Lat_Lng:
		if len(a) == 0 {
			return {}, mln_style.error_invalid_argument("coordinates must not be empty")
		}
		return map_camera_for_lat_lngs(map_, a[:], options)
	case Camera_Fit_Area_Geometry:
		empty := true
		mln_style.for_each_point(&a.geometry, proc(point: ^[2]f64, empty: ^bool) {empty^ = false}, &empty)
		if empty {
			return {}, mln_style.error_invalid_argument("geometry must contain at least one coordinate")
		}
		return map_camera_for_geometry(map_, &a.geometry, options)
	}
	return {}, nil
}

// Moves `map_`'s camera to the one that fits `area`.
@(private)
fit_camera_on :: proc(
	map_: ^Map,
	area: ^Camera_Fit_Area,
	update: ^Camera_Fit_Update,
) -> (
	command: Camera_Command_Id,
	err: mln_style.Error,
) {
	fit := update.fit
	camera := camera_for(map_, area, &fit) or_return
	// A fit leaves running changes of the fields it keeps alone.
	if fit.focus == nil {
		camera.focus = nil
	}
	if fit.bearing == nil {
		camera.bearing = nil
	}
	if fit.pitch == nil {
		camera.pitch = nil
	}
	command = map_update_camera(
		map_,
		&Camera_Update{mode = update.mode, camera = camera, animation = update.animation},
	)
	return command, nil
}

// Hidden: Applies `options` to `map_`'s viewport, leaving nil fields
// unchanged.
set_viewport :: proc(map_: ^Map, options: ^Viewport_Options) {
	snapshot := map_snapshot(map_)
	viewport := snapshot.view.viewport
	map_snapshot_destroy(&snapshot)
	viewport.padding = options.padding.? or_else viewport.padding
	viewport.north_orientation = options.north_orientation.? or_else viewport.north_orientation
	viewport.frustum_offset = options.frustum_offset.? or_else viewport.frustum_offset
	viewport.center_clamped_to_ground = options.center_clamped_to_ground.? or_else viewport.center_clamped_to_ground
	viewport.camera_projection = options.camera_projection.? or_else viewport.camera_projection
	map_set_viewport_keeping(map_, &viewport, options.padding_keep)
}

// Hidden: Applies `options` to `map_`'s tile settings, leaving nil fields
// unchanged.
set_tile_options :: proc(map_: ^Map, options: ^Tile_Options) {
	snapshot := map_snapshot(map_)
	tile := snapshot.tile
	map_snapshot_destroy(&snapshot)
	tile.prefetch_zoom_delta = options.prefetch_zoom_delta.? or_else tile.prefetch_zoom_delta
	tile.lod_zoom_tolerance = options.lod_zoom_tolerance.? or_else tile.lod_zoom_tolerance
	tile.lod_zoom_shift = options.lod_zoom_shift.? or_else tile.lod_zoom_shift
	map_set_tile_settings(map_, &tile)
}
