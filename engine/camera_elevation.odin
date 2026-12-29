package mln_engine

import mln_style "mln:style"
import "mln:support"

// The ground of a terrain as a frame drew it, which the map's camera
// stands on. A renderer makes it and hands it to the map; it doesn't change
// once made, so the map reads it on its own thread. Crosses threads.
//
// An implementation embeds this interface and a `support.Arc` header, which
// `owner` points at. Retain with `elevation_retain`, release with
// `elevation_release`. `owner` is nil for a ground that is only ever borrowed.
Elevation :: struct {
	owner:  ^support.Arc, // the implementation's header
	vtable: ^Elevation_VTable,
}

// The methods of `Elevation`.
Elevation_VTable :: struct {
	at:           proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool),
	// nil: `elevation_at`.
	ground_at:    proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool),
	min_at:       proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool),
	surface_at:   proc(self: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool),
	// nil: `elevation_surface_at`.
	clearance_at: proc(self: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool),
	range:        proc(self: ^Elevation) -> (low, high: f64, ok: bool),
	// The mapping, a reference that the caller destroys. nil: Web Mercator.
	world:        proc(self: ^Elevation) -> mln_style.World_Mapping,
}

// The height of the ground at `location`, in meters with the terrain's
// exaggeration, as the frame drew it: by the height rule, from the DEM
// that the tile drawn there read, its own or, while that loads, an
// ancestor's; 0 where the tile draws flat, as before any of them has
// loaded. `ok` is false where no tile was drawn.
@(require_results)
elevation_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return self.vtable.at(self, location)
}

// The height of the ground at `location` that the camera's center
// stands on, in meters with the exaggeration: by the finest DEM data
// loaded there, whatever tiles the frame drew, as `elevation_clearance_at`
// takes heights, so that the center stands the same whichever camera drew
// the frame; else as `elevation_at` gives it. By default, `elevation_at`.
@(require_results)
elevation_ground_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	if self.vtable.ground_at == nil {
		return elevation_at(self, location)
	}
	return self.vtable.ground_at(self, location)
}

// The lowest height, in meters with the exaggeration, of the DEM that
// the tile drawn at `location` read; `ok` is false where no tile was drawn.
@(require_results)
elevation_min_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return self.vtable.min_at(self, location)
}

// The height of the surface the frame drew at `world`, a zoom-0 point in
// the mapping returned by `elevation_world` (from 0 to 1 across, y
// south, x in the world copy the view shows it in), in meters with the
// exaggeration: as `elevation_at`, but only of the tiles drawn in
// `world`'s copy. `ok` is false where no tile was drawn there.
@(require_results)
elevation_surface_at :: proc(self: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool) {
	return self.vtable.surface_at(self, world)
}

// The height of the ground at `world`, as `elevation_surface_at`
// takes the point, by the finest DEM data loaded there, whatever tiles
// the frame drew: what a camera at rest keeps its eye above, which a
// coarser frame, as of a raised camera, doesn't smooth away. `ok` is false
// where no DEM data has loaded, as under a tile drawn flat before any
// has. By default, the drawn surface.
@(require_results)
elevation_clearance_at :: proc(self: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool) {
	if self.vtable.clearance_at == nil {
		return elevation_surface_at(self, world)
	}
	return self.vtable.clearance_at(self, world)
}

// The lowest and highest ground of the tiles the frame drew, in meters
// with the exaggeration, as their DEM data says, 0 for a tile drawn
// flat: it holds every height `elevation_surface_at` gives
// but along a tile's edge, which reads its neighbors' data within half
// a pixel of the DEM. `ok` is false where no tile was drawn.
@(require_results)
elevation_range :: proc(self: ^Elevation) -> (low, high: f64, ok: bool) {
	return self.vtable.range(self)
}

// The world mapping that this ground's tiles were drawn in. Free it with
// `mln_style.world_mapping_destroy`.
//
// Defaults to Web Mercator.
@(require_results)
elevation_world :: proc(self: ^Elevation) -> mln_style.World_Mapping {
	if self.vtable.world == nil {
		return {} // Web Mercator
	}
	return self.vtable.world(self)
}

// One more strong reference to the implementation. Returns `self`. Nil is allowed.
elevation_retain :: proc(self: ^Elevation) -> ^Elevation {
	return support.arc_clone(self)
}

// Releases one strong reference; the last destroys the implementation.
// Nil is allowed.
elevation_release :: proc(self: ^Elevation) {
	if self != nil {
		support.arc_release(self.owner)
	}
}
