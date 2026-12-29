package mln_engine

import "base:intrinsics"
import "core:math"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// Single constraint domain for camera limits, clamping, rubber-banding,
// elastic spring-back, and periodic target grids across all projections.

@(private = "file")
BEARING_LOCK_HYSTERESIS :: f64(0.25)

// Pans hold the planet at a fixed apparent size through latitude constraints.
@(private)
Zoom_Intent :: union #no_nil {
	Zoom_Intent_Absolute,
	// Keeps the zoom of this apparent size.
	Apparent_Zoom,
}

@(private)
Zoom_Intent_Absolute :: struct {}

// Limit enforcement rule for a single camera axis during placement.
@(private)
Regime :: enum u8 {
	Resting,
	Elastic,
	Physical_Only,
}

// Per-axis limit rules passed to `camera_domain_constrain_pose`.
@(private)
Axis_Regimes :: struct {
	pan:     Regime,
	zoom:    Regime,
	pitch:   Regime,
	bearing: Regime,
}

@(private)
AXIS_REGIMES_RESTING :: Axis_Regimes {
	pan     = .Resting,
	zoom    = .Resting,
	pitch   = .Resting,
	bearing = .Resting,
}
@(private)
AXIS_REGIMES_PHYSICAL :: Axis_Regimes {
	pan     = .Physical_Only,
	zoom    = .Physical_Only,
	pitch   = .Physical_Only,
	bearing = .Physical_Only,
}

// `AXIS_REGIMES_RESTING` with a physical-only bearing.
@(private)
AXIS_REGIMES_BEARING_RETURN :: Axis_Regimes {
	pan     = .Resting,
	zoom    = .Resting,
	pitch   = .Resting,
	bearing = .Physical_Only,
}
// `AXIS_REGIMES_RESTING` with an elastic pitch and bearing.
@(private)
AXIS_REGIMES_POSITION :: Axis_Regimes {
	pan     = .Resting,
	zoom    = .Resting,
	pitch   = .Elastic,
	bearing = .Elastic,
}

@(private, require_results)
axis_regimes_merge :: proc(self, other: Axis_Regimes) -> Axis_Regimes {
	return Axis_Regimes {
		pan = max(self.pan, other.pan),
		zoom = max(self.zoom, other.zoom),
		pitch = max(self.pitch, other.pitch),
		bearing = max(self.bearing, other.bearing),
	}
}

@(private, require_results)
axis_regimes_is_elastic :: proc(self: Axis_Regimes) -> bool {
	return self.pan == .Elastic || self.zoom == .Elastic || self.pitch == .Elastic || self.bearing == .Elastic
}

@(private, require_results)
axis_regimes_has_physical_only :: proc(self: Axis_Regimes) -> bool {
	return(
		self.pan == .Physical_Only ||
		self.zoom == .Physical_Only ||
		self.pitch == .Physical_Only ||
		self.bearing == .Physical_Only \
	)
}

// Hysteresis latch for `Bearing_Limit`.
@(private)
Bearing_Latch :: struct {
	locked: bool,
}

@(private, require_results)
bearing_latch_from_state :: proc(state: ^Transform_State) -> Bearing_Latch {
	domain := transform_state_domain(state)
	_, locked := camera_domain_bearing(&domain, view_ground_zoom(&state.view), nil)
	return {locked = locked}
}

@(private, require_results)
bearing_latch_eval_at :: proc(
	self: Bearing_Latch,
	limit: Bearing_Limit,
	ground: Ground_Zoom,
) -> (
	degrees: f64,
	ok: bool,
) {
	switch l in limit {
	case Bearing_Limit_Free:
	case Bearing_Limit_Locked:
		return l.bearing, true
	case Bearing_Limit_Locked_Below:
		threshold := Ground_Zoom(l.min_zoom)
		if ground < (threshold + Ground_Zoom(BEARING_LOCK_HYSTERESIS) if self.locked else threshold) {
			return l.bearing, true
		}
	}
	return 0, false
}

@(private)
bearing_latch_latch :: proc(
	self: ^Bearing_Latch,
	state: ^Transform_State,
	elastic_zoom: bool,
) -> (
	degrees: f64,
	ok: bool,
) {
	view := &state.view
	ground := view_ground_zoom(view)
	if elastic_zoom {
		projection := &view_params(view).projection
		lat := view_center(view, .Unwrapped).lat
		domain := transform_state_domain(state)
		floor := camera_domain_zoom(&domain, lat, false).rest_min
		ground = support.max_num(
			ground,
			view_projection_ground_zoom(
				projection,
				view_projection_apparent_zoom(projection, Mercator_Zoom(floor), lat),
			),
		)
	}
	degrees, ok = bearing_latch_eval_at(self^, state.limits.bearing, ground)
	self.locked = ok
	return degrees, ok
}

@(private)
bearing_latch_sync :: proc(self: ^Bearing_Latch, state: ^Transform_State) {
	domain := transform_state_domain(state)
	_, self.locked = camera_domain_bearing(&domain, view_ground_zoom(&state.view), nil)
}

@(private)
bearing_latch_set :: proc(self: ^Bearing_Latch, locked: bool) {
	self.locked = locked
}

// Maximum latitude (degrees) for elastic globe pole overscroll.
@(private)
MAX_ELASTIC_GLOBE_LAT :: f64(89.9)
// Maximum pitch (radians) for elastic overscroll (below the 89.25° horizon cap).
@(private)
MAX_ELASTIC_PITCH :: f64(88.0) * f64(math.PI) / f64(180.0)

@(private)
ZOOM_EPS :: Axis_Tolerances {
	pos  = 1e-3,
	vel  = 1e-2,
	over = 1e-9,
	wall = 1e-3,
}
@(private)
ANGLE_EPS :: Axis_Tolerances {
	pos  = f64(0.05) * f64(math.PI) / f64(180.0),
	vel  = f64(0.5) * f64(math.PI) / f64(180.0),
	over = 1e-9,
	wall = 1e-3,
}
@(private)
BEARING_EPS :: Axis_Tolerances {
	pos  = f64(0.05) * f64(math.PI) / f64(180.0),
	vel  = f64(0.5) * f64(math.PI) / f64(180.0),
	over = 1e-6,
	wall = 1e-3,
}
@(private)
FLAT_PAN_EPS :: Axis_Tolerances {
	pos  = 0.5,
	vel  = 20.0,
	over = 1e-4,
	wall = 1.0,
}

@(private = "file")
globe_pan_eps :: proc(dpp: f64) -> Axis_Tolerances {
	flat := FLAT_PAN_EPS
	return Axis_Tolerances {
		pos = support.max_num(flat.pos * dpp, 1e-6),
		vel = support.max_num(flat.vel * dpp, 1e-5),
		over = 1e-6,
		wall = 1e-3,
	}
}

@(private)
Axis_Tolerances :: struct {
	pos:  f64,
	vel:  f64,
	over: f64,
	wall: f64,
}

// 1D constraint specification: resting range, physical safety envelope,
// rubber-band caps/slope, and settling tolerances.
@(private)
Axis_Domain :: struct {
	rest_min:   f64,
	rest_max:   f64,
	phys_min:   f64,
	phys_max:   f64,
	d_low:      f64,
	d_high:     f64,
	resistance: f64,
	eps:        Axis_Tolerances,
}

@(private, require_results)
axis_domain_make :: proc(
	rest_min: f64,
	rest_max: f64,
	phys_min: f64,
	phys_max: f64,
	max_overscroll: f64,
	resistance: f64,
	eps: Axis_Tolerances,
) -> Axis_Domain {
	least := support.min_num(rest_min, rest_max)
	cap_ := support.max_num(max_overscroll, 0.0)
	return Axis_Domain {
		rest_min = least,
		rest_max = rest_max,
		phys_min = phys_min,
		phys_max = phys_max,
		d_low = support.min_num(support.max_num(least - phys_min, 0.0), cap_),
		d_high = support.min_num(support.max_num(phys_max - rest_max, 0.0), cap_),
		resistance = support.clamp_nan(resistance, 0.0, 1.0),
		eps = eps,
	}
}

