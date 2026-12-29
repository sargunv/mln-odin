package mln_engine

import "base:runtime"
import "core:c/libc"
import "core:math"
import "core:strings"
import mln_style "mln:style"
import "mln:support"

// One view of a map: the camera, size and projection that a map snapshot or a
// rendered frame shows.

// A camera with every member set: the camera that a map has, where
// `Camera_Options` is a change to one.
//
// The default is `CAMERA_DEFAULT`, not the zero value.
Camera :: struct {
	// The coordinate at the center. It keeps the copy of the world that the
	// camera is in, so its longitude can be outside -180 to 180.
	center:          mln_style.Lat_Lng,
	// The altitude of the center, in meters above sea level.
	center_altitude: f64,
	// Where the center draws, as a fraction of the visible area, the view
	// less the viewport's `padding` (`Viewport`): the default, (0.5, 0.5), is
	// its middle.
	focus:           Focus,
	zoom:            f64,
	// The rotation from north, in degrees clockwise. In a registered
	// projection, the rotation is from the projection's y axis, which
	// needn't point north.
	bearing:         f64,
	// The tilt toward the horizon, in degrees. 0 looks straight down. A
	// negative pitch, which a gesture stretching past a flat map reaches,
	// leans the camera the other way, toward the bottom of the view.
	pitch:           f64,
	// The roll, in degrees.
	roll:            f64,
	// The vertical field of view, in degrees.
	fov:             f64,
}

// Zero but for `focus`, which is the middle.
CAMERA_DEFAULT :: Camera {
	focus = FOCUS_DEFAULT,
}

// Options that set every member of the camera, and no anchor.
@(require_results)
camera_options_from_camera :: proc(camera: Camera) -> Camera_Options {
	return Camera_Options {
		center = camera.center,
		center_altitude = camera.center_altitude,
		focus = camera.focus,
		zoom = camera.zoom,
		bearing = camera.bearing,
		pitch = camera.pitch,
		roll = camera.roll,
		fov = camera.fov,
	}
}

// A size in logical pixels, and the physical pixels in each logical pixel.
Logical_Extent :: struct {
	size:         mln_style.Size,
	scale_factor: f64,
}

// The size in physical pixels of a target with this extent: each
// dimension times the scale factor, rounded to the nearest pixel, so a
// dimension under half a pixel has none. `ok` is false for an empty size, a
// scale factor that isn't finite and positive, or a dimension too large
// for `u32`.
//
// A host that fits its surface or view to the map's target sizes it by
// this, so that the two agree to the pixel. Rounding keeps a product a
// hair short of a whole number, as with a scale factor rounded to `f32`
// (5/3 as 1.6666666), at that number.
@(require_results)
logical_extent_physical_size :: proc(self: ^Logical_Extent) -> (size: mln_style.Size, ok: bool) {
	if mln_style.size_is_empty(self.size) || !support.is_finite(self.scale_factor) || self.scale_factor <= 0.0 {
		return {}, false
	}
	physical :: proc(self: ^Logical_Extent, logical: u32) -> (size: u32, ok: bool) {
		pixels := math.round(f64(logical) * self.scale_factor)
		if !(pixels <= f64(max(u32))) {
			return 0, false
		}
		return support.saturating_cast(u32, pixels), true
	}
	width := physical(self, self.size.width) or_return
	height := physical(self, self.size.height) or_return
	return {width, height}, true
}

