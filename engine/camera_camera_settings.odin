package mln_engine

import mln_style "mln:style"

// Options for updating a map's camera settings (limits, elasticity, detents,
// notches, and momentum). All fields are optional; omitted fields keep their
// current values.
//
// Free it with `camera_settings_options_destroy`.
Camera_Settings_Options :: struct {
	// Sets the latitude and longitude bounds to which the camera is
	// constrained.
	bounds:         Maybe(mln_style.Lat_Lng_Bounds),
	// Sets how the map constrains the camera to the world or `bounds`.
	constrain_mode: Maybe(Constrain_Mode),
	// Sets the maximum zoom level.
	max_zoom:       Maybe(f64),
	// Sets the minimum zoom level.
	min_zoom:       Maybe(f64),
	// Sets the maximum pitch ceiling, in degrees (fixed or zoom-curved).
	max_pitch:      Maybe(Pitch_Limit),
	// Sets the minimum pitch, in degrees.
	min_pitch:      Maybe(f64),
	// Sets the bearing constraint, in degrees.
	bearing:        Maybe(Bearing_Limit),
	// Sets how pan, fling, and anchored zoom move the camera on a globe.
	globe_pan_mode: Maybe(Globe_Pan_Mode),
	// Sets interactive rubber-band and spring-back elasticity (pitch and
	// bearing overscroll in degrees).
	elasticity:     Maybe(Camera_Elasticity),
	// Preferred stops per axis: mid-gesture magnetic resistance and post-glide
	// settling snaps.
	detents:        Maybe(Camera_Detents),
	// Feedback grids reported as camera notch events during interactive motion.
	notches:        Maybe(Camera_Notches), // Owned.
	// Per-axis glide decay rules after a gesture releases.
	momentum:       Maybe(Camera_Momentum),
	// Optional animation used when moving the camera inside newly tightened
	// limits. nil (or a zero duration) jumps immediately.
	animation:      Maybe(Animation_Options),
}

// Returns memory from `allocator`; free it with
// `camera_settings_options_destroy`.
@(require_results)
camera_settings_options_clone :: proc(
	self: ^Camera_Settings_Options,
	allocator := context.allocator,
) -> Camera_Settings_Options {
	cloned := self^
	if notches, ok := &self.notches.?; ok {
		cloned.notches = camera_notches_clone(notches, allocator)
	}
	return cloned
}

// Frees `notches`.
camera_settings_options_destroy :: proc(self: ^Camera_Settings_Options) {
	if notches, ok := &self.notches.?; ok {
		camera_notches_destroy(notches)
	}
	self^ = {}
}

// NaNs differ, bounds compare by `mln_style.lat_lng_bounds_equal`, and notches
// by their contents.
@(require_results)
camera_settings_options_equal :: proc(a, b: ^Camera_Settings_Options) -> bool {
	// Copies, so that a NaN differs from itself also where `a` is `b`.
	x, y := a^, b^
	x_bounds, x_bounded := &x.bounds.?
	y_bounds, y_bounded := &y.bounds.?
	x_notches, x_notched := &x.notches.?
	y_notches, y_notched := &y.notches.?
	return(
		x_bounded == y_bounded &&
		(!x_bounded || mln_style.lat_lng_bounds_equal(x_bounds, y_bounds)) &&
		x.constrain_mode == y.constrain_mode &&
		x.max_zoom == y.max_zoom &&
		x.min_zoom == y.min_zoom &&
		x.max_pitch == y.max_pitch &&
		x.min_pitch == y.min_pitch &&
		x.bearing == y.bearing &&
		x.globe_pan_mode == y.globe_pan_mode &&
		x.elasticity == y.elasticity &&
		x.detents == y.detents &&
		x_notched == y_notched &&
		(!x_notched || camera_notches_equal(x_notches, y_notches)) &&
		x.momentum == y.momentum &&
		x.animation == y.animation \
	)
}

@(private, require_results)
camera_settings_options_has_limit_change :: proc(self: ^Camera_Settings_Options) -> bool {
	return(
		self.bounds != nil ||
		self.constrain_mode != nil ||
		self.max_zoom != nil ||
		self.min_zoom != nil ||
		self.max_pitch != nil ||
		self.min_pitch != nil ||
		self.bearing != nil ||
		self.globe_pan_mode != nil ||
		self.elasticity != nil \
	)
}

@(private, require_results)
camera_settings_options_has_feel_change :: proc(self: ^Camera_Settings_Options) -> bool {
	return self.detents != nil || self.notches != nil || self.momentum != nil
}

// nil is success; the error lives in temp memory.
@(private, require_results)
camera_settings_options_validate_feel :: proc(self: ^Camera_Settings_Options) -> mln_style.Error {
	if detents, ok := &self.detents.?; ok {
		camera_detents_validate(detents) or_return
	}
	if notches, ok := &self.notches.?; ok {
		camera_notches_validate(notches) or_return
	}
	if momentum, ok := &self.momentum.?; ok {
		camera_momentum_validate(momentum) or_return
	}
	return nil
}