@(private, require_results)
axis_domain_clamp_resting :: proc(self: Axis_Domain, value: f64) -> f64 {
	return mln_style.clamp_f64(value, self.rest_min, self.rest_max)
}

@(private, require_results)
axis_domain_clamp_physical :: proc(self: Axis_Domain, value: f64) -> f64 {
	return mln_style.clamp_f64(value, self.phys_min, self.phys_max)
}

@(private, require_results)
axis_domain_clamp_elastic :: proc(self: Axis_Domain, value: f64) -> f64 {
	return mln_style.clamp_f64(value, self.rest_min - self.d_low, self.rest_max + self.d_high)
}

// `(rest, displacement, side_cap)` if `value` is outside resting bounds beyond
// `eps.over`.
@(private, require_results)
axis_domain_overscroll :: proc(self: Axis_Domain, value: f64) -> (rest, displacement, side_cap: f64, ok: bool) {
	if value > self.rest_max + self.eps.over {
		return self.rest_max, value - self.rest_max, self.d_high, true
	} else if value < self.rest_min - self.eps.over {
		return self.rest_min, value - self.rest_min, self.d_low, true
	}
	return 0.0, 0.0, 0.0, false
}

@(private, require_results)
axis_domain_is_overscrolled :: proc(self: Axis_Domain, value: f64) -> bool {
	_, _, _, overscrolled := axis_domain_overscroll(self, value)
	return overscrolled
}

// Applies one interactive delta with invertible rubber-band resistance.
@(private, require_results)
axis_domain_step :: proc(self: Axis_Domain, current, delta: f64) -> f64 {
	// `f` past the resting limits by more than `tol`, and `value` inside them.
	mapped :: proc(self: Axis_Domain, value, tol: f64, f: proc(value, max_overscroll, resistance: f64) -> f64) -> f64 {
		wall, d: f64
		if value > self.rest_max + tol {
			wall, d = self.rest_max, self.d_high
		} else if value < self.rest_min - tol {
			wall, d = self.rest_min, self.d_low
		} else {
			return value
		}
		return wall + f(value - wall, d, self.resistance) if d > 0.0 && self.resistance > 0.0 else wall
	}
	return mapped(self, mapped(self, current, 1e-12, rubber_band_inv) + delta, 0.0, rubber_band)
}

// Builds a spring-back plan when `current` is overscrolled on release.
@(private, require_results)
axis_domain_spring_from_release :: proc(
	self: Axis_Domain,
	current: f64,
	v_raw: f64,
	spring: Spring,
) -> Maybe(Axis_Spring_Plan) {
	rest, x0, d_side, ok := axis_domain_overscroll(self, current)
	if !ok {
		return nil
	}
	v0 := cap_spring_velocity(
		x0,
		displayed_release_velocity(v_raw, x0, d_side, self.resistance),
		spring,
		d_side * 0.98,
	)
	duration := spring_settling_duration(spring, x0, v0, self.eps.pos, self.eps.vel)
	return Axis_Spring_Plan {
		rest = rest,
		x0 = x0,
		v0 = v0,
		phys_min = self.phys_min,
		phys_max = self.phys_max,
		spring = spring,
		duration = duration,
	}
}

// Builds a velocity-preserving wall-cushion spring when a momentum step hits a
// resting wall.
@(private, require_results)
axis_domain_spring_from_wall_hit :: proc(
	self: Axis_Domain,
	raw: f64,
	current: f64,
	v_in: f64,
	spring: Spring,
) -> Maybe(Axis_Spring_Plan) {
	if !support.is_finite(v_in) || abs(v_in) <= self.eps.vel {
		return nil
	}
	wall, d_side: f64
	if raw > self.rest_max + self.eps.over && current >= self.rest_max - self.eps.wall && v_in > 0.0 {
		wall, d_side = self.rest_max, self.d_high
	} else if raw < self.rest_min - self.eps.over && current <= self.rest_min + self.eps.wall && v_in < 0.0 {
		wall, d_side = self.rest_min, self.d_low
	} else {
		return nil
	}
	if d_side <= support.max_num(self.eps.over, 1e-6) {
		return nil
	}
	v0 := cap_spring_velocity(0.0, v_in * self.resistance, spring, d_side * 0.9)
	if abs(v0) <= self.eps.vel {
		return nil
	}
	duration := spring_settling_duration(spring, 0.0, v0, self.eps.pos, self.eps.vel)
	if duration == 0 {
		return nil
	}
	return Axis_Spring_Plan {
		rest = wall,
		v0 = v0,
		phys_min = self.phys_min,
		phys_max = self.phys_max,
		spring = spring,
		duration = duration,
	}
}

// Parameters for one axis of an analytical spring-back motion.
@(private)
Axis_Spring_Plan :: struct {
	rest:     f64,
	x0:       f64,
	v0:       f64,
	phys_min: f64,
	phys_max: f64,
	spring:   Spring,
	duration: time.Duration,
}

@(private = "file", require_results)
axis_spring_plan_fixed :: proc(value: f64) -> Axis_Spring_Plan {
	return Axis_Spring_Plan {
		rest = value,
		phys_min = math.NEG_INF_F64,
		phys_max = math.INF_F64,
		spring = SPRING_DEFAULT,
		duration = 0,
	}
}

@(private, require_results)
axis_spring_plan_sample :: proc(self: ^Axis_Spring_Plan, elapsed_secs: f64, finished: bool) -> f64 {
	if finished || self.duration == 0 || elapsed_secs >= time.duration_seconds(self.duration) {
		return self.rest
	}
	disp, _ := spring_sample(self.spring, self.x0, self.v0, elapsed_secs)
	return mln_style.clamp_f64(self.rest + disp, self.phys_min, self.phys_max)
}

// Critically damped orthogonal pan coast (`x0 = -v0 / ω₀`), cushioning corner
// hits when bounded.
@(private, require_results)
coast_axis :: proc(
	cur: f64,
	v0: f64,
	axis: Maybe(Axis_Domain),
	spring: Spring,
	eps: Axis_Tolerances,
) -> Axis_Spring_Plan {
	coast := Spring {
		response      = spring.response,
		damping_ratio = 1.0,
	}
	w0 := spring_angular_frequency(coast)
	if !support.is_finite(v0) || abs(v0) <= eps.vel || w0 <= 0.0 {
		return axis_spring_plan_fixed(cur)
	}
	natural := cur + v0 / w0
	// Where the coast ends, and at what velocity it starts, unless it hits a wall.
	rest, v_eff := natural, v0
	phys_min, phys_max := math.NEG_INF_F64, math.INF_F64
	if a, ok := axis.?; ok {
		wall, d_side, dir: f64
		hit: bool
		if natural > a.rest_max {
			wall, d_side, dir, hit = a.rest_max, a.d_high * 0.9, 1.0, true
		} else if natural < a.rest_min {
			wall, d_side, dir, hit = a.rest_min, a.d_low * 0.9, -1.0, true
		}
		if hit {
			if d_side > 0.0 {
				v_eff = cap_spring_velocity(0.0, v0, coast, d_side)
			} else {
				max_v := support.max_num((wall - cur) * dir, 0.0) * w0
				v_eff = support.clamp_nan(v0, -max_v, max_v)
			}
			rest = wall
		}
		phys_min, phys_max = a.phys_min, a.phys_max
	}
	x0 := cur - rest
	duration := spring_settling_duration(coast, x0, v_eff, eps.pos, eps.vel)
	return Axis_Spring_Plan {
		rest = rest,
		x0 = x0,
		v0 = v_eff,
		phys_min = phys_min,
		phys_max = phys_max,
		spring = coast,
		duration = duration,
	}
}