// How a map orients and projects its view onto the screen.
//
// The default is `VIEWPORT_DEFAULT`, not the zero value.
Viewport :: struct {
	// Insets from the view's edges that leave the visible area: the part of
	// the view that the host's layout, such as its safe areas, bars, sheets
	// and keyboard, leaves the map. The camera's `focus` (`Camera`) places
	// the center in it, and fits and flights size themselves to it. It isn't
	// part of the camera: a change applies at once, as a resize does. Each
	// inset is finite and at least 0; the map keeps its padding in place of
	// one that isn't.
	padding:                  Edge_Insets,
	north_orientation:        North_Orientation,
	// Insets that move the vanishing point off the center of the map.
	frustum_offset:           Edge_Insets,
	// Whether the center stands on the terrain, at its height under the
	// center, once that has loaded. The ground decides the altitude, so the
	// camera ignores the altitude it is given, such as the style's
	// `centerAltitude`: at rest the center stands on the ground, and a
	// command eases the altitude onto the ground where it leaves the center.
	// When this is off, every camera keeps the altitude it is given. Over
	// terrain, a command's eye stays above the ground either way. Without
	// terrain it changes nothing. On by default.
	center_clamped_to_ground: bool,
	// How the camera projects the 3D scene onto the screen.
	camera_projection:        Camera_Projection,
}

// Every other member is its zero value.
VIEWPORT_DEFAULT :: Viewport {
	center_clamped_to_ground = true,
}

// Zoom levels in one space each. Differences are zoom deltas. Absolute levels
// can only be compared or subtracted within one zoom space, which `distinct`
// keeps apart; the difference of two levels is
// `f64(a - b)`, and a level less a delta is `zoom - Mercator_Zoom(delta)`.

// Public zoom, which sets the scale at the center and selects the projection.
@(private)
Mercator_Zoom :: distinct f64

@(private, require_results)
mercator_zoom_from_scale :: proc(scale: f64) -> Mercator_Zoom {
	return Mercator_Zoom(scale_zoom(scale))
}

@(private, require_results)
mercator_zoom_to_scale :: proc(self: Mercator_Zoom) -> f64 {
	return zoom_scale(f64(self))
}

// The planet's size on screen.
@(private)
Apparent_Zoom :: distinct f64

// impl(Interpolate)
@(private, require_results)
apparent_zoom_interpolate :: proc(self, to: Apparent_Zoom, t: f64) -> Apparent_Zoom {
	return Apparent_Zoom(mln_style.f64_interpolate(f64(self), f64(to), t))
}

// The ground's scale on screen, as the Web Mercator zoom that shows the
// equator at that scale, which dynamic camera limits read: it measures how
// much ground a view takes in, also in a registered projection whose world
// is much smaller or larger than the Earth.
@(private)
Ground_Zoom :: distinct f64

// What a view draws the map in at one zoom: either a single registered
// `mln_style.Map_Projection` (`from == to`) or a blend between two (`0..=1`).
//
// Style presets such as `"globe"` are resolved before constructing a
// `View_Projection`.
//
// The default is `view_projection_default` (Mercator), not the zero value. Free
// it with `view_projection_destroy`.
View_Projection :: struct {
	from:       mln_style.Map_Projection, // Owned.
	to:         mln_style.Map_Projection, // Owned.
	transition: f64,
}

// Returns memory from `allocator`; free it with `view_projection_destroy`.
@(require_results)
view_projection_clone :: proc(self: ^View_Projection, allocator := context.allocator) -> View_Projection {
	return View_Projection {
		from = mln_style.map_projection_clone(&self.from, allocator),
		to = mln_style.map_projection_clone(&self.to, allocator),
		transition = self.transition,
	}
}

view_projection_destroy :: proc(self: ^View_Projection) {
	mln_style.map_projection_destroy(&self.from)
	mln_style.map_projection_destroy(&self.to)
	self^ = {}
}

@(require_results)
view_projection_equal :: proc(a, b: ^View_Projection) -> bool {
	return(
		mln_style.map_projection_equal(&a.from, &b.from) &&
		mln_style.map_projection_equal(&a.to, &b.to) &&
		a.transition == b.transition \
	)
}

@(require_results)
view_projection_default :: proc() -> View_Projection {
	return view_projection_mercator()
}

// Writes `ViewProjection { from: .., to: .., transition: .. }`, each projection
// as `mln_style.map_projection_debug_format` writes it.
@(private)
view_projection_debug_format :: proc(b: ^strings.Builder, self: ^View_Projection) {
	strings.write_string(b, "ViewProjection { from: ")
	mln_style.map_projection_debug_format(b, &self.from)
	strings.write_string(b, ", to: ")
	mln_style.map_projection_debug_format(b, &self.to)
	strings.write_string(b, ", transition: ")
	support.write_rust_debug_f64(b, self.transition)
	strings.write_string(b, " }")
}

