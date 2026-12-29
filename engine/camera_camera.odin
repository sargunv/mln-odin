package mln_engine

import "core:strings"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// Various options for describing the viewpoint of a map. All fields are
// optional.
// A partial command replaces animations of its specified fields. Omitted
// fields keep their original animation timing. Flights couple center and
// zoom; anchored commands couple center with their specified fields but
// `focus`.
// Replacing any member of a coupled group stops that group.
// Anchor and center points are mutually exclusive, with preference for the
// center point when both are set.
Camera_Options :: struct {
	// Coordinate at the center of the map. Its longitude also picks the copy
	// of the world that the camera is in, which the camera keeps outside
	// -180 to 180, unless the map's bounds or
	// `Constrain_Mode.Width_And_Height` constrain it.
	center:          Maybe(mln_style.Lat_Lng),
	// Altitude of the center of the map, in meters above sea level, which
	// terrain that clamps the center (the map's `center_clamped_to_ground`)
	// decides instead.
	center_altitude: Maybe(f64),
	// Where `center` draws, as a fraction of the visible area, the view less
	// the viewport's padding (`Camera.focus`). Commands animate it as they do
	// the bearing. Must be valid (`focus_is_valid`): a command with a focus
	// that isn't, as with a NaN zoom, doesn't start.
	focus:           Maybe(Focus),
	// Point of reference for `zoom` and `bearing`, assuming an origin at the
	// top-left corner of the view: a command keeps the location under it in
	// place, over terrain the ground drawn there.
	anchor:          Maybe(Screen_Coordinate),
	// Zero-based zoom level. Constrained to the minimum and maximum zoom
	// levels.
	zoom:            Maybe(f64),
	// The rotation from north, in degrees clockwise. In a registered
	// projection, the rotation is from the projection's y axis, which
	// needn't point north.
	bearing:         Maybe(f64),
	// Pitch toward the horizon measured in degrees, with 0 deg resulting in
	// a two-dimensional map.
	pitch:           Maybe(f64),
	// Roll, measured in degrees.
	roll:            Maybe(f64),
	// Field of view, measured in degrees.
	fov:             Maybe(f64),
}

// How a camera fits an area in the map's view.
//
// The fit's frame is the visible area, the view less the viewport's
// padding, less `margin`. The fitted camera draws its center at the focal
// point, its `focus` of the way across the visible area. Its center is
// `center`, or else the one that puts the area's middle there: on the flat
// map, the middle of the box around the area as the fitted camera draws
// it, and on the globe the area's middle on the ground, which is the
// center of bounds, or for other locations the middle of the box around
// them on a map that draws each at its distance and direction from their
// average.
//
// The flat map's fit centers the area's picture on the focal point, not in
// the frame, so that at any tilt `focus` says where the area goes and
// `margin` only how much room it keeps: with the focal point in the
// frame's middle the area fills the frame, and with it elsewhere the area
// reaches the frame's edge on the nearer side. On the globe, a tilted
// camera draws the nearer half of the area larger and the planet curves
// away, so there the area can reach one edge of the frame and leave room
// at the opposite one wherever the focal point is.
//
// The fitted zoom is the highest that keeps the area inside the frame and
// on the ground the view draws, under the flat map's horizon and on the
// side of the globe the camera sees, no higher than `max_zoom`, within the
// map's zoom limits. An area that needs a lower zoom than the limits allow
// gets the lowest, as does one that no zoom shows whole on the globe, or
// that reaches past a focal point on the frame's edge. A tilted camera
// that the lowest zoom stops has the center of the one that would fit the
// area, and draws the area's middle off the focal point. Of bounds on the
// globe, the fit keeps the corners and the middles of the edges inside the
// frame, and the edges bulge past it a little between them.
//
// A fit fails with `mln_style.Error_Kind.Invalid_Argument` where the
// frame is empty or the focal point is outside it.
Camera_Fit_Options :: struct {
	// The space to leave between the area and each edge of the visible
	// area. It doesn't move the focal point: a fit meant to center the area
	// in a frame off the visible area's middle sets `focus` to the frame's
	// middle.
	margin:   Edge_Insets,
	// The fitted camera's focus. nil keeps the map's.
	focus:    Maybe(Focus),
	// The fitted camera's center, which the area fits around, as a
	// navigation camera follows its location with the route ahead in view.
	// nil is the center that puts the area's middle at the focal
	// point.
	center:   Maybe(mln_style.Lat_Lng),
	// The rotation from north, in degrees clockwise. In a registered
	// projection, the rotation is from the projection's y axis, which
	// needn't point north. nil keeps the map's.
	bearing:  Maybe(f64),
	// The tilt toward the horizon, in degrees. nil keeps the map's.
	pitch:    Maybe(f64),
	// The highest zoom the fit may choose. The map's zoom limits apply
	// either way.
	max_zoom: Maybe(f64),
}