@(private = "file")
cap_spring_velocity :: proc(x0, v0: f64, spring: Spring, max_excursion: f64) -> f64 {
	if !support.is_finite(v0) || v0 == 0.0 || max_excursion <= 0.0 {
		return 0.0
	}
	if x0 != 0.0 && support.signum(x0) != support.signum(v0) {
		return v0
	}
	remaining := support.max_num(max_excursion - abs(x0), 0.0)
	if remaining <= 0.0 {
		return 0.0
	}
	peak := spring_peak_excursion_from_velocity(spring, v0)
	return v0 * (remaining / peak) if peak > remaining && peak > 0.0 else v0
}

@(private = "file")
displayed_release_velocity :: proc(v_raw, u0, d, resistance: f64) -> f64 {
	if !support.is_finite(v_raw) || v_raw == 0.0 || d <= 0.0 || resistance <= 0.0 {
		return 0.0
	}
	ratio := support.clamp_nan(1.0 - (abs(u0) / d), 0.0, 1.0)
	return v_raw * support.min_num(resistance, 1.0) * ratio * ratio
}

// Insets `[lo, hi]` by `lo_in` on the low side and `hi_in` on the high side.
// When the interval is narrower than `lo_in + hi_in`, collapses to the point
// that balances the overshoot on both sides while staying inside `[lo, hi]`.
@(private = "file")
inset_interval :: proc(lo, hi, lo_in, hi_in: f64) -> [2]f64 {
	low, high := support.min_num(lo, hi), support.max_num(lo, hi)
	a, b := low + lo_in, high - hi_in
	if a <= b {
		return {a, b}
	}
	mid := mln_style.clamp_f64(support.midpoint(a, b), low, high)
	return {mid, mid}
}

// The bounds in pixels at zoom zero. Only the viewport inset depends on
// the chosen scale. Neither the floor nor the inset needs a camera matrix.
@(private = "file")
Screen_Bounds :: struct {
	floor: f64,
	// The low and high end on each axis.
	u:     [2]f64,
	v:     [2]f64,
}

@(private = "file")
screen_bounds_make :: proc(
	world: ^mln_style.World_Mapping,
	center_world_box: mln_style.World_Box,
	size: mln_style.Size,
	rotated_north: bool,
) -> Screen_Bounds {
	valid := mln_style.world_mapping_valid_world_box(world)
	min_, max_ := center_world_box.min, center_world_box.max
	min_x, max_x: f64
	if mln_style.world_mapping_wraps(world) {
		min_x, max_x = min_.x, max_.x
	} else {
		min_x, max_x = support.max_num(min_.x, valid.min.x), support.min_num(max_.x, valid.max.x)
	}
	TILE_SIZE_D :: mln_style.TILE_SIZE_D
	ne := [2]f64{max_x * TILE_SIZE_D, support.max_num(min_.y, valid.min.y) * TILE_SIZE_D}
	sw := [2]f64{min_x * TILE_SIZE_D, support.min_num(max_.y, valid.max.y) * TILE_SIZE_D}
	u_span, v_span := size.width, size.height
	if rotated_north {
		u_span, v_span = size.height, size.width
	}
	floor := scale_zoom(support.max_num(f64(u_span) / (ne.x - sw.x), f64(v_span) / (sw.y - ne.y)))
	return Screen_Bounds{floor = floor, u = {sw.x, ne.x}, v = {ne.y, sw.y}}
}

// The bounds on each axis at `scale`, from the world's center, less the
// view's low and high insets on it (`camera_domain_view_insets`).
@(private = "file")
screen_bounds_inset :: proc(self: Screen_Bounds, u_insets, v_insets: [2]f64, scale: f64) -> (u, v: [2]f64) {
	half := 0.5 * world_size(scale)
	axis :: proc(bounds, insets: [2]f64, scale, half: f64) -> [2]f64 {
		return inset_interval(bounds[0] * scale - half, bounds[1] * scale - half, insets[0], insets[1])
	}
	return axis(self.u, u_insets, scale, half), axis(self.v, v_insets, scale, half)
}

@(private = "file")
center_pixels :: proc(
	world: ^mln_style.World_Mapping,
	center: ^mln_style.Lat_Lng,
	scale: f64,
) -> (
	x, y: f64,
	ok: bool,
) {
	p := mln_style.world_mapping_project_from_center(world, center, scale)
	if !support.is_finite(p) {
		return 0.0, 0.0, false
	}
	return p.x, p.y, true
}

// Limits in the geometry of a candidate projection. All queries are independent
// of the camera matrices, including previews of a different zoom.
//
// Stack-built; never stored.
@(private)
Camera_Domain :: struct {
	limits:           ^Camera_Limits, // Borrowed: valid until the state it reads changes.
	projection:       ^View_Projection, // Borrowed: valid until the state it reads changes.
	size:             mln_style.Size,
	north:            North_Orientation,
	focus:            Focus,
	center_world_box: mln_style.World_Box,
	current:          ^View, // Borrowed: valid until the state it reads changes.
	screen:           Maybe(Screen_Bounds),
}

@(private, require_results)
camera_domain_make :: proc(
	limits: ^Camera_Limits,
	projection: ^View_Projection,
	center_world_box: mln_style.World_Box,
	current: ^View,
) -> Camera_Domain {
	size := view_size(current)
	north := view_north_orientation(current)
	focus := view_focus(current)
	rotated_north := north == .Leftwards || north == .Rightwards
	screen: Maybe(Screen_Bounds)
	if limits.bounds != nil && limits.constrain_mode == .Screen {
		screen = screen_bounds_make(view_projection_world(projection), center_world_box, size, rotated_north)
	}
	return Camera_Domain {
		limits = limits,
		projection = projection,
		size = size,
		north = north,
		focus = focus,
		center_world_box = center_world_box,
		current = current,
		screen = screen,
	}
}

@(private = "file", require_results)
camera_domain_with_focus :: proc(self: Camera_Domain, focus: Focus) -> Camera_Domain {
	domain := self
	domain.focus = focus
	return domain
}

@(private = "file", require_results)
camera_domain_rotated_north :: proc(self: ^Camera_Domain) -> bool {
	return self.north == .Leftwards || self.north == .Rightwards
}

// Distances from the focal point to the edges of the whole view, mapped
// onto world axes as `((west, east), (north, south))` in logical pixels.
@(private = "file", require_results)
camera_domain_view_insets :: proc(self: ^Camera_Domain, focus: Focus) -> (u, v: [2]f64) {
	width, height := f64(self.size.width), f64(self.size.height)
	focal := view_focal_point_for(self.current, focus)
	// Padding may exceed the view's size before a resize; clamping keeps
	// both side insets non-negative and summing to the view's span.
	left := mln_style.clamp_f64(focal.x, 0.0, width)
	right := width - left
	top := mln_style.clamp_f64(focal.y, 0.0, height)
	bottom := height - top
	switch self.north {
	case .Upwards:
		u, v = {left, right}, {top, bottom}
	case .Downwards:
		u, v = {right, left}, {bottom, top}
	case .Rightwards:
		u, v = {top, bottom}, {right, left}
	case .Leftwards:
		u, v = {bottom, top}, {left, right}
	}
	return u, v
}

@(private, require_results)
camera_domain_min_scale_for_mode :: proc(self: ^Camera_Domain, mode: Constrain_Mode, min_scale: f64) -> f64 {
	world := view_projection_world(self.projection)
	if mode == .None ||
	   mode == .Screen ||
	   !mln_style.world_mapping_wraps(world) ||
	   view_projection_globe_transition(self.projection) > 0.0 {
		return min_scale
	}
	valid := mln_style.world_mapping_valid_world_box(world)
	span := f64(self.size.width if camera_domain_rotated_north(self) else self.size.height)
	world_span := (valid.max.y - valid.min.y) * mln_style.TILE_SIZE_D
	if world_span <= 0.0 {
		return min_scale
	}
	return mln_style.fmax(min_scale, span / world_span)
}

