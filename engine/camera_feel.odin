package mln_engine

import "core:math"
import "core:slice"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// Resistance and feedback along camera axes.

// One part of the camera that a gesture moves along a single value.
Camera_Axis :: enum {
	// In zoom levels.
	Zoom,
	// In degrees clockwise from north, or from a registered projection's y
	// axis.
	Bearing,
	// In degrees from looking straight down.
	Pitch,
}

@(private)
CAMERA_AXIS_ALL :: [3]Camera_Axis{.Zoom, .Bearing, .Pitch}

@(private)
camera_axis_index :: proc(self: Camera_Axis) -> int {
	return int(self)
}

@(private)
camera_axis_circular :: proc(self: Camera_Axis) -> bool {
	return self == .Bearing
}

// Preferred stops every `spacing` from `offset`, in the axis's unit, with
// optional mid-gesture magnetic resistance and post-glide settling. Bearing
// stops lie within one turn from `offset`, as notches do.
//
// Inside `±width` of each stop while a continuous gesture moves the axis,
// movement gain dips smoothly to `1 - strength` at the stop (`0.0` =
// pass-through, `1.0` = zero slope at the stop) via a strictly monotonic,
// invertible Hann well with no jump on entry or exit. Once a released
// gesture's glide finishes within `±snap_tolerance` of a stop, the axis
// settles onto it over `snap_duration` (or immediately when zero).
Detent :: struct {
	// Positive distance between stops in the axis's unit, or zero in `DETENT_DISABLED`.
	spacing:        f64,
	// Origin of the detent grid, in the axis's unit.
	offset:         f64,
	// Half-width of the magnetic well on each side of a stop, in the axis's
	// unit. Non-negative; clamped to at most half the cell spacing when
	// applied. Setting `width` or `strength` to `0.0` disables resistance.
	width:          f64,
	// Resistance at the center of the well, in `[0.0, 1.0]`.
	strength:       f64,
	// Non-negative post-glide capture distance around each stop; `0.0`
	// disables snapping.
	snap_tolerance: f64,
	// Duration of the post-glide settle ease; zero settles at once.
	snap_duration:  time.Duration,
}

// No grid, no resistance, and no snap.
DETENT_DISABLED :: Detent{}

// Whole zoom levels: `±0.15` level well at `0.5` strength, snapping within
// `±0.5` over 300 ms.
DETENT_ZOOM :: Detent {
	spacing        = 1.0,
	offset         = 0.0,
	width          = 0.15,
	strength       = 0.5,
	snap_tolerance = 0.5,
	snap_duration  = 300 * time.Millisecond,
}
// Magnetic north (`0°`): `±12°` well at `0.5` strength, snapping within
// `±7°` over 300 ms.
DETENT_BEARING :: Detent {
	spacing        = 360.0,
	offset         = 0.0,
	width          = 12.0,
	strength       = 0.5,
	snap_tolerance = 7.0,
	snap_duration  = 300 * time.Millisecond,
}
// Flat pitch (`0°`): `±10°` well at `0.5` strength, snapping within `±7°`
// over 300 ms.
DETENT_PITCH :: Detent {
	spacing        = 90.0,
	offset         = 0.0,
	width          = 10.0,
	strength       = 0.5,
	snap_tolerance = 7.0,
	snap_duration  = 300 * time.Millisecond,
}

// Whether this detent applies mid-gesture resistance.
@(require_results)
detent_has_resistance :: proc(self: ^Detent) -> bool {
	return self.spacing > 0.0 && self.width > 0.0 && self.strength > 0.0
}

// Whether this detent settles an axis after a glide finishes.
@(require_results)
detent_has_snap :: proc(self: ^Detent) -> bool {
	return self.spacing > 0.0 && self.snap_tolerance > 0.0
}

// Whether this detent applies resistance, snapping, or both.
@(require_results)
detent_is_enabled :: proc(self: ^Detent) -> bool {
	return detent_has_resistance(self) || detent_has_snap(self)
}