// Various options for describing a transition between viewpoints with
// animation. All fields are optional; the default values depend on how
// this struct is used.
Animation_Options :: struct {
	// Time to animate to the viewpoint defined herein.
	duration:      Maybe(time.Duration),
	// Average velocity of a `Camera_Update_Mode.Fly` transition, measured
	// in screenfuls per second, assuming a linear timing curve.
	velocity:      Maybe(f64),
	// Zero-based zoom level at the peak of a `Camera_Update_Mode.Fly`
	// transition's flight path.
	min_zoom:      Maybe(f64),
	// The longest a `Camera_Update_Mode.Fly` transition may take: a flight
	// whose duration, set or derived from the velocity, exceeds it jumps
	// instead. nil caps nothing beyond what `time.Duration` holds: a derived
	// duration it can't hold jumps too. Other camera commands ignore it.
	max_duration:  Maybe(time.Duration),
	// The easing timing curve of the transition.
	easing:        Maybe(mln_style.Unit_Bezier),
	// Caller-chosen identity of the command, which
	// `map_cancel_transitions_with_id` matches. Several commands may share
	// one.
	transition_id: Maybe(u64),
}

// How a camera command ended, as the C API's
// `mln_camera_transition_outcome` reports it. A command that ended in more
// than one way reports `.Cancelled` if any of it was cancelled, otherwise
// `.Closed` if any of it was closed, and otherwise `.Replaced` if any of it
// was replaced.
Transition_Outcome :: enum {
	// The camera finished the change.
	Completed,
	// `map_cancel_transitions` or `map_cancel_transitions_with_id`, a
	// gesture's begin or cancel phase, free camera options, or a resize or a
	// change of the viewport's padding that moved the camera back inside its
	// bounds stopped it. A command that fails before it moves the camera also
	// reports this.
	Cancelled,
	// A later command took every field that the command (or a momentum part)
	// was still animating, so it stopped. A later command that takes only
	// some of them leaves it animating the rest.
	Replaced,
	// The map closed before the change ended.
	Closed,
}

// How fast each part of a camera change moves, in its own unit per second.
@(private)
Camera_Velocity :: struct {
	// Logical pixels per second that the map's content moves on screen.
	pan:     Screen_Coordinate,
	// Zoom levels per second.
	zoom:    f64,
	// Degrees per second.
	bearing: f64,
	// Degrees per second.
	pitch:   f64,
}

// How a camera command ended, once every field of it has: completed,
// cancelled, replaced by later commands, or closed with the map. Other
// commands may still be animating. The C API reports the same outcomes.
Transition_End :: struct {
	outcome:    Transition_Outcome,
	// The generation of the first snapshot of the map that shows where the
	// change left the camera, as `mln_runtime`'s map handles report it. 0
	// when the map closed first, and from the map itself, which ends a
	// change before it counts the change's generation.
	generation: u64,
}

// Various options for accessing physical properties of the underlying camera
// entity. A direct access to these properties allows more flexible and
// precise controlling of the camera while also being fully compatible and
// interchangeable with `Camera_Options`. All fields are optional.
Free_Camera_Options :: struct {
	// Position of the camera in the map's world square, whose unit is the
	// width of tile 0/0/0: slightly modified web mercator coordinates on a
	// Mercator map, where 1 unit is the width of the projected world instead
	// of the "mercator meter", and a registered projection's on a map drawn
	// in one. Coordinate [0, 0, 0] is the north-west (top-left) corner and
	// [1, 1, 0] is the south-east (bottom-right) corner. Z coordinate is the
	// altitude in the same units, at the scale the map draws heights at, and
	// must respect minimum and maximum zoom values. Zoom is automatically
	// computed from the altitude (z).
	position:    Maybe([3]f64),
	// Orientation of the camera as a unit quaternion. On a map in a
	// registered projection, it turns from the north of the projection's
	// grid.
	orientation: Maybe(quaternion256),
}

// Where a camera change stands in a gesture, as the C API's
// `mln_gesture_phase` defines it. `.Begin` and `.Update` mark a gesture in
// progress, and `.End` and `.Cancel` end it; a gesture whose end starts
// momentum stays in progress until the momentum ends.
Gesture_Phase :: enum {
	// The change isn't part of a gesture: a command.
	None,
	// The gesture starts. This cancels every running camera animation
	// before the change applies.
	Begin,
	// The gesture continues. To start a gesture that keeps the running
	// animations, start it with this phase instead of `.Begin`.
	Update,
	// The gesture's last change, which may carry its momentum.
	End,
	// The platform cancelled the gesture. This also cancels every running
	// camera animation after the change applies.
	Cancel,
}