// Web Mercator. Allocates nothing.
@(require_results)
view_projection_mercator :: proc() -> View_Projection {
	return view_projection_single(mln_style.map_projection_mercator())
}

// Spherical vertical perspective. Allocates nothing.
@(require_results)
view_projection_vertical_perspective :: proc() -> View_Projection {
	return view_projection_single(mln_style.map_projection_vertical_perspective())
}

// A single map projection (`from == to`, `transition == 1.0`). Takes ownership
// of `projection`. Returns memory from `allocator`; free it with
// `view_projection_destroy`.
@(require_results)
view_projection_single :: proc(
	projection: mln_style.Map_Projection,
	allocator := context.allocator,
) -> View_Projection {
	projection := projection
	return View_Projection {
		from = mln_style.map_projection_clone(&projection, allocator),
		to = projection,
		transition = 1.0,
	}
}

// A single planar map projection wrapping `world`. Takes ownership of `world`.
// Returns memory from `allocator`; free it with `view_projection_destroy`.
@(require_results)
view_projection_planar :: proc(world: mln_style.World_Mapping, allocator := context.allocator) -> View_Projection {
	return view_projection_single(mln_style.map_projection_planar(world, allocator), allocator)
}

// A blend from `from` (at `transition = 0`) to `to` (at `transition = 1`).
// Takes ownership of `from` and `to` on every path; free the blend with
// `view_projection_destroy`.
//
// Fails with `mln_style.Error_Kind.Invalid_Argument`
// when `transition` isn't finite, or when `from != to` and the pair isn't
// a blend between spherical vertical perspective and Web Mercator.
view_projection_between :: proc(
	from: mln_style.Map_Projection,
	to: mln_style.Map_Projection,
	transition: f64,
) -> (
	projection: View_Projection,
	err: mln_style.Error,
) {
	from, to := from, to
	if !support.is_finite(transition) {
		mln_style.map_projection_destroy(&from)
		mln_style.map_projection_destroy(&to)
		return {}, mln_style.error_invalid_argument("view projection transition must be finite")
	}
	if !mln_style.map_projection_can_blend_with(&from, &to) {
		err = mln_style.error_invalid_argumentf(
			"cannot blend projection \"%s\" into \"%s\"",
			mln_style.map_projection_name(&from),
			mln_style.map_projection_name(&to),
		)
		mln_style.map_projection_destroy(&from)
		mln_style.map_projection_destroy(&to)
		return {}, err
	}
	return View_Projection{from = from, to = to, transition = transition}, nil
}