@(private)
detent_is_valid :: proc(self: ^Detent) -> bool {
	return(
		self^ == DETENT_DISABLED ||
		support.is_finite(self.spacing) &&
			self.spacing > 0.0 &&
			support.is_finite(self.offset) &&
			support.is_finite(self.width) &&
			self.width >= 0.0 &&
			self.strength >= 0.0 &&
			self.strength <= 1.0 &&
			support.is_finite(self.snap_tolerance) &&
			self.snap_tolerance >= 0.0 \
	)
}

// nil is success; the error lives in temp memory.
@(require_results)
detent_validate :: proc(self: ^Detent) -> mln_style.Error {
	if !detent_is_valid(self) {
		return mln_style.error_invalid_argument(
			"a detent needs positive spacing, finite offset, non-negative width and snap tolerance, and strength in [0, 1]",
		)
	}
	return nil
}

// Returns `(grid, displayed_w, raw_w, debt)` for a detent with resistance;
// `ok` is false if disabled or degenerate.
@(private = "file")
detent_well :: proc(self: ^Detent, circular: bool) -> (grid: Periodic_Grid, displayed_w, raw_w, debt: f64, ok: bool) {
	if !detent_has_resistance(self) {
		return
	}
	grid = periodic_grid_make(self.spacing, self.offset, circular) or_return
	if circular {
		spacing, _, last_gap := periodic_grid_circular_layout(&grid)
		displayed_w = support.min_num(support.min_num(self.width, 0.5 * spacing), 0.5 * last_gap)
	} else {
		displayed_w = support.min_num(self.width, 0.5 * self.spacing)
	}
	if displayed_w <= 0.0 {
		return
	}
	raw_w = displayed_w / (1.0 - 0.5 * self.strength)
	debt = raw_w - displayed_w
	return grid, displayed_w, raw_w, debt, support.is_finite(raw_w)
}

// Maps a continuous raw input `delta` from `current` through the detent
// well, returning the new displayed axis value.
@(private, require_results)
detent_filter :: proc(self: ^Detent, current, delta: f64, circular: bool) -> f64 {
	grid, _, raw_w, debt, has_well := detent_well(self, circular)
	if !has_well {
		return current + delta
	}
	if delta == 0.0 || !support.is_finite(current) || !support.is_finite(delta) {
		return current + delta
	}
	s := self.strength
	result: f64
	if circular {
		spacing, n, _ := periodic_grid_circular_layout(&grid)
		raw_step := spacing + 2.0 * debt
		raw_turn := 360.0 + 2.0 * n * debt
		if !support.is_finite(raw_turn) || raw_turn <= 0.0 {
			return current + delta
		}
		// The stop nearest `x`, displayed and raw, or the turn's end.
		target_at :: proc(x, step, period, n, spacing, raw_step, raw_turn: f64) -> (u, r: f64) {
			index, ok := periodic_grid_circular_target(x, step, period, n)
			if !ok {
				return 360.0, raw_turn
			}
			return index * spacing, index * raw_step
		}
		rel := current - self.offset
		turn := support.floor(rel / 360.0)
		u := rel - turn * 360.0
		target_u, target_r := target_at(u, spacing, 360.0, n, spacing, raw_step, raw_turn)
		r_next := target_r + inv_well(u - target_u, raw_w, s) + delta
		turn_shift := support.floor(r_next / raw_turn)
		r_in_turn := r_next - turn_shift * raw_turn
		next_u, next_r := target_at(r_in_turn, raw_step, raw_turn, n, spacing, raw_step, raw_turn)
		result = self.offset + (turn + turn_shift) * 360.0 + next_u + eval_well(r_in_turn - next_r, raw_w, s)
	} else {
		raw_cell := self.spacing + 2.0 * debt
		if !support.is_finite(raw_cell) || raw_cell <= 0.0 {
			return current + delta
		}
		target := self.offset + support.round((current - self.offset) / self.spacing) * self.spacing
		r_next := inv_well(current - target, raw_w, s) + delta
		shift := support.round(r_next / raw_cell)
		result = target + shift * self.spacing + eval_well(r_next - shift * raw_cell, raw_w, s)
	}
	return result if support.is_finite(result) else current + delta
}

