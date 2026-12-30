package mln_examples_common

// The Camera popover's controls, organized into four compact tabs (`Pose`,
// `Limits`, `Elastic`, and `Detents`) mirroring `mln_engine.Camera_Options`,
// `Camera_Limits`, per-axis `Camera_Elasticity`, and `Camera_Detents`.

import "core:math"
import "core:strings"
import "core:time"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

@(private = "file")
Pitch_Limit_Preset :: enum {
	// A ceiling that rises smoothly with the zoom.
	Dynamic,
	// One ceiling at every zoom.
	Fixed,
	// A flat top-down map.
	Flat,
}

@(private = "file")
Bearing_Limit_Preset :: enum {
	// North-up below a zoom, free above.
	Auto,
	Free,
	Locked,
}

// Active tab of the Camera popover.
@(private = "file")
Camera_Tab :: enum {
	Pose,
	Limits,
	Elastic,
	Detents,
}

// Selected axis in the `Detents` tab.
@(private = "file")
Detent_Axis :: enum {
	Bearing,
	Zoom,
	Pitch,
}

@(private = "file")
detent_axis_index :: proc(self: Detent_Axis) -> int {
	@(static, rodata)
	indices := [Detent_Axis]int {
		.Zoom    = 0,
		.Bearing = 1,
		.Pitch   = 2,
	}
	return indices[self]
}

@(private = "file")
detent_axis_spacing_range :: proc(self: Detent_Axis) -> (min_, max_, step: f64, unit: string) {
	switch self {
	case .Bearing:
		return 15.0, 360.0, 15.0, "°"
	case .Zoom:
		return 0.25, 4.0, 0.25, ""
	case .Pitch:
		return 15.0, 90.0, 15.0, "°"
	}
	return
}

@(private = "file")
detent_axis_width_range :: proc(self: Detent_Axis) -> (min_, max_, step: f64, unit: string) {
	switch self {
	case .Bearing:
		return 1.0, 45.0, 1.0, "°"
	case .Zoom:
		return 0.05, 0.50, 0.05, ""
	case .Pitch:
		return 1.0, 30.0, 1.0, "°"
	}
	return
}

// Selected axis in the `Elastic` tab.
@(private = "file")
Elastic_Axis :: enum {
	Pan,
	Zoom,
	Pitch,
	Bearing,
}

@(private = "file")
elastic_axis_overscroll_range :: proc(self: Elastic_Axis) -> (min_, max_, step: f64, unit: string) {
	switch self {
	case .Pan:
		return 10.0, 300.0, 10.0, " px"
	case .Zoom:
		return 0.05, 2.0, 0.05, ""
	case .Pitch:
		return 1.0, 25.0, 1.0, "°"
	case .Bearing:
		return 1.0, 45.0, 1.0, "°"
	}
	return
}

// Camera popover state mirrored from the host map's `mln_engine.Camera_Settings`.
//
// The default is `CAMERA_PANEL_STATE_DEFAULT`, not the zero value.
@(private)
Camera_Panel_State :: struct {
	tab:                   Camera_Tab,
	elastic_axis:          Elastic_Axis,
	detent_axis:           Detent_Axis,
	min_zoom:              f64,
	max_zoom:              f64,
	pitch_preset:          Pitch_Limit_Preset,
	pitch_low_zoom:        f64,
	pitch_high_zoom:       f64,
	pitch_low:             f64,
	pitch_high:            f64,
	bearing_preset:        Bearing_Limit_Preset,
	bearing_min_zoom:      f64,
	bearing_locked:        f64,
	globe_trackball:       bool,
	elasticity:            mln_engine.Camera_Elasticity,
	// Remembers each axis's last enabled elasticity parameters so toggling an
	// axis off and back on restores the user's tuned spring settings.
	remembered_elasticity: mln_engine.Camera_Elasticity,
	// Camera detents indexed by `[zoom, bearing, pitch]`.
	detents:               [3]mln_engine.Detent,
	// Remembers each axis's last enabled detent parameters across toggles.
	remembered_detents:    [3]mln_engine.Detent,
}