// Resolves a style `mln_style.Projection_Definition` at `zoom` against
// `registry`. Returns memory from `allocator`; free it with
// `view_projection_destroy`.
//
// Expands style presets like `"globe"` at `zoom` and looks up both
// projection names in `registry` (falling back to built-in Mercator for
// `"mercator"` when `registry` excludes built-ins). Fails when a name
// isn't registered or the pair cannot be blended.
view_projection_from_definition :: proc(
	definition: ^mln_style.Projection_Definition,
	zoom: f64,
	registry: ^mln_style.Style_Registry,
	allocator := context.allocator,
) -> (
	projection: View_Projection,
	err: mln_style.Error,
) {
	if !support.is_finite(definition.transition) {
		return {}, mln_style.error_invalid_argument("view projection transition must be finite")
	}
	// The caller's to destroy.
	lookup :: proc(
		registry: ^mln_style.Style_Registry,
		name: string,
		allocator: runtime.Allocator,
	) -> (
		projection: mln_style.Map_Projection,
		err: mln_style.Error,
	) {
		if registered := mln_style.style_registry_projection(registry, name); registered != nil {
			return mln_style.map_projection_clone(registered, allocator), nil
		}
		mercator := mln_style.Projection_Name(mln_style.PROJECTION_NAME_MERCATOR)
		if name == mln_style.projection_name_as_str(&mercator) {
			return mln_style.map_projection_mercator(), nil
		}
		return {}, mln_style.error_invalid_argumentf("projection \"%s\" isn't registered", name)
	}
	globe := mln_style.Projection_Name(mln_style.PROJECTION_NAME_GLOBE)
	if mln_style.projection_name_equal(&definition.from, &globe) ||
	   mln_style.projection_name_equal(&definition.to, &globe) {
		for end in ([2]^mln_style.Projection_Name{&definition.from, &definition.to}) {
			if !mln_style.projection_name_equal(end, &globe) {
				found := lookup(registry, mln_style.projection_name_as_str(end), allocator) or_return
				defer mln_style.map_projection_destroy(&found)
				mercator := mln_style.map_projection_mercator()
				if !mln_style.map_projection_equal(&found, &mercator) &&
				   !mln_style.map_projection_is_spherical(&found) {
					err = mln_style.error_invalid_argumentf(
						"cannot blend projections \"%s\" and \"%s\"",
						mln_style.projection_name_as_str(&definition.from),
						mln_style.projection_name_as_str(&definition.to),
					)
					return {}, err
				}
			}
		}
	}
	resolved := mln_style.projection_definition_at_zoom(definition, zoom)
	defer mln_style.projection_definition_destroy(&resolved)
	from := lookup(registry, mln_style.projection_name_as_str(&resolved.from), allocator) or_return
	to, to_err := lookup(registry, mln_style.projection_name_as_str(&resolved.to), allocator)
	if to_err != nil {
		mln_style.map_projection_destroy(&from)
		return {}, to_err
	}
	return view_projection_between(from, to, resolved.transition)
}

// The style-spec `[from, to, transition]` definition for this projection.
// Returns memory from `allocator`; free it with
// `mln_style.projection_definition_destroy`.
@(require_results)
view_projection_definition :: proc(
	self: ^View_Projection,
	allocator := context.allocator,
) -> mln_style.Projection_Definition {
	return mln_style.projection_definition_between(
		mln_style.projection_name_clone(&self.from.name),
		mln_style.projection_name_clone(&self.to.name),
		self.transition,
		allocator,
	)
}

// How lng/lat maps to the world square that the view draws in: Mercator's
// for a spherical projection or sphere/Mercator blend, or the planar
// projection's own mapping. Borrowed: valid while `self` lives.
@(require_results)
view_projection_world :: proc(self: ^View_Projection) -> ^mln_style.World_Mapping {
	projection := &self.to if mln_style.map_projection_is_spherical(&self.from) else &self.from
	// `mln_style.map_projection_world` returns a copy: this is the mapping it
	// copies, in place.
	return (&projection.surface.(mln_style.World_Mapping)) or_else &mln_style.mercator
}

@(private = "file", require_results)
view_projection_zoom_offset :: proc(self: ^View_Projection, latitude: f64) -> f64 {
	if view_projection_globe_transition(self) > 0.0 {
		return libc.log2(vertical_perspective_projection_planet_scale(latitude))
	}
	return 0.0
}

// The zoom that sets the planet's screen size at this Mercator zoom.
@(private, require_results)
view_projection_apparent_zoom :: proc(self: ^View_Projection, zoom: Mercator_Zoom, latitude: f64) -> Apparent_Zoom {
	return Apparent_Zoom(f64(zoom) - view_projection_zoom_offset(self, latitude))
}

// The Mercator zoom that gives the same planet size at `latitude`.
@(private, require_results)
view_projection_zoom_for_apparent :: proc(
	self: ^View_Projection,
	apparent: Apparent_Zoom,
	latitude: f64,
) -> Mercator_Zoom {
	return Mercator_Zoom(f64(apparent) + view_projection_zoom_offset(self, latitude))
}

// The zoom that sets the ground's scale at `apparent`: the same on
// Mercator and the globe, and shifted by the size of a registered
// projection's world against the Earth's, from its declared meters.
@(private, require_results)
view_projection_ground_zoom :: proc(self: ^View_Projection, apparent: Apparent_Zoom) -> Ground_Zoom {
	return Ground_Zoom(f64(apparent) + view_projection_ground_zoom_offset(self))
}