@(private, require_results)
camera_domain_min_zoom :: proc(self: ^Camera_Domain) -> Apparent_Zoom {
	min_ := zoom_scale(self.limits.min_zoom)
	floor := camera_domain_min_scale_for_mode(self, self.limits.constrain_mode, min_)
	return Apparent_Zoom(self.limits.min_zoom if floor == min_ else scale_zoom(floor))
}

@(private, require_results)
camera_domain_screen_floor :: proc(self: ^Camera_Domain) -> (zoom: f64, ok: bool) {
	screen := self.screen.? or_return
	if mln_style.size_is_empty(self.size) {
		return 0, false
	}
	return screen.floor, true
}

@(private = "file", require_results)
camera_domain_relaxes_screen_bounds :: proc(self: ^Camera_Domain, regimes: Axis_Regimes) -> bool {
	return(
		regimes.pan != .Resting ||
		(regimes.zoom != .Resting && axis_elasticity_is_enabled(self.limits.elasticity.pan)) \
	)
}

@(private, require_results)
camera_domain_bounds_copy :: proc(self: ^Camera_Domain, center: mln_style.Lat_Lng) -> mln_style.Lat_Lng {
	if bounds, ok := &self.limits.bounds.?;
	   ok && mln_style.world_mapping_wraps(view_projection_world(self.projection)) {
		return mln_style.Lat_Lng(mln_style.lat_lng_bounds_nearest_copy(bounds, center))
	}
	return center
}

@(private, require_results)
camera_domain_screen_zoom :: proc(self: ^Camera_Domain, zoom: Mercator_Zoom, regimes: Axis_Regimes) -> Mercator_Zoom {
	if !camera_domain_relaxes_screen_bounds(self, regimes) || regimes.zoom == .Resting {
		if floor, ok := camera_domain_screen_floor(self); ok {
			return support.max_num(zoom, Mercator_Zoom(support.min_num(floor, self.limits.max_zoom)))
		}
	}
	return zoom
}

// Planning starts at the current center when the screen floor raises
// zoom. Placement always insets the actual center, even after anchoring.
// Returns the clamped center when the screen bounds constrain the preview
// position; only writes `camera.center` (and drops `camera.anchor`) when
// the screen floor raised zoom or the caller asked for a center, so
// anchored and focus-only commands keep their own field ownership.
@(private)
camera_domain_plan_screen :: proc(
	self: ^Camera_Domain,
	camera: ^Camera_Options,
	requested: Mercator_Zoom,
	zoom: Mercator_Zoom,
	regimes: Axis_Regimes,
) -> (
	center: mln_style.Lat_Lng,
	ok: bool,
) {
	bounds := self.screen.? or_return
	if camera_domain_relaxes_screen_bounds(self, regimes) {
		return {}, false
	}
	raised := f64(zoom - requested) > 1e-6
	world := view_projection_world(self.projection)
	place, given := camera.center.?
	if given {
		place = camera_domain_bounds_copy(self, place)
		camera.center = place
	}
	if !given || raised {
		place = view_center(self.current, .Unwrapped)
	}
	scale := mercator_zoom_to_scale(zoom)
	u, v := center_pixels(world, &place, scale) or_return
	focus, focused := camera.focus.?
	if !focused || !focus_is_valid(focus) {
		focus = self.focus
	}
	u_insets, v_insets := camera_domain_view_insets(self, focus)
	u_range, v_range := screen_bounds_inset(bounds, u_insets, v_insets, scale)
	cu := mln_style.clamp_f64(u, u_range[0], u_range[1])
	cv := mln_style.clamp_f64(v, v_range[0], v_range[1])
	if raised || u != cu || v != cv {
		point := [2]f64{cu, cv}
		clamped := mln_style.world_mapping_unproject_from_center(world, &point, scale, .Unwrapped)
		if raised || camera.center != nil {
			camera.anchor = nil
			camera.center = clamped
		}
		return clamped, true
	}
	return {}, false
}

@(private = "file", require_results)
camera_domain_pole_limit :: proc(
	self: ^Camera_Domain,
	apparent: Apparent_Zoom,
	latitude: f64,
) -> (
	latitude_limit: f64,
	ok: bool,
) {
	if self.limits.constrain_mode == .None || view_projection_globe_transition(self.projection) == 0.0 {
		return 0, false
	}
	max_ := view_projection_apparent_zoom(self.projection, Mercator_Zoom(self.limits.max_zoom), latitude)
	latitude_limit = vertical_perspective_projection_max_latitude(
		self.size,
		support.min_num(support.max_num(apparent, camera_domain_min_zoom(self)), max_),
	)
	return latitude_limit, true
}

@(private, require_results)
camera_domain_pan :: proc(self: ^Camera_Domain, zoom: Mercator_Zoom, latitude: f64) -> Pan_Space {
	return pan_space_for_pose(zoom, latitude, self.projection)
}

// Flat / registered 2D center bounds `(u_axis, v_axis)` in world pixels from
// world center at `scale`.
@(private = "file", require_results)
camera_domain_flat_pan_axes :: proc(
	self: ^Camera_Domain,
	scale: f64,
	regimes: Axis_Regimes,
) -> (
	u_axis, v_axis: Maybe(Axis_Domain),
) {
	world, limits, center_world_box := view_projection_world(self.projection), self.limits, self.center_world_box
	wraps := mln_style.world_mapping_wraps(world)
	ws := world_size(scale)
	mode := limits.constrain_mode
	cfg := limits.elasticity.pan
	max_over := cfg.max_overscroll if axis_elasticity_is_enabled(cfg) else 0.0

	if regimes.pan == .Resting && mode == .None && !(wraps && limits.bounds != nil) {
		return nil, nil
	}

	valid := mln_style.world_mapping_valid_world_box(world)
	elastic := mln_style.world_mapping_elastic_world_box(world)
	phys_u := [2]f64{math.NEG_INF_F64, math.INF_F64}
	if !wraps {
		phys_u = {(elastic.min.x - 0.5) * ws, (elastic.max.x - 0.5) * ws}
	}
	phys_v := [2]f64{(elastic.min.y - 0.5) * ws, (elastic.max.y - 0.5) * ws}

	u_insets, v_insets := camera_domain_view_insets(self, self.focus)
	u_range, v_range: Maybe([2]f64)
	bounds, screen := self.screen.?
	if regimes.pan == .Elastic {
		// Even an unbounded axis has a physical edge during overscroll.
		u_range, v_range = phys_u, phys_v
	} else if !camera_domain_relaxes_screen_bounds(self, regimes) && screen {
		u_range, v_range = screen_bounds_inset(bounds, u_insets, v_insets, scale)
	} else if !wraps || (mode != .Screen && limits.bounds != nil) {
		min_, max_ := center_world_box.min, center_world_box.max
		u := [2]f64{min_.x, max_.x}
		if !wraps {
			u = {support.max_num(min_.x, valid.min.x), support.min_num(max_.x, valid.max.x)}
		}
		v := [2]f64{support.max_num(min_.y, valid.min.y), support.min_num(max_.y, valid.max.y)}
		u_range = (u - 0.5) * ws
		v_range = (v - 0.5) * ws
	}

	if wraps && (mode == .Height_Only || mode == .Width_And_Height) {
		inset_range :: proc(range: Maybe([2]f64), lo_w, hi_w: f64, insets: [2]f64, ws: f64) -> [2]f64 {
			limit := inset_interval((lo_w - 0.5) * ws, (hi_w - 0.5) * ws, insets[0], insets[1])
			r, ok := range.?
			if !ok {
				return limit
			}
			return {
				support.clamp_nan(r[0], limit[0], limit[1]), //
				support.clamp_nan(r[1], limit[0], limit[1]),
			}
		}
		v_range = inset_range(v_range, valid.min.y, valid.max.y, v_insets, ws)
		if mode == .Width_And_Height {
			u_range = inset_range(u_range, valid.min.x, valid.max.x, u_insets, ws)
		}
	}

	build :: proc(range: Maybe([2]f64), phys: [2]f64, max_over, resistance: f64) -> Maybe(Axis_Domain) {
		r, ok := range.?
		if !ok {
			return nil
		}
		lo := support.clamp_nan(support.min_num(r[0], r[1]), phys[0], phys[1])
		return axis_domain_make(
			lo,
			support.max_num(lo, support.clamp_nan(support.max_num(r[0], r[1]), phys[0], phys[1])),
			phys[0],
			phys[1],
			max_over,
			resistance,
			FLAT_PAN_EPS,
		)
	}
	return build(u_range, phys_u, max_over, cfg.resistance), build(v_range, phys_v, max_over, cfg.resistance)
}