@(private)
CAMERA_PANEL_STATE_DEFAULT :: Camera_Panel_State {
	tab                   = .Pose,
	elastic_axis          = .Pan,
	detent_axis           = .Bearing,
	min_zoom              = 0.0,
	max_zoom              = 22.0,
	pitch_preset          = .Dynamic,
	pitch_low_zoom        = 3.0,
	pitch_high_zoom       = 16.0,
	pitch_low             = 0.0,
	pitch_high            = 85.0,
	bearing_preset        = .Auto,
	bearing_min_zoom      = mln_engine.BEARING_LIMIT_DEFAULT_LOCKED_BELOW_ZOOM,
	bearing_locked        = 0.0,
	globe_trackball       = false,
	elasticity            = mln_engine.CAMERA_ELASTICITY_DEFAULT,
	remembered_elasticity = mln_engine.CAMERA_ELASTICITY_DEFAULT,
	detents               = {mln_engine.DETENT_DISABLED, mln_engine.DETENT_BEARING, mln_engine.DETENT_DISABLED},
	remembered_detents    = {mln_engine.DETENT_ZOOM, mln_engine.DETENT_BEARING, mln_engine.DETENT_PITCH},
}

// Synchronizes panel state from the map's live `mln_engine.Camera_Settings`.
// Returns whether any displayed state changed.
@(private)
camera_panel_state_sync_bounds :: proc(self: ^Camera_Panel_State, bounds: ^mln_engine.Camera_Settings) -> bool {
	before := self^
	self.min_zoom = support.clamp_nan(bounds.min_zoom, 0.0, 22.0)
	self.max_zoom = support.clamp_nan(bounds.max_zoom, self.min_zoom, 22.0)
	switch limit in bounds.max_pitch {
	case mln_engine.Pitch_Limit_Curve:
		self.pitch_preset = .Dynamic
		self.pitch_low_zoom = support.clamp_nan(limit.low_zoom, 0.0, 21.5)
		self.pitch_high_zoom = support.clamp_nan(limit.high_zoom, self.pitch_low_zoom + 0.5, 22.0)
		self.pitch_low = support.clamp_nan(limit.low_pitch, 0.0, 85.0)
		self.pitch_high = support.clamp_nan(limit.high_pitch, self.pitch_low, 85.0)
	case f64:
		if limit <= 1e-6 {
			self.pitch_preset = .Flat
		} else {
			self.pitch_preset = .Fixed
			self.pitch_high = support.clamp_nan(limit, 0.0, 85.0)
		}
	}
	switch limit in bounds.bearing {
	case mln_engine.Bearing_Limit_Locked_Below:
		self.bearing_preset = .Auto
		self.bearing_min_zoom = support.clamp_nan(limit.min_zoom, 0.0, 16.0)
		self.bearing_locked = limit.bearing
	case mln_engine.Bearing_Limit_Free:
		self.bearing_preset = .Free
	case mln_engine.Bearing_Limit_Locked:
		self.bearing_preset = .Locked
		self.bearing_locked = limit.bearing
	}
	self.globe_trackball = bounds.globe_pan_mode == .Trackball
	self.detents = {bounds.detents.zoom, bounds.detents.bearing, bounds.detents.pitch}
	for &active, i in self.detents {
		if mln_engine.detent_is_enabled(&active) {
			self.remembered_detents[i] = active
		}
	}
	self.elasticity = bounds.elasticity
	if mln_engine.axis_elasticity_is_enabled(bounds.elasticity.pan) {
		self.remembered_elasticity.pan = bounds.elasticity.pan
	}
	if mln_engine.axis_elasticity_is_enabled(bounds.elasticity.zoom) {
		self.remembered_elasticity.zoom = bounds.elasticity.zoom
	}
	if mln_engine.axis_elasticity_is_enabled(bounds.elasticity.pitch) {
		self.remembered_elasticity.pitch = bounds.elasticity.pitch
	}
	if mln_engine.axis_elasticity_is_enabled(bounds.elasticity.bearing) {
		self.remembered_elasticity.bearing = bounds.elasticity.bearing
	}
	return self^ != before
}

@(private)
camera_panel_state_ui :: proc(self: ^Camera_Panel_State, ui: ^Ui) {
	ui_select(
		ui,
		"camera-tab",
		"",
		&self.tab,
		{
			{.Pose, "pose", "Pose"},
			{.Limits, "limits", "Limits"},
			{.Elastic, "elastic", "Elastic"},
			{.Detents, "detents", "Detents"},
		},
	)
	switch self.tab {
	case .Pose:
		camera_panel_state_pose(self, ui)
	case .Limits:
		camera_panel_state_limits(self, ui)
	case .Elastic:
		camera_panel_state_elastic(self, ui)
	case .Detents:
		camera_panel_state_detents(self, ui)
	}
}