// The apparent zoom that gives the ground the scale of `ground`.
@(private, require_results)
view_projection_apparent_for_ground :: proc(self: ^View_Projection, ground: Ground_Zoom) -> Apparent_Zoom {
	return Apparent_Zoom(f64(ground) - view_projection_ground_zoom_offset(self))
}

@(private = "file", require_results)
view_projection_ground_zoom_offset :: proc(self: ^View_Projection) -> f64 {
	return libc.log2(
		mln_style.world_mapping_world_extent_meters(&mln_style.mercator) /
		mln_style.world_mapping_world_extent_meters(view_projection_world(self)),
	)
}

// The change in Mercator zoom between two latitudes at a fixed planet size.
@(private, require_results)
view_projection_zoom_delta_for_latitudes :: proc(self: ^View_Projection, from, to: f64) -> f64 {
	return view_projection_zoom_offset(self, to) - view_projection_zoom_offset(self, from)
}

// 0 on a flat map, 1 on the globe, and in between during the transition
// between them.
@(private, require_results)
view_projection_globe_transition :: proc(self: ^View_Projection) -> f64 {
	share := support.clamp_nan(self.transition, 0.0, 1.0)
	from_sphere := mln_style.map_projection_is_spherical(&self.from)
	to_sphere := mln_style.map_projection_is_spherical(&self.to)
	switch {
	case from_sphere && !to_sphere:
		return 1.0 - share
	case !from_sphere && to_sphere:
		return share
	case from_sphere && to_sphere:
		return 1.0
	}
	return 0.0
}

// One view of a map: its camera, size, viewport, and map projection.
//
// Free it with `map_view_destroy`.
Map_View :: struct {
	camera:     Camera,
	extent:     Logical_Extent,
	viewport:   Viewport,
	// What the view draws the map in.
	projection: View_Projection, // Owned.
}

// Returns memory from `allocator`; free it with `map_view_destroy`.
@(require_results)
map_view_clone :: proc(self: ^Map_View, allocator := context.allocator) -> Map_View {
	view := self^
	view.projection = view_projection_clone(&self.projection, allocator)
	return view
}

map_view_destroy :: proc(self: ^Map_View) {
	view_projection_destroy(&self.projection)
	self^ = {}
}

@(require_results)
map_view_equal :: proc(a, b: ^Map_View) -> bool {
	a_camera, b_camera := a.camera, b.camera
	a_extent, b_extent := a.extent, b.extent
	a_viewport, b_viewport := a.viewport, b.viewport
	return(
		a_camera == b_camera &&
		a_extent == b_extent &&
		a_viewport == b_viewport &&
		view_projection_equal(&a.projection, &b.projection) \
	)
}

// A transform state that shows exactly this view, to convert coordinates
// for it. Returns memory from `allocator`; free it with
// `transform_state_destroy`.
//
// The state takes the camera as it is: it keeps the center's copy of the
// world, and has no bounds and the widest zoom and pitch limits, so no
// constraint of the map that the view came from moves the camera.
//
// An error for a view that no transform can show: a camera member that isn't
// finite, a center that the projection has no place for, a zoom, pitch or
// field of view outside the limits of every map, a focus that isn't
// valid, a padding or frustum offset below zero, an empty size, a scale
// factor that isn't positive, or a camera projection whose parameters
// aren't finite.
map_view_to_state :: proc(
	self: ^Map_View,
	allocator := context.allocator,
) -> (
	state: Transform_State,
	err: mln_style.Error,
) {
	map_view_validate(self) or_return
	camera := &self.camera
	viewport := &self.viewport
	projection := view_projection_clone(&self.projection, allocator)
	world := view_projection_world(&projection)
	scale := mercator_zoom_to_scale(Mercator_Zoom(camera.zoom))
	center_point := mln_style.world_mapping_project_from_center(world, &camera.center, 1.0 / mln_style.TILE_SIZE_D)
	if !support.is_finite(center_point) {
		err = mln_style.error_invalid_argumentf(
			"the projection \"%s\" has no place for the view's center",
			mln_style.world_mapping_name(world),
		)
		view_projection_destroy(&projection)
		return {}, err
	}
	params := View_Params {
		size = self.extent.size,
		padding = viewport.padding,
		frustum_offset = viewport.frustum_offset,
		north_orientation = viewport.north_orientation,
		center_clamped_to_ground = viewport.center_clamped_to_ground,
		camera_projection = viewport.camera_projection,
		projection = projection,
		pose = Pose {
			focus = camera.focus,
			center_point = center_point,
			center_altitude = camera.center_altitude,
			scale = scale,
			bearing = mln_style.deg2rad(camera.bearing),
			pitch = mln_style.deg2rad(camera.pitch),
			roll = mln_style.deg2rad(camera.roll),
			fov = mln_style.deg2rad(camera.fov),
		},
	}
	limits := camera_limits_widest()
	return transform_state_from_parts(params, &limits, allocator), nil
}