// Globe 2D center bounds `(lon_axis, lat_axis)` in degrees at `(zoom,
// latitude)`.
@(private = "file", require_results)
camera_domain_globe_pan_axes :: proc(
	self: ^Camera_Domain,
	regimes: Axis_Regimes,
	zoom: Mercator_Zoom,
	latitude: f64,
	lon_dpp: f64,
	lat_dpp: f64,
) -> (
	lon_axis, lat_axis: Maybe(Axis_Domain),
) {
	limits := self.limits
	mode, cfg := limits.constrain_mode, limits.elasticity.pan
	lon_over, lat_over: f64
	if axis_elasticity_is_enabled(cfg) {
		lon_over, lat_over = cfg.max_overscroll * lon_dpp, cfg.max_overscroll * lat_dpp
	}

	max_lat, has_pole_max := camera_domain_pole_limit(
		self,
		view_projection_apparent_zoom(self.projection, zoom, latitude),
		latitude,
	)
	phys_max_lat := support.max_num(max_lat if has_pole_max else MAX_ELASTIC_GLOBE_LAT, MAX_ELASTIC_GLOBE_LAT)

	west, east, south, north: f64
	has_bounds: bool
	if b, ok := &limits.bounds.?; ok && (!camera_domain_relaxes_screen_bounds(self, regimes) || mode != .Screen) {
		has_bounds = true
		if bounds, screen := self.screen.?; screen {
			scale := mercator_zoom_to_scale(zoom)
			u_insets, v_insets := camera_domain_view_insets(self, self.focus)
			u, v := screen_bounds_inset(bounds, u_insets, v_insets, scale)
			world := view_projection_world(self.projection)
			sw_point, ne_point := [2]f64{u[0], v[1]}, [2]f64{u[1], v[0]}
			sw := mln_style.world_mapping_unproject_from_center(world, &sw_point, scale, .Unwrapped)
			ne := mln_style.world_mapping_unproject_from_center(world, &ne_point, scale, .Unwrapped)
			west = support.min_num(sw.lon, ne.lon)
			east = support.max_num(sw.lon, ne.lon)
			south = support.min_num(sw.lat, ne.lat)
			north = support.max_num(sw.lat, ne.lat)
		} else {
			west = support.min_num(b.sw.lon, b.ne.lon)
			east = support.max_num(b.sw.lon, b.ne.lon)
			south = support.min_num(b.sw.lat, b.ne.lat)
			north = support.max_num(b.sw.lat, b.ne.lat)
		}
	}

	if has_bounds {
		lon_axis = axis_domain_make(
			west,
			east,
			math.NEG_INF_F64,
			math.INF_F64,
			lon_over,
			cfg.resistance,
			globe_pan_eps(lon_dpp),
		)
	}
	lat_range: Maybe([2]f64)
	switch {
	case has_bounds && has_pole_max:
		lat_range = [2]f64{support.clamp_nan(south, -max_lat, max_lat), support.clamp_nan(north, -max_lat, max_lat)}
	case has_bounds:
		lat_range = [2]f64{south, north}
	case has_pole_max:
		lat_range = [2]f64{-max_lat, max_lat}
	case regimes.pan == .Elastic:
		lat_range = [2]f64{-phys_max_lat, phys_max_lat}
	}
	if r, ok := lat_range.?; ok {
		lo := support.clamp_nan(support.min_num(r[0], r[1]), -phys_max_lat, phys_max_lat)
		lat_axis = axis_domain_make(
			lo,
			support.max_num(lo, support.clamp_nan(r[1], -phys_max_lat, phys_max_lat)),
			-phys_max_lat,
			phys_max_lat,
			lat_over,
			cfg.resistance,
			globe_pan_eps(lat_dpp),
		)
	}
	return lon_axis, lat_axis
}

@(private, require_results)
camera_domain_zoom :: proc(self: ^Camera_Domain, latitude: f64, relax_screen: bool) -> Axis_Domain {
	limits, projection := self.limits, self.projection
	cfg := limits.elasticity.zoom
	rest_max := limits.max_zoom
	globe := view_projection_globe_transition(projection) > 0.0
	base_rest: f64
	if globe {
		base_rest = f64(view_projection_zoom_for_apparent(projection, Apparent_Zoom(limits.min_zoom), latitude))
	} else {
		base_rest = f64(camera_domain_min_zoom(self))
	}
	screen_floor, has_screen_floor := camera_domain_screen_floor(self)
	raise :: proc(base, rest_max, floor: f64, has_floor: bool) -> f64 {
		return support.max_num(base, support.min_num(floor, rest_max)) if has_floor else base
	}
	rest_min := support.min_num(
		base_rest if relax_screen else raise(base_rest, rest_max, screen_floor, has_screen_floor),
		rest_max,
	)

	base_phys: f64
	if globe {
		base_phys = f64(view_projection_zoom_for_apparent(projection, Apparent_Zoom(MIN_ZOOM), latitude))
	} else {
		min_scale := zoom_scale(MIN_ZOOM)
		floor := camera_domain_min_scale_for_mode(self, limits.constrain_mode, min_scale)
		base_phys = MIN_ZOOM if floor == min_scale else scale_zoom(floor)
	}
	pan_elastic := axis_elasticity_is_enabled(limits.elasticity.pan)
	phys_min := support.min_num(
		base_phys if pan_elastic else raise(base_phys, rest_max, screen_floor, has_screen_floor),
		rest_min,
	)
	max_over := cfg.max_overscroll if axis_elasticity_is_enabled(cfg) else 0.0
	return axis_domain_make(
		rest_min,
		rest_max,
		phys_min,
		support.max_num(MAX_ZOOM, rest_max),
		max_over,
		cfg.resistance,
		ZOOM_EPS,
	)
}

// A fit or free camera needs an angle to solve for its zoom. Apply the
// zoom-dependent ceiling once the center and scale are known.
@(private, require_results)
camera_domain_trial_pitch :: proc(self: ^Camera_Domain, pitch: f64) -> f64 {
	return mln_style.clamp_f64(
		pitch,
		camera_limits_min_pitch_rad(self.limits),
		camera_limits_max_pitch_rad(self.limits),
	)
}

@(private, require_results)
camera_domain_pitch :: proc(self: ^Camera_Domain, ground: Ground_Zoom) -> Axis_Domain {
	limits := self.limits
	cfg := limits.elasticity.pitch
	rest_max := camera_limits_max_pitch_rad_at(limits, ground)
	rest_min := support.min_num(camera_limits_min_pitch_rad(limits), rest_max)
	max_over := axis_elasticity_max_overscroll_rad(cfg) if axis_elasticity_is_enabled(cfg) else 0.0
	return axis_domain_make(
		rest_min,
		rest_max,
		support.min_num(-MAX_ELASTIC_PITCH, rest_min),
		support.max_num(MAX_ELASTIC_PITCH, rest_max),
		max_over,
		cfg.resistance,
		ANGLE_EPS,
	)
}