// Instantaneous movement gain `dy / dr ∈ [1 - strength, 1]` at displayed
// value `current`.
@(private, require_results)
detent_gain :: proc(self: ^Detent, current: f64, circular: bool) -> f64 {
	grid, displayed_w, raw_w, _, has_well := detent_well(self, circular)
	if !has_well {
		return 1.0
	}
	if !support.is_finite(current) {
		return 1.0
	}
	y := -periodic_grid_nearest_delta(&grid, current)
	if !support.is_finite(y) || abs(y) >= displayed_w {
		return 1.0
	}
	r := inv_well(y, raw_w, self.strength)
	gain := 1.0 - 0.5 * self.strength * (1.0 + math.cos(math.PI * r / raw_w))
	return gain if support.is_finite(gain) else 1.0
}

// Forward Hann-integral magnetic well: `C^2`-smooth everywhere, strictly
// increasing on `(-∞, +∞)` for all `s ∈ [0, 1]`, with gain `1 - s` at `r = 0`
// and `1` for `|r| >= w`.
@(private = "file")
eval_well :: proc(r, w, s: f64) -> f64 {
	debt := 0.5 * s * w
	if r >= w {
		return r - debt
	} else if r <= -w {
		return r + debt
	}
	return (1.0 - 0.5 * s) * r - (debt / math.PI) * math.sin(math.PI * r / w)
}

// Exact inverse of `eval_well` via closed form outside the well and
// bracketed Newton/bisection inside `[-w, w]`.
@(private = "file")
inv_well :: proc(y, w, s: f64) -> f64 {
	debt := 0.5 * s * w
	y_w := w - debt
	if y >= y_w {
		return y + debt
	}
	if y <= -y_w {
		return y - debt
	}
	sign := support.signum(y)
	target := abs(y)
	lo := f64(0.0)
	hi := w
	r := target * (w / y_w) if y_w > 0.0 else 0.0
	tol := 1e-13 * support.max_num(w, 1.0)
	for _ in 0 ..< 56 {
		// The sine that `eval_well` takes inside the well and the cosine below
		// stay apart: `support.sin_cos` gives other last bits.
		f := eval_well(r, w, s) - target
		if f == 0.0 || hi - lo <= tol {
			break
		}
		if f < 0.0 {
			lo = r
		} else {
			hi = r
		}
		df := 1.0 - 0.5 * s * (1.0 + math.cos(math.PI * r / w))
		step := f / df if df > 0.0 else math.nan_f64()
		newton := r - step
		if newton > lo && newton < hi {
			r = newton
			if abs(step) <= tol {
				break
			}
		} else {
			r = support.midpoint(lo, hi)
		}
	}
	return sign * r
}

// Values every `spacing` from `offset`, in the part's unit, that report a
// `Map_Event`'s `Camera_Notch` as a gesture moves the
// part to or across one, for the host to play as haptic feedback. Bearing
// notches lie within one turn from the offset.
Notch :: struct {
	// Positive.
	spacing: f64,
	offset:  f64,
	// The host's name for the feedback, such as which haptic to play, which
	// the notch's events carry.
	kind:    u32,
}

// A bearing of 0.
NOTCH_NORTH :: Notch {
	spacing = 360.0,
	offset  = 0.0,
	kind    = 0,
}

// nil is success; the error lives in temp memory.
@(require_results)
notch_validate :: proc(self: ^Notch) -> mln_style.Error {
	if !support.is_finite(self.spacing) || self.spacing <= 0.0 || !support.is_finite(self.offset) {
		return mln_style.error_invalid_argument("a notch needs positive spacing and finite offset")
	}
	return nil
}

// Resistance to continuous gestures on each axis.
//
// The default is `CAMERA_DETENTS_DEFAULT`, not the zero value
// (`CAMERA_DETENTS_NONE`).
Camera_Detents :: struct {
	zoom:    Detent,
	bearing: Detent,
	pitch:   Detent,
}

CAMERA_DETENTS_NONE :: Camera_Detents {
	zoom    = DETENT_DISABLED,
	bearing = DETENT_DISABLED,
	pitch   = DETENT_DISABLED,
}
CAMERA_DETENTS_DEFAULT :: Camera_Detents {
	zoom    = CAMERA_DETENTS_NONE.zoom,
	bearing = DETENT_BEARING,
	pitch   = CAMERA_DETENTS_NONE.pitch,
}