@(private = "file")
camera_panel_state_pose :: proc(self: ^Camera_Panel_State, ui: ^Ui) {
	if value, cx := ui_live_slider(ui, "pitch", "Tilt", .Pitch, 0.0, 85.0); cx != nil {
		mln_engine.map_jump_to(cx.map_, &{pitch = value})
	}
	if value, cx := ui_live_slider(ui, "bearing", "Bearing", .Bearing, -180.0, 180.0); cx != nil {
		mln_engine.map_jump_to(cx.map_, &{bearing = value})
	}
	if value, cx := ui_live_slider(ui, "roll", "Roll", .Roll, -45.0, 45.0); cx != nil {
		mln_engine.map_jump_to(cx.map_, &{roll = value})
	}
	if value, cx := ui_live_slider(ui, "fov", "Field of view", .Fov, 20.0, 70.0); cx != nil {
		mln_engine.map_jump_to(cx.map_, &{fov = value})
	}
	if cx := ui_select(
		ui,
		"globe-pan",
		"Globe pan",
		&self.globe_trackball,
		{{false, "turntable", "Turntable"}, {true, "trackball", "Trackball"}},
	); cx != nil {
		trackball := self.globe_trackball
		options := mln_engine.Camera_Settings_Options {
			globe_pan_mode = mln_engine.Globe_Pan_Mode.Trackball if trackball else .Turntable,
		}
		if trackball {
			options.bearing = mln_engine.Bearing_Limit_Free{}
		}
		camera_panel_state_apply(self, cx.map_, options)
		scene_emit(cx, Host_Request_Set_Globe_Trackball(self.globe_trackball))
	}
}

@(private = "file")
camera_panel_state_limits :: proc(self: ^Camera_Panel_State, ui: ^Ui) {
	if cx := ui_slider(ui, "min-zoom", "Min zoom", &self.min_zoom, 0.0, 22.0, 0.5, ""); cx != nil {
		self.max_zoom = support.max_num(self.max_zoom, self.min_zoom)
		camera_panel_state_apply(self, cx.map_, {min_zoom = self.min_zoom, max_zoom = self.max_zoom})
	}
	if cx := ui_slider(ui, "max-zoom", "Max zoom", &self.max_zoom, 0.0, 22.0, 0.5, ""); cx != nil {
		self.min_zoom = support.min_num(self.min_zoom, self.max_zoom)
		camera_panel_state_apply(self, cx.map_, {min_zoom = self.min_zoom, max_zoom = self.max_zoom})
	}
	if cx := ui_select(
		ui,
		"pitch-limit",
		"Pitch limit",
		&self.pitch_preset,
		{{.Dynamic, "dynamic", "Dynamic"}, {.Fixed, "fixed", "Fixed"}, {.Flat, "flat", "Flat"}},
	); cx != nil {
		camera_panel_state_apply_pitch_limit(self, cx.map_, true)
	}
	if self.pitch_preset != .Flat {
		if cx := ui_slider(ui, "pitch-high", "Max pitch", &self.pitch_high, 0.0, 85.0, 1.0, "°"); cx != nil {
			self.pitch_low = support.min_num(self.pitch_low, self.pitch_high)
			camera_panel_state_apply_pitch_limit(self, cx.map_, false)
		}
	}
	if self.pitch_preset == .Dynamic {
		if cx := ui_slider(ui, "pitch-low-zoom", "Ramp start", &self.pitch_low_zoom, 0.0, 21.5, 0.5, ""); cx != nil {
			self.pitch_high_zoom = support.max_num(self.pitch_high_zoom, self.pitch_low_zoom + 0.5)
			camera_panel_state_apply_pitch_limit(self, cx.map_, false)
		}
		if cx := ui_slider(ui, "pitch-high-zoom", "Ramp end", &self.pitch_high_zoom, 0.5, 22.0, 0.5, ""); cx != nil {
			self.pitch_low_zoom = support.min_num(self.pitch_low_zoom, self.pitch_high_zoom - 0.5)
			camera_panel_state_apply_pitch_limit(self, cx.map_, false)
		}
	}
	if cx := ui_select(
		ui,
		"bearing-limit",
		"Bearing limit",
		&self.bearing_preset,
		{{.Auto, "auto", "Auto"}, {.Free, "free", "Free"}, {.Locked, "locked", "North"}},
	); cx != nil {
		camera_panel_state_apply_bearing_limit(self, cx.map_, true)
	}
	if self.bearing_preset == .Auto {
		if cx := ui_slider(ui, "bearing-min-zoom", "Lock below zoom", &self.bearing_min_zoom, 0.0, 16.0, 0.5, "");
		   cx != nil {
			camera_panel_state_apply_bearing_limit(self, cx.map_, false)
		}
	}
}