@(private, require_results)
camera_domain_bearing_lock_axis :: proc(self: ^Camera_Domain) -> Axis_Domain {
	cfg := self.limits.elasticity.bearing
	d := axis_elasticity_max_overscroll_rad(cfg) if axis_elasticity_is_enabled(cfg) else 0.0
	return axis_domain_make(0.0, 0.0, -d, d, d, cfg.resistance, BEARING_EPS)
}

@(private, require_results)
camera_domain_bearing :: proc(
	self: ^Camera_Domain,
	ground: Ground_Zoom,
	latch: Maybe(Bearing_Latch),
) -> (
	radians: f64,
	ok: bool,
) {
	l, latched := latch.?
	if !latched {
		return bearing_limit_locked_bearing_rad_at(self.limits.bearing, ground)
	}
	if !l.locked {
		return 0, false
	}
	bearing := bearing_latch_eval_at(l, self.limits.bearing, ground) or_return
	return mln_style.deg2rad(bearing), true
}

@(private, require_results)
camera_domain_constrain_pose :: proc(
	self: ^Camera_Domain,
	pose: Pose,
	intent: Zoom_Intent,
	regimes: Axis_Regimes,
	latch: Maybe(Bearing_Latch),
) -> Pose {
	pose := pose
	current := &view_params(self.current).pose
	if !support.is_finite(pose.focus.x) {
		pose.focus.x = current.focus.x
	}
	if !support.is_finite(pose.focus.y) {
		pose.focus.y = current.focus.y
	}
	// An easing that overshoots carries the focus past the visible area.
	// Clamp before constraining position so the view edge insets use this
	// pose's focal point.
	pose.focus.x = mln_style.clamp_f64(pose.focus.x, 0.0, 1.0)
	pose.focus.y = mln_style.clamp_f64(pose.focus.y, 0.0, 1.0)
	if center_point, scale, ok := camera_domain_position(self, &pose, intent, regimes); ok {
		pose.center_point = center_point
		pose.scale = scale
	} else {
		pose.center_point = current.center_point
		pose.scale = current.scale
	}
	pose.fov = support.clamp_nan(pose.fov, MIN_FIELD_OF_VIEW, MAX_FIELD_OF_VIEW)
	Field :: struct {
		field:    ^f64,
		fallback: f64,
	}
	fields := [5]Field {
		{&pose.bearing, current.bearing},
		{&pose.pitch, current.pitch},
		{&pose.roll, current.roll},
		{&pose.fov, current.fov},
		{&pose.center_altitude, current.center_altitude},
	}
	for f in fields {
		if !support.is_finite(f.field^) {
			f.field^ = f.fallback
		}
	}
	ground := pose_ground_zoom(&pose, self.projection)
	pitch: f64
	switch regimes.pitch {
	case .Resting:
		pitch = axis_domain_clamp_resting(camera_domain_pitch(self, ground), pose.pitch)
	case .Physical_Only:
		pitch = support.clamp_nan(pose.pitch, PITCH_MIN, PITCH_MAX)
	case .Elastic:
		pitch = pose.pitch
	}
	if abs(pitch - pose.pitch) > 1e-12 {
		pose.pitch = pitch
	}
	if regimes.bearing == .Resting {
		if locked, ok := camera_domain_bearing(self, ground, latch);
		   ok && abs(mln_style.wrap(pose.bearing - locked, -math.PI, math.PI)) > 1e-12 {
			pose.bearing = locked
		}
	}
	return pose
}

// The constrained center point, in world units, and scale of `pose`.
@(private = "file", require_results)
camera_domain_position :: proc(
	self: ^Camera_Domain,
	pose: ^Pose,
	intent: Zoom_Intent,
	regimes: Axis_Regimes,
) -> (
	center_point: [2]f64,
	scale: f64,
	ok: bool,
) {
	if !(support.is_finite(pose.scale) && pose.scale > 0.0 && support.is_finite(pose.center_point)) {
		return {}, 0.0, false
	}
	world := view_projection_world(self.projection)
	original := pose_center(pose, world)
	center := original
	if regimes.pan == .Resting && mln_style.world_mapping_wraps(world) {
		if bounds, bounded := &self.limits.bounds.?; bounded {
			center = mln_style.lat_lng_bounds_constrain(bounds, center)
		}
	}
	lat := center.lat
	relax := camera_domain_relaxes_screen_bounds(self, regimes)
	// The constrained zoom of the pose at `latitude`.
	zoom_at :: proc(
		self: ^Camera_Domain,
		pose: ^Pose,
		intent: Zoom_Intent,
		zoom_regime: Regime,
		relax: bool,
		latitude: f64,
	) -> Mercator_Zoom {
		zoom: Mercator_Zoom
		switch apparent in intent {
		case Zoom_Intent_Absolute:
			zoom = mercator_zoom_from_scale(pose.scale)
		case Apparent_Zoom:
			zoom = view_projection_zoom_for_apparent(self.projection, apparent, latitude)
		}
		switch zoom_regime {
		case .Resting:
			return Mercator_Zoom(axis_domain_clamp_resting(camera_domain_zoom(self, latitude, relax), f64(zoom)))
		case .Elastic:
			return Mercator_Zoom(axis_domain_clamp_physical(camera_domain_zoom(self, latitude, relax), f64(zoom)))
		case .Physical_Only:
			return support.min_num(
				support.max_num(
					zoom,
					view_projection_zoom_for_apparent(self.projection, Apparent_Zoom(MIN_ZOOM), latitude),
				),
				Mercator_Zoom(MAX_ZOOM),
			)
		}
		return zoom
	}
	zoom := zoom_at(self, pose, intent, regimes.zoom, relax, lat)
	scale = mercator_zoom_to_scale(zoom)
	ws := world_size(scale)
	point := pose.center_point
	if center != original {
		point = mln_style.world_mapping_project_from_center(world, &center, 1.0 / mln_style.TILE_SIZE_D)
	}
	x, y := point.x * ws, point.y * ws
	if !support.is_finite(x) || !support.is_finite(y) {
		return {}, 0.0, false
	}
	if regimes.pan == .Physical_Only {
		return point, scale, true
	}

	space := camera_domain_pan(self, zoom, lat)
	domain := camera_domain_with_focus(self^, pose.focus)
	ua, va := pan_space_axes(space, &domain, regimes)
	clamp_ :: proc(value: f64, axis: Maybe(Axis_Domain), pan: Regime) -> f64 {
		a, ok := axis.?
		if !ok {
			return value
		}
		return axis_domain_clamp_physical(a, value) if pan == .Elastic else axis_domain_clamp_resting(a, value)
	}
	switch _ in space {
	case Pan_Space_Globe:
		clamped_lon := clamp_(center.lon, ua, regimes.pan)
		clamped_lat := clamp_(lat, va, regimes.pan)
		if clamped_lat != center.lat {
			scale = mercator_zoom_to_scale(zoom_at(self, pose, intent, regimes.zoom, relax, clamped_lat))
		}
		if clamped_lon != center.lon || clamped_lat != center.lat {
			clamped := mln_style.lat_lng_saturating(clamped_lat, clamped_lon, .Unwrapped)
			point = mln_style.world_mapping_project_from_center(world, &clamped, 1.0 / mln_style.TILE_SIZE_D)
		}
	case Pan_Space_Flat:
		u, v := clamp_(x, ua, regimes.pan), clamp_(y, va, regimes.pan)
		if x != u || y != v {
			point = {u / ws, v / ws}
		}
	}
	if !support.is_finite(point) {
		return {}, 0.0, false
	}
	return point, scale, true
}

// 2D coordinate space for pan elasticity and springs: world pixels from center
// on flat/registered projections, or `(lon, lat)` degrees on the globe.
@(private)
Pan_Space :: union #no_nil {
	Pan_Space_Flat,
	Pan_Space_Globe,
}

@(private)
Pan_Space_Flat :: struct {
	scale: f64,
}