when ODIN_TEST {
	// The view that this describes, to draw it or convert coordinates for
	// it. It fails as `map_view_to_state` does. Returns memory from
	// `allocator`; free it with `view_destroy`.
	@(private)
	map_view_to_view :: proc(self: ^Map_View, allocator := context.allocator) -> (view: View, err: mln_style.Error) {
		state := map_view_to_state(self, allocator) or_return
		defer transform_state_destroy(&state)
		return view_clone(&state.view), nil
	}
}

@(private = "file")
map_view_validate :: proc(self: ^Map_View) -> (err: mln_style.Error) {
	// Slack for `scale_zoom`'s 1e-9 integer rounding at the polar globe floor.
	GLOBE_MIN_ZOOM_TOLERANCE :: f64(1e-8)
	camera := &self.camera
	members := [6]f64{camera.center_altitude, camera.zoom, camera.bearing, camera.pitch, camera.roll, camera.fov}
	if !support.is_finite(members) {
		return mln_style.error_invalid_argument("view camera members must be finite")
	}
	globe := view_projection_globe_transition(&self.projection) > 0.0
	// A globe can publish zooms down to its polar floor even at lower
	// latitudes (e.g. when `Screen` bounds clamp the center after choosing
	// zoom).
	min_zoom: f64
	if globe {
		min_zoom =
			f64(view_projection_zoom_for_apparent(&self.projection, Apparent_Zoom(MIN_ZOOM), mln_style.LATITUDE_MAX)) -
			GLOBE_MIN_ZOOM_TOLERANCE
	} else {
		min_zoom = MIN_ZOOM
	}
	within :: proc(value, low, high: f64) -> bool {
		return value >= low && value <= high
	}
	if !within(camera.zoom, min_zoom, MAX_ZOOM) ||
	   !within(camera.pitch, -mln_style.rad2deg(PITCH_MAX), mln_style.rad2deg(PITCH_MAX)) ||
	   !within(camera.fov, mln_style.rad2deg(MIN_FIELD_OF_VIEW), mln_style.rad2deg(MAX_FIELD_OF_VIEW)) {
		return mln_style.error_invalid_argument(
			"view camera zoom, pitch and field of view must be within the limits of a map",
		)
	}
	if !focus_is_valid(camera.focus) {
		return mln_style.error_invalid_argument("view camera focus must be within 0 and 1")
	}
	if !edge_insets_is_valid(&self.viewport.padding) || !edge_insets_is_valid(&self.viewport.frustum_offset) {
		return mln_style.error_invalid_argument("view padding and frustum offset must be finite and at least 0")
	}
	extent := &self.extent
	if mln_style.size_is_empty(extent.size) || !support.is_finite(extent.scale_factor) || extent.scale_factor <= 0.0 {
		return mln_style.error_invalid_argument("view extent dimensions and scale factor must be positive")
	}
	if !camera_projection_is_finite(self.viewport.camera_projection) {
		return mln_style.error_invalid_argument("view camera projection parameters must be finite")
	}
	return nil
}