@(private = "file")
camera_panel_state_elastic :: proc(self: ^Camera_Panel_State, ui: ^Ui) {
	ui_select(
		ui,
		"elastic-axis",
		"Axis",
		&self.elastic_axis,
		{{.Pan, "pan", "Pan"}, {.Zoom, "zoom", "Zoom"}, {.Pitch, "pitch", "Pitch"}, {.Bearing, "bearing", "Bearing"}},
	)
	axis := elasticity_axis(&self.elasticity, self.elastic_axis)^
	enabled := mln_engine.axis_elasticity_is_enabled(axis)
	if cx := ui_switch(ui, "elastic-enabled", "Enabled", &enabled); cx != nil {
		next := mln_engine.AXIS_ELASTICITY_NONE
		if enabled {
			next = elasticity_axis(&self.remembered_elasticity, self.elastic_axis)^
		}
		camera_panel_state_apply_elasticity(self, cx.map_, next)
	}
	if !enabled {
		return
	}
	min_, max_, step, unit := elastic_axis_overscroll_range(self.elastic_axis)
	if cx := ui_slider(ui, "elastic-overscroll", "Overscroll", &axis.max_overscroll, min_, max_, step, unit);
	   cx != nil {
		camera_panel_state_apply_elasticity(self, cx.map_, axis)
	}
	if cx := ui_slider(ui, "elastic-resistance", "Resistance", &axis.resistance, 0.10, 1.0, 0.05, ""); cx != nil {
		camera_panel_state_apply_elasticity(self, cx.map_, axis)
	}
	ms := time.duration_seconds(axis.response) * 1000.0
	if cx := ui_slider(ui, "elastic-response", "Response", &ms, 100.0, 800.0, 20.0, " ms"); cx != nil {
		axis.response = time.Duration(support.saturating_cast(u64, math.round(ms))) * time.Millisecond
		camera_panel_state_apply_elasticity(self, cx.map_, axis)
	}
	if cx := ui_slider(ui, "elastic-damping", "Damping", &axis.damping_ratio, 0.20, 1.50, 0.05, ""); cx != nil {
		camera_panel_state_apply_elasticity(self, cx.map_, axis)
	}
}

@(private = "file")
camera_panel_state_detents :: proc(self: ^Camera_Panel_State, ui: ^Ui) {
	ui_select(
		ui,
		"detent-axis",
		"Axis",
		&self.detent_axis,
		{{.Bearing, "bearing", "Bearing"}, {.Zoom, "zoom", "Zoom"}, {.Pitch, "pitch", "Pitch"}},
	)
	index := detent_axis_index(self.detent_axis)
	detent := self.detents[index]
	enabled := mln_engine.detent_is_enabled(&detent)
	if cx := ui_switch(ui, "detent-enabled", "Enabled", &enabled); cx != nil {
		camera_panel_state_apply_detent(
			self,
			cx.map_,
			self.remembered_detents[index] if enabled else mln_engine.DETENT_DISABLED,
		)
	}
	if !enabled {
		return
	}
	min_, max_, step, unit := detent_axis_spacing_range(self.detent_axis)
	display: string
	if self.detent_axis == .Zoom {
		display = fixed_text(detent.spacing, 2)
	} else {
		b := strings.builder_make(context.temp_allocator)
		support.write_rust_display_f64(&b, detent.spacing)
		strings.write_string(&b, unit)
		display = strings.to_string(b)
	}
	if spacing, cx := ui_slider_display(ui, "detent-spacing", "Spacing", detent.spacing, min_, max_, step, display);
	   cx != nil {
		detent.spacing = spacing
		camera_panel_state_apply_detent(self, cx.map_, detent)
	}
	min_, max_, step, unit = detent_axis_width_range(self.detent_axis)
	if cx := ui_slider(ui, "detent-width", "Width", &detent.width, min_, max_, step, unit); cx != nil {
		camera_panel_state_apply_detent(self, cx.map_, detent)
	}
	if cx := ui_slider(ui, "detent-strength", "Strength", &detent.strength, 0.05, 1.0, 0.05, ""); cx != nil {
		camera_panel_state_apply_detent(self, cx.map_, detent)
	}
}