@(private)
Pan_Space_Globe :: struct {
	zoom:    Mercator_Zoom,
	lat:     f64,
	lon_dpp: f64,
	lat_dpp: f64,
}

@(private = "file", require_results)
pan_space_for_pose :: proc(zoom: Mercator_Zoom, lat: f64, projection: ^View_Projection) -> Pan_Space {
	if view_projection_globe_transition(projection) > 0.0 {
		radius_px := vertical_perspective_projection_globe_radius_at(
			view_projection_apparent_zoom(projection, zoom, lat),
		)
		lat_dpp: f64
		if support.is_finite(radius_px) && !(radius_px <= 1e-6) {
			lat_dpp = (f64(180.0) / f64(math.PI)) / radius_px
		}
		lon_dpp := lat_dpp / support.max_num(math.cos(mln_style.deg2rad(lat)), 0.05)
		return Pan_Space_Globe{zoom = zoom, lat = lat, lon_dpp = lon_dpp, lat_dpp = lat_dpp}
	}
	return Pan_Space_Flat{scale = mercator_zoom_to_scale(zoom)}
}

@(private, require_results)
pan_space_coords :: proc(
	self: Pan_Space,
	world: ^mln_style.World_Mapping,
	center: ^mln_style.Lat_Lng,
) -> (
	u, v: f64,
	ok: bool,
) {
	switch space in self {
	case Pan_Space_Flat:
		return center_pixels(world, center, space.scale)
	case Pan_Space_Globe:
		return center.lon, center.lat, true
	}
	return 0.0, 0.0, false
}

@(private, require_results)
pan_space_unproject :: proc(self: Pan_Space, world: ^mln_style.World_Mapping, u, v: f64) -> mln_style.Lat_Lng {
	switch space in self {
	case Pan_Space_Flat:
		point := [2]f64{u, v}
		return mln_style.world_mapping_unproject_from_center(world, &point, space.scale, .Unwrapped)
	case Pan_Space_Globe:
		return mln_style.lat_lng_saturating(v, u, .Unwrapped)
	}
	return {}
}

@(private, require_results)
pan_space_eps :: proc(self: Pan_Space) -> (u_eps, v_eps: Axis_Tolerances) {
	switch space in self {
	case Pan_Space_Flat:
		return FLAT_PAN_EPS, FLAT_PAN_EPS
	case Pan_Space_Globe:
		return globe_pan_eps(space.lon_dpp), globe_pan_eps(space.lat_dpp)
	}
	return {}, {}
}

@(private, require_results)
pan_space_axes :: proc(
	self: Pan_Space,
	domain: ^Camera_Domain,
	regimes: Axis_Regimes,
) -> (
	u_axis, v_axis: Maybe(Axis_Domain),
) {
	switch space in self {
	case Pan_Space_Flat:
		return camera_domain_flat_pan_axes(domain, space.scale, regimes)
	case Pan_Space_Globe:
		return camera_domain_globe_pan_axes(domain, regimes, space.zoom, space.lat, space.lon_dpp, space.lat_dpp)
	}
	return nil, nil
}

@(private)
Pan_Spring_Plan :: struct {
	space: Pan_Space,
	u:     Axis_Spring_Plan,
	v:     Axis_Spring_Plan,
}

@(private, require_results)
pan_spring_plan_duration :: proc(self: ^Pan_Spring_Plan) -> time.Duration {
	return max(self.u.duration, self.v.duration)
}

@(private, require_results)
pan_spring_plan_sample :: proc(
	self: ^Pan_Spring_Plan,
	world: ^mln_style.World_Mapping,
	elapsed_secs: f64,
	finished: bool,
) -> mln_style.Lat_Lng {
	return pan_space_unproject(
		self.space,
		world,
		axis_spring_plan_sample(&self.u, elapsed_secs, finished),
		axis_spring_plan_sample(&self.v, elapsed_secs, finished),
	)
}

@(private, require_results)
pan_spring_plan_rest_center :: proc(self: ^Pan_Spring_Plan, world: ^mln_style.World_Mapping) -> mln_style.Lat_Lng {
	return pan_spring_plan_sample(self, world, 0.0, true)
}

@(private)
pan_spring_plan_shift_longitude :: proc(self: ^Pan_Spring_Plan, delta_deg: f64) {
	delta_u: f64
	switch space in self.space {
	case Pan_Space_Flat:
		delta_u = (delta_deg / mln_style.DEGREES_MAX) * world_size(space.scale)
	case Pan_Space_Globe:
		delta_u = delta_deg
	}
	self.u.rest += delta_u
	self.u.phys_min += delta_u
	self.u.phys_max += delta_u
}

// Spring-back plans built on gesture release (`scalars = [zoom, bearing,
// pitch]`).
@(private)
Release_Springs :: struct {
	pan:     Maybe(Pan_Spring_Plan),
	scalars: [3]Maybe(Axis_Spring_Plan),
}

@(private, require_results)
release_springs_is_empty :: proc(self: ^Release_Springs) -> bool {
	if self.pan != nil {
		return false
	}
	for scalar in self.scalars {
		if scalar != nil {
			return false
		}
	}
	return true
}

// Shared 1D periodic target grid (linear or modulo 360°) for snaps, detents,
// and notches.
@(private)
Periodic_Grid :: struct {
	spacing: f64,
	offset:  f64,
	period:  Maybe(f64),
}

@(private, require_results)
periodic_grid_make :: proc(spacing, offset: f64, circular: bool) -> (grid: Periodic_Grid, ok: bool) {
	if !(support.is_finite(spacing) && spacing > 0.0 && support.is_finite(offset)) {
		return {}, false
	}
	period: Maybe(f64)
	if circular {
		period = 360.0
	}
	return Periodic_Grid{spacing = spacing, offset = offset, period = period}, true
}

// The spacing, the count of grid values in a period, and the gap between the
// last one and the next period's first.
@(private, require_results)
periodic_grid_circular_layout :: proc(self: ^Periodic_Grid) -> (spacing, n, last_gap: f64) {
	period := self.period.? or_else 360.0
	spacing = support.min_num(self.spacing, period)
	count := support.ceil(period / spacing)
	n = support.max_num(count - 1.0, 1.0) if period - (count - 1.0) * spacing <= 1e-9 * spacing else count
	return spacing, n, support.max_num(period - (n - 1.0) * spacing, 0.0)
}

@(private, require_results)
periodic_grid_circular_target :: proc(pos, step, total, n: f64) -> (index: f64, ok: bool) {
	if pos > support.midpoint((n - 1.0) * step, total) {
		return 0, false
	}
	return support.clamp_nan(support.round(pos / step), 0.0, n - 1.0), true
}

@(private, require_results)
periodic_grid_nearest_delta :: proc(self: ^Periodic_Grid, value: f64) -> f64 {
	period, circular := self.period.?
	if !circular {
		return self.offset + support.round((value - self.offset) / self.spacing) * self.spacing - value
	}
	spacing, n, _ := periodic_grid_circular_layout(self)
	rel := value - self.offset
	turn := rel - period * support.floor(rel / period)
	target := period
	if idx, ok := periodic_grid_circular_target(turn, spacing, period, n); ok {
		target = idx * spacing
	}
	return target - turn
}

@(private, require_results)
periodic_grid_signed_delta :: proc(circular: bool, from, to: f64) -> f64 {
	return mln_style.wrap(to - from, -180.0, 180.0) if circular else to - from
}