// A change to the camera from where it is now, as a gesture makes it
// (the C API's `mln_camera_delta`).
//
// The pan and the anchored change are separate camera commands, because an
// explicit center overrides an anchor; the anchored change reads the camera
// after the pan. The delta's command ends once both have ended.
Camera_Delta :: struct {
	// Moves the map's content this far on the screen, as a drag does.
	offset:         Maybe(Screen_Coordinate),
	// Multiplies the map's scale: 2 zooms in by one level.
	scale:          Maybe(f64),
	// Degrees to add to the bearing.
	bearing:        Maybe(f64),
	// Degrees to add to the pitch.
	pitch:          Maybe(f64),
	// The screen point that `scale`, `bearing` and `pitch` keep in place,
	// and that a drag's `offset` holds: on the globe the location under it
	// follows the drag, and over terrain, in a delta of
	// `Gesture_Phase.None`, the ground drawn under it does, while a flat map
	// moves the same wherever it is held. It needs one of them, and it
	// combines with `offset` and one of the others only in a delta without a
	// duration.
	anchor:         Maybe(Screen_Coordinate),
	// Raw release velocities and anchors when the gesture ends, which only a
	// delta in the `Gesture_Phase.End` phase carries. The map applies its
	// configured `Camera_Momentum` and `Camera_Detents` to the release; snaps
	// apply only to axes the gesture changed. With a release, `animation` may
	// set only its transition id, and the command ends when the resulting
	// momentum does.
	release:        Maybe(Camera_Release),
	animation:      Animation_Options,
	phase:          Gesture_Phase,
	// When set on `Gesture_Phase.Begin` or `Gesture_Phase.Cancel`,
	// interrupts only running transitions tagged with this id (and captures
	// caught glide velocity only from them) instead of all transitions.
	interrupt_only: Maybe(u64),
	// A wheel or key step covers its exact distance even across a detent.
	discrete:       bool,
}

// How `Camera_Update` moves the camera.
Camera_Update_Mode :: enum {
	// At once; the animation's duration is ignored.
	Jump,
	Ease,
	Fly,
}

// Moves the camera to absolute values, as the C API's
// `mln_camera_update` does: the counterpart of `Camera_Delta` for
// commands and gestures that know where the camera should go.
Camera_Update :: struct {
	mode:      Camera_Update_Mode,
	camera:    Camera_Options,
	animation: Animation_Options,
	phase:     Gesture_Phase,
}

// Why a `Camera_Delta` was rejected; `.None` is success.
Camera_Error :: enum {
	None,
	// An offset, anchor, bearing or pitch isn't finite.
	Not_Finite,
	// The scale isn't finite and positive.
	Invalid_Scale,
	// An anchor needs an offset, scale, bearing or pitch to hold in place.
	Anchor_Without_Change,
	// Only a delta in the end phase carries a release.
	Release_Outside_End,
	// A delta with a release sets only its animation's transition id: the
	// release's momentum, not an animation, moves the camera.
	Release_With_Animation,
	// An anchor combines with an offset and a scale, bearing or pitch only
	// in an immediate delta: an anchored ease couples the center with its
	// fields, so it would replace an animated pan.
	Animated_Anchored_Offset,
}

// Writes the message of `err`; `.None` writes nothing.
camera_error_format :: proc(b: ^strings.Builder, err: Camera_Error) {
	switch err {
	case .None:
	case .Not_Finite:
		strings.write_string(b, "camera delta offset, anchor, bearing and pitch must be finite")
	case .Invalid_Scale:
		strings.write_string(b, "camera delta scale must be finite and positive")
	case .Anchor_Without_Change:
		strings.write_string(b, "a camera delta anchor requires scale, bearing, or pitch, or an offset to hold")
	case .Release_Outside_End:
		strings.write_string(b, "only a camera delta in the end phase carries a release")
	case .Release_With_Animation:
		strings.write_string(b, "a camera delta with a release sets only the transition ID of its animation")
	case .Animated_Anchored_Offset:
		strings.write_string(b, "a camera delta anchor combines with offset only in an immediate delta")
	}
}

// Checks the delta. An anchor with only an offset is the point a drag
// holds, which the globe needs.
@(require_results)
camera_delta_validate :: proc(self: ^Camera_Delta) -> Camera_Error {
	finite_point :: proc(point: Maybe(Screen_Coordinate)) -> bool {
		p, ok := point.?
		return !ok || support.is_finite(p)
	}
	if !finite_point(self.offset) ||
	   !finite_point(self.anchor) ||
	   !support.is_finite(self.bearing.? or_else 0.0) ||
	   !support.is_finite(self.pitch.? or_else 0.0) {
		return .Not_Finite
	}
	if scale, ok := self.scale.?; ok && (!support.is_finite(scale) || scale <= 0.0) {
		return .Invalid_Scale
	}
	anchored := self.scale != nil || self.bearing != nil || self.pitch != nil
	if self.anchor != nil && !anchored && self.offset == nil {
		return .Anchor_Without_Change
	}
	if release, ok := &self.release.?; ok {
		if !support.is_finite(release.pan) ||
		   !support.is_finite(release.zoom) ||
		   !support.is_finite(release.bearing) ||
		   !support.is_finite(release.pitch) ||
		   !finite_point(release.pan_anchor) ||
		   !finite_point(release.zoom_anchor) ||
		   !finite_point(release.bearing_anchor) ||
		   !finite_point(release.pitch_anchor) {
			return .Not_Finite
		}
		if self.phase != .End {
			return .Release_Outside_End
		}
		a := &self.animation
		if a.duration != nil || a.velocity != nil || a.min_zoom != nil || a.max_duration != nil || a.easing != nil {
			return .Release_With_Animation
		}
	}
	if self.offset != nil && self.anchor != nil && anchored && (self.animation.duration.? or_else 0) > 0 {
		return .Animated_Anchored_Offset
	}
	return .None
}