@(private = "file")
camera_panel_state_apply_pitch_limit :: proc(self: ^Camera_Panel_State, map_: ^mln_engine.Map, animated: bool) {
	max_pitch: mln_engine.Pitch_Limit
	switch self.pitch_preset {
	case .Dynamic:
		max_pitch = mln_engine.Pitch_Limit_Curve {
			low_zoom   = self.pitch_low_zoom,
			high_zoom  = self.pitch_high_zoom,
			low_pitch  = self.pitch_low,
			high_pitch = self.pitch_high,
			curve      = mln_style.CUBIC_BEZIER_INTERPOLATOR_EASE_IN_OUT,
		}
	case .Fixed:
		max_pitch = self.pitch_high
	case .Flat:
		max_pitch = 0.0
	}
	camera_panel_state_apply(self, map_, {max_pitch = max_pitch, animation = limit_animation(animated)})
}

@(private = "file")
camera_panel_state_apply_bearing_limit :: proc(self: ^Camera_Panel_State, map_: ^mln_engine.Map, animated: bool) {
	bearing: mln_engine.Bearing_Limit
	switch self.bearing_preset {
	case .Auto:
		bearing = mln_engine.Bearing_Limit_Locked_Below {
			min_zoom = self.bearing_min_zoom,
			bearing  = self.bearing_locked,
		}
	case .Free:
		bearing = mln_engine.Bearing_Limit_Free{}
	case .Locked:
		bearing = mln_engine.Bearing_Limit_Locked {
			bearing = self.bearing_locked,
		}
	}
	camera_panel_state_apply(self, map_, {bearing = bearing, animation = limit_animation(animated)})
}

@(private = "file")
camera_panel_state_apply_elasticity :: proc(
	self: ^Camera_Panel_State,
	map_: ^mln_engine.Map,
	axis: mln_engine.Axis_Elasticity,
) {
	elasticity_axis(&self.elasticity, self.elastic_axis)^ = axis
	camera_panel_state_apply(self, map_, {elasticity = self.elasticity})
}

@(private = "file")
camera_panel_state_apply_detent :: proc(self: ^Camera_Panel_State, map_: ^mln_engine.Map, value: mln_engine.Detent) {
	settings := mln_engine.map_camera_settings(map_)
	defer mln_engine.camera_settings_destroy(&settings)
	detents := settings.detents
	switch self.detent_axis {
	case .Zoom:
		detents.zoom = value
	case .Bearing:
		detents.bearing = value
	case .Pitch:
		detents.pitch = value
	}
	camera_panel_state_apply(self, map_, {detents = detents})
}

// Sets `options` on `map_`, ignoring a rejection, then shows what the map has
// now.
@(private = "file")
camera_panel_state_apply :: proc(
	self: ^Camera_Panel_State,
	map_: ^mln_engine.Map,
	options: mln_engine.Camera_Settings_Options,
) {
	options := options
	_ = mln_engine.map_set_camera_settings(map_, &options)
	settings := mln_engine.map_camera_settings(map_)
	defer mln_engine.camera_settings_destroy(&settings)
	camera_panel_state_sync_bounds(self, &settings)
}

// How a preset moves the camera inside its limit.
@(private = "file")
limit_animation :: proc(animated: bool) -> Maybe(mln_engine.Animation_Options) {
	if !animated {
		return nil
	}
	return mln_engine.Animation_Options{duration = 400 * time.Millisecond}
}

// The part of `elasticity` that `axis` names. Borrowed.
@(private = "file")
elasticity_axis :: proc(elasticity: ^mln_engine.Camera_Elasticity, axis: Elastic_Axis) -> ^mln_engine.Axis_Elasticity {
	switch axis {
	case .Pan:
		return &elasticity.pan
	case .Zoom:
		return &elasticity.zoom
	case .Pitch:
		return &elasticity.pitch
	case .Bearing:
		return &elasticity.bearing
	}
	return nil
}

// The bound options that toggle trackball globe panning and free bearing.
@(require_results)
free_bearing_options :: proc(free_bearing: bool) -> mln_engine.Camera_Settings_Options {
	return {
		globe_pan_mode = .Trackball if free_bearing else .Turntable,
		bearing = mln_engine.Bearing_Limit(mln_engine.Bearing_Limit_Free{}) if free_bearing else mln_engine.BEARING_LIMIT_DEFAULT,
	}
}