@(private)
camera_detents_get :: proc(self: Camera_Detents, axis: Camera_Axis) -> Detent {
	switch axis {
	case .Zoom:
		return self.zoom
	case .Bearing:
		return self.bearing
	case .Pitch:
		return self.pitch
	}
	return {}
}

// nil is success; the error lives in temp memory.
@(require_results)
camera_detents_validate :: proc(self: ^Camera_Detents) -> mln_style.Error {
	detents := [3]Detent{self.zoom, self.bearing, self.pitch}
	for &detent in detents {
		detent_validate(&detent) or_return
	}
	return nil
}

// The maximum number of notch grids on one axis.
MAX_AXIS_NOTCHES :: 8

// Feedback grids in priority order. Coincident notches report the first kind.
//
// The default is `camera_notches_default`, not the zero value
// (`CAMERA_NOTCHES_NONE`). Free it with `camera_notches_destroy`.
//
// Shared, it is a `^Camera_Notches` that `support.arc_create` makes with
// `camera_notches_destroy`; `arc` is zero when it is held by value.
Camera_Notches :: struct {
	using arc: support.Arc,
	zoom:      [dynamic]Notch, // Owned.
	bearing:   [dynamic]Notch, // Owned.
	pitch:     [dynamic]Notch, // Owned.
}

// No notches on any axis: it owns nothing. Its lists have no allocator, so
// give an axis notches by assigning it a list that was made with one.
CAMERA_NOTCHES_NONE :: Camera_Notches{}

// nil is success; the error lives in temp memory.
@(require_results)
camera_notches_validate :: proc(self: ^Camera_Notches) -> mln_style.Error {
	for axis in ([3][]Notch{self.zoom[:], self.bearing[:], self.pitch[:]}) {
		if len(axis) > MAX_AXIS_NOTCHES {
			return mln_style.error_invalid_argument("too many notches on a camera axis")
		}
		for &notch in axis {
			notch_validate(&notch) or_return
		}
	}
	return nil
}

// `NOTCH_NORTH` on the bearing. Its lists are from `allocator`; free it with
// `camera_notches_destroy`.
@(require_results)
camera_notches_default :: proc(allocator := context.allocator) -> Camera_Notches {
	return Camera_Notches {
		zoom = make([dynamic]Notch, allocator),
		bearing = slice.clone_to_dynamic([]Notch{NOTCH_NORTH}, allocator),
		pitch = make([dynamic]Notch, allocator),
	}
}

// A copy to hold by value. Its lists are from `allocator`; free it with
// `camera_notches_destroy`.
@(require_results)
camera_notches_clone :: proc(self: ^Camera_Notches, allocator := context.allocator) -> Camera_Notches {
	return Camera_Notches {
		zoom = slice.clone_to_dynamic(self.zoom[:], allocator),
		bearing = slice.clone_to_dynamic(self.bearing[:], allocator),
		pitch = slice.clone_to_dynamic(self.pitch[:], allocator),
	}
}

// Frees the lists. Leaves the zero value but for `arc`.
camera_notches_destroy :: proc(self: ^Camera_Notches) {
	delete(self.zoom)
	delete(self.bearing)
	delete(self.pitch)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// The same notches in the same order on each axis.
@(require_results)
camera_notches_equal :: proc(a, b: ^Camera_Notches) -> bool {
	axes_a := [3][]Notch{a.zoom[:], a.bearing[:], a.pitch[:]}
	axes_b := [3][]Notch{b.zoom[:], b.bearing[:], b.pitch[:]}
	for axis_a, i in axes_a {
		axis_b := axes_b[i]
		if len(axis_a) != len(axis_b) {
			return false
		}
		// Not `slice.equal`, for which an element equals itself, a NaN too, where
		// both slices are the same.
		for notch_a, j in axis_a {
			if notch_a != axis_b[j] {
				return false
			}
		}
	}
	return true
}

// What moved the camera to a notch.
Notch_Source :: enum {
	Active,
	// A glide, spring or snap after release.
	Momentum,
}

// A feedback point reached or crossed by a gesture.
Camera_Notch :: struct {
	axis:   Camera_Axis,
	// Zoom levels or degrees, with bearings in [0, 360).
	value:  f64,
	kind:   u32,
	source: Notch_Source,
}