// First grid value strictly past `begin` in the direction of `end`, up to
// and including `end`.
@(private, require_results)
periodic_grid_first_after :: proc(self: ^Periodic_Grid, begin, end: f64) -> (hit: f64, ok: bool) {
	if !support.is_finite(begin) || !support.is_finite(end) || begin == end {
		return 0, false
	}
	forward := end > begin
	period, circular := self.period.?
	if !circular {
		// Reducing the offset by IEEE remainder keeps the grid phase exact
		// even when `offset` is far from `begin` (e.g., `2^60` or `2^1023`).
		span := Grid_Span {
			origin    = math.mod(self.offset, self.spacing),
			spacing   = self.spacing,
			min_k     = math.NEG_INF_F64,
			max_k     = math.INF_F64,
			max_value = math.INF_F64,
		}
		overflow_v := support.next_up(begin) if forward else support.next_down(begin)
		return grid_span_first_after(&span, begin, end, overflow_v, nil)
	}
	spacing, n, _ := periodic_grid_circular_layout(self)
	last := support.max_num(n - 1.0, 0.0) if support.is_finite(n) else math.INF_F64
	base_offset := mln_style.wrap(self.offset, 0.0, period)
	wrapped_begin := mln_style.wrap(begin, 0.0, period)
	circle := Grid_Circle{begin, period, base_offset, wrapped_begin, forward}
	overflow_v: f64
	if forward {
		target := 0.0 if wrapped_begin == support.next_down(period) else support.next_up(wrapped_begin)
		min_step := mln_style.wrap(target - wrapped_begin, 0.0, period)
		overflow_v = support.max_num(support.next_up(begin), begin + min_step)
	} else {
		target := support.next_down(period) if wrapped_begin == 0.0 else support.next_down(wrapped_begin)
		min_step := mln_style.wrap(wrapped_begin - target, 0.0, period)
		overflow_v = support.min_num(support.next_down(begin), begin - min_step)
	}
	t0 := support.floor((begin - base_offset) / period)
	if !support.is_finite(t0) {
		return 0, false
	}
	turns := [4]f64{t0 - 1.0, t0, t0 + 1.0, t0 + 2.0}
	if !forward {
		turns = {t0 + 1.0, t0, t0 - 1.0, t0 - 2.0}
	}
	for turn in turns {
		origin := base_offset + period * turn
		span := Grid_Span {
			origin    = origin,
			spacing   = spacing,
			max_k     = last,
			max_value = support.next_down(origin + period),
		}
		if value, found := grid_span_first_after(&span, begin, end, overflow_v, &circle); found {
			return value, true
		}
	}
	return 0, false
}

@(private = "file")
Grid_Span :: struct {
	origin:    f64,
	spacing:   f64,
	min_k:     f64,
	max_k:     f64,
	max_value: f64,
}

// The circle that a circular grid's spans lie on, and the search along it.
@(private = "file")
Grid_Circle :: struct {
	begin, period, base_offset, wrapped_begin: f64,
	forward:                                   bool,
}

// The hit that `value` is, wrapped onto the circle, or none when it isn't past
// where the search begins; `step` is its step, when it is one. Every value is a
// hit without a circle.
@(private = "file", require_results)
grid_circle_accept :: proc(self: ^Grid_Circle, value: f64, step: Maybe(f64)) -> (hit: f64, ok: bool) {
	if self == nil {
		return value, true
	}
	k, is_step := step.?
	wrapped := self.base_offset if is_step && k == 0.0 else mln_style.wrap(value, 0.0, self.period)
	if abs(value - self.begin) >= 0.5 * self.period {
		return wrapped, true
	}
	directed: f64
	if self.forward {
		directed = mln_style.wrap(wrapped - self.wrapped_begin, 0.0, self.period)
	} else {
		directed = mln_style.wrap(self.wrapped_begin - wrapped, 0.0, self.period)
	}
	if !(directed > 0.0 && directed <= 0.5 * self.period) {
		return 0, false
	}
	return wrapped, true
}

// The first hit of the span past `begin`, up to `end`: `circle`, nil for a grid
// that isn't circular, tells a hit (`grid_circle_accept`).
@(private = "file")
grid_span_first_after :: proc(
	self: ^Grid_Span,
	begin: f64,
	end: f64,
	overflow_v: f64,
	circle: ^Grid_Circle,
) -> (
	hit: f64,
	ok: bool,
) {
	// What the candidates of one search share.
	Search :: struct {
		span:       ^Grid_Span,
		begin:      f64,
		end:        f64,
		overflow_v: f64,
		forward:    bool,
		circle:     ^Grid_Circle,
	}
	in_bounds :: proc(s: ^Search, k: f64) -> bool {
		return k >= s.span.min_k && k <= s.span.max_k
	}
	past_begin :: proc(s: ^Search, v: f64) -> bool {
		return v > s.begin if s.forward else v < s.begin
	}
	within_end :: proc(s: ^Search, v: f64) -> bool {
		return v <= s.end if s.forward else v >= s.end
	}
	overflow_candidate :: proc(s: ^Search, delta_finite: bool) -> (hit: f64, ok: bool) {
		span := s.span
		min_step := s.overflow_v - s.begin if s.forward else s.begin - s.overflow_v
		if !delta_finite && span.spacing > min_step {
			return 0, false
		}
		v: f64
		if s.forward {
			v = support.max_num(s.overflow_v, s.begin + span.spacing)
		} else {
			v = support.min_num(s.overflow_v, s.begin - span.spacing)
		}
		span_lo := span.origin + span.min_k * span.spacing if support.is_finite(span.min_k) else math.NEG_INF_F64
		span_hi := span.max_value
		if support.is_finite(span.max_k) {
			span_hi = support.min_num(span.origin + span.max_k * span.spacing, span.max_value)
		}
		if !within_end(s, v) || v < span_lo || v > span_hi {
			return 0, false
		}
		return grid_circle_accept(s.circle, v, nil)
	}
	// The search's hit, if it is `found`, or not `decided` after five steps from
	// `first` that neither hit nor end it.
	scan :: proc(s: ^Search, first: f64) -> (hit: f64, found, decided: bool) {
		k := first
		for _ in 0 ..< 5 {
			if !in_bounds(s, k) {
				return 0, false, true
			}
			v := intrinsics.fused_mul_add(k, s.span.spacing, s.span.origin)
			if v > s.span.max_value && s.forward {
				return 0, false, true
			}
			if past_begin(s, v) && v <= s.span.max_value {
				if !within_end(s, v) {
					return 0, false, true
				}
				if accepted, accepts := grid_circle_accept(s.circle, v, k); accepts {
					return accepted, true, true
				}
			}
			k = step_index(k, s.forward)
		}
		return 0, false, false
	}

	forward := end > begin
	search := Search {
		span       = self,
		begin      = begin,
		end        = end,
		overflow_v = overflow_v,
		forward    = forward,
		circle     = circle,
	}
	delta := begin - self.origin
	raw := delta / self.spacing
	if !support.is_finite(raw) {
		return overflow_candidate(&search, support.is_finite(delta))
	}
	initial: f64
	if forward {
		initial = support.max_num(support.floor(raw) - 1.0, self.min_k)
	} else {
		initial = support.min_num(support.ceil(raw) + 1.0, self.max_k)
	}
	if first, found, decided := scan(&search, initial); decided {
		return first, found
	}

	// `spacing` is finer than the floating-point resolution of `origin + x`
	// around `begin`; jump directly to the nearest representable value past `begin`.
	x := overflow_v - self.origin
	for _ in 0 ..< 4 {
		if past_begin(&search, self.origin + x) {
			if _, accepts := grid_circle_accept(circle, self.origin + x, nil); accepts {
				break
			}
		}
		x = support.next_up(x) if forward else support.next_down(x)
	}
	raw_k := x / self.spacing
	if !support.is_finite(raw_k) {
		return overflow_candidate(&search, support.is_finite(x))
	}
	jumped: f64
	if forward {
		jumped = support.max_num(support.ceil(raw_k), self.min_k)
	} else {
		jumped = support.min_num(support.floor(raw_k), self.max_k)
	}
	hit, ok, _ = scan(&search, jumped)
	return hit, ok
}

@(private = "file")
step_index :: proc(k: f64, forward: bool) -> f64 {
	if forward {
		return support.max_num(k + 1.0, support.next_up(k))
	}
	return support.min_num(k - 1.0, support.next_down(k))
}
