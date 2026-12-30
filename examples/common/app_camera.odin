package mln_examples_common

// The Camera popover's controls, organized into four compact tabs (`Pose`,
// `Limits`, `Elastic`, and `Detents`) mirroring `mln_engine.Camera_Options`,
// `Camera_Limits`, per-axis `Camera_Elasticity`, and `Camera_Detents`.

import "core:math"
import "core:time"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// Active tab of the Camera popover.
@(private = "file")
Camera_Tab :: enum {
	Pose,
	Limits,
	Elastic,
	Detents,
}

@(private = "file")
camera_tab_as_str :: proc(self: Camera_Tab) -> string {
	@(static, rodata)
	names := [Camera_Tab]string {
		.Pose    = "pose",
		.Limits  = "limits",
		.Elastic = "elastic",
		.Detents = "detents",
	}
	return names[self]
}

@(private = "file")
camera_tab_parse :: proc(value: string) -> (tab: Camera_Tab, ok: bool) {
	switch value {
	case "pose":
		return .Pose, true
	case "limits":
		return .Limits, true
	case "elastic":
		return .Elastic, true
	case "detents":
		return .Detents, true
	}
	return {}, false
}

// Selected axis in the `Detents` tab.
@(private = "file")
Detent_Axis :: enum {
	Bearing,
	Zoom,
	Pitch,
}

@(private = "file")
detent_axis_as_str :: proc(self: Detent_Axis) -> string {
	@(static, rodata)
	names := [Detent_Axis]string {
		.Bearing = "bearing",
		.Zoom    = "zoom",
		.Pitch   = "pitch",
	}
	return names[self]
}

@(private = "file")
detent_axis_parse :: proc(value: string) -> (axis: Detent_Axis, ok: bool) {
	switch value {
	case "bearing":
		return .Bearing, true
	case "zoom":
		return .Zoom, true
	case "pitch":
		return .Pitch, true
	}
	return {}, false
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
elastic_axis_as_str :: proc(self: Elastic_Axis) -> string {
	@(static, rodata)
	names := [Elastic_Axis]string {
		.Pan     = "pan",
		.Zoom    = "zoom",
		.Pitch   = "pitch",
		.Bearing = "bearing",
	}
	return names[self]
}

@(private = "file")
elastic_axis_parse :: proc(value: string) -> (axis: Elastic_Axis, ok: bool) {
	switch value {
	case "pan":
		return .Pan, true
	case "zoom":
		return .Zoom, true
	case "pitch":
		return .Pitch, true
	case "bearing":
		return .Bearing, true
	}
	return {}, false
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

@(private = "file")
elastic_axis_default_axis :: proc(self: Elastic_Axis) -> mln_engine.Axis_Elasticity {
	switch self {
	case .Pan:
		return mln_engine.AXIS_ELASTICITY_DEFAULT_PAN
	case .Zoom:
		return mln_engine.AXIS_ELASTICITY_DEFAULT_ZOOM
	case .Pitch:
		return mln_engine.AXIS_ELASTICITY_DEFAULT_PITCH
	case .Bearing:
		return mln_engine.AXIS_ELASTICITY_DEFAULT_BEARING
	}
	return {}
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

// The controls for the active tab, with live camera sliders following
// `host.camera`. All of it is from `allocator`, an arena or temp
// memory.
@(private, require_results)
camera_panel_state_controls :: proc(
	self: ^Camera_Panel_State,
	host: ^Host_State,
	allocator := context.allocator,
) -> []Control {
	context.allocator = allocator
	out := make([dynamic]Control)
	append(
		&out,
		control_segmented_compact(
			"camera-tab",
			"",
			camera_tab_as_str(self.tab),
			segment_options({{"pose", "Pose"}, {"limits", "Limits"}, {"elastic", "Elastic"}, {"detents", "Detents"}}),
		),
	)
	switch self.tab {
	case .Pose:
		cam := host.camera
		append(
			&out,
			control_with_live(control_slider("pitch", "Tilt", cam.pitch, 0.0, 85.0, 1.0, "°"), .Pitch),
			control_with_live(control_slider("bearing", "Bearing", cam.bearing, -180.0, 180.0, 1.0, "°"), .Bearing),
			control_with_live(control_slider("roll", "Roll", cam.roll, -45.0, 45.0, 1.0, "°"), .Roll),
			control_with_live(control_slider("fov", "Field of view", cam.fov, 20.0, 70.0, 1.0, "°"), .Fov),
			control_segmented_compact(
				"globe-pan",
				"Globe pan",
				"trackball" if self.globe_trackball else "turntable",
				segment_options({{"turntable", "Turntable"}, {"trackball", "Trackball"}}),
			),
		)
	case .Limits:
		append(
			&out,
			control_slider("min-zoom", "Min zoom", self.min_zoom, 0.0, 22.0, 0.5, ""),
			control_slider("max-zoom", "Max zoom", self.max_zoom, 0.0, 22.0, 0.5, ""),
			control_segmented_compact(
				"pitch-limit",
				"Pitch limit",
				pitch_limit_preset_as_str(self.pitch_preset),
				segment_options({{"dynamic", "Dynamic"}, {"fixed", "Fixed"}, {"flat", "Flat"}}),
			),
		)
		switch self.pitch_preset {
		case .Dynamic:
			append(
				&out,
				control_slider("pitch-high", "Max pitch", self.pitch_high, 0.0, 85.0, 1.0, "°"),
				control_slider("pitch-low-zoom", "Ramp start", self.pitch_low_zoom, 0.0, 20.0, 0.5, ""),
				control_slider("pitch-high-zoom", "Ramp end", self.pitch_high_zoom, 0.5, 22.0, 0.5, ""),
			)
		case .Fixed:
			append(&out, control_slider("pitch-high", "Max pitch", self.pitch_high, 0.0, 85.0, 1.0, "°"))
		case .Flat:
		}
		append(
			&out,
			control_segmented_compact(
				"bearing-limit",
				"Bearing limit",
				bearing_limit_preset_as_str(self.bearing_preset),
				segment_options({{"auto", "Auto"}, {"free", "Free"}, {"locked", "North"}}),
			),
		)
		if self.bearing_preset == .Auto {
			append(
				&out,
				control_slider("bearing-min-zoom", "Lock below zoom", self.bearing_min_zoom, 0.0, 16.0, 0.5, ""),
			)
		}
	case .Elastic:
		axis := camera_panel_state_selected_elastic_axis(self)
		enabled := mln_engine.axis_elasticity_is_enabled(axis)
		append(
			&out,
			control_segmented_compact(
				"elastic-axis",
				"Axis",
				elastic_axis_as_str(self.elastic_axis),
				segment_options({{"pan", "Pan"}, {"zoom", "Zoom"}, {"pitch", "Pitch"}, {"bearing", "Bearing"}}),
			),
			control_switch("elastic-enabled", "Enabled", enabled),
		)
		if enabled {
			min_o, max_o, step_o, unit_o := elastic_axis_overscroll_range(self.elastic_axis)
			response_ms := time.duration_seconds(axis.response) * 1000.0
			append(
				&out,
				control_slider("elastic-overscroll", "Overscroll", axis.max_overscroll, min_o, max_o, step_o, unit_o),
				control_slider("elastic-resistance", "Resistance", axis.resistance, 0.10, 1.00, 0.05, ""),
				control_slider("elastic-response", "Response", response_ms, 100.0, 800.0, 20.0, " ms"),
				control_slider("elastic-damping", "Damping", axis.damping_ratio, 0.20, 1.50, 0.05, ""),
			)
		}
	case .Detents:
		detent := self.detents[detent_axis_index(self.detent_axis)]
		append(
			&out,
			control_segmented_compact(
				"detent-axis",
				"Axis",
				detent_axis_as_str(self.detent_axis),
				segment_options({{"bearing", "Bearing"}, {"zoom", "Zoom"}, {"pitch", "Pitch"}}),
			),
			control_switch("detent-enabled", "Enabled", mln_engine.detent_is_enabled(&detent)),
		)
		if mln_engine.detent_is_enabled(&detent) {
			min_s, max_s, step_s, unit_s := detent_axis_spacing_range(self.detent_axis)
			min_w, max_w, step_w, unit_w := detent_axis_width_range(self.detent_axis)
			spacing_slider: Control
			if self.detent_axis == .Zoom {
				spacing_slider = control_slider_display(
					"detent-spacing",
					"Spacing",
					detent.spacing,
					min_s,
					max_s,
					step_s,
					fixed_text(detent.spacing, 2),
				)
			} else {
				spacing_slider = control_slider(
					"detent-spacing",
					"Spacing",
					detent.spacing,
					min_s,
					max_s,
					step_s,
					unit_s,
				)
			}
			append(
				&out,
				spacing_slider,
				control_slider("detent-width", "Width", detent.width, min_w, max_w, step_w, unit_w),
				control_slider("detent-strength", "Strength", detent.strength, 0.05, 1.00, 0.05, ""),
			)
		}
	}
	return out[:]
}

// Applies one Camera popover control change directly to `map_`, returning
// whether the state changed and the effects. The text of `value` is borrowed
// for the call; the effects are from `allocator`, freed with
// `lab_effects_destroy`.
@(private)
camera_panel_state_on_control :: proc(
	self: ^Camera_Panel_State,
	id: string,
	value: Control_Value,
	map_: ^mln_engine.Map,
	allocator := context.allocator,
) -> (
	changed: bool,
	effects: [dynamic]Lab_Effect,
) {
	effects = make([dynamic]Lab_Effect, allocator)
	switch v in value {
	case string:
		switch id {
		case "camera-tab":
			if next, ok := camera_tab_parse(v); ok {
				changed = self.tab != next
				self.tab = next
			}
		case "elastic-axis":
			if next, ok := elastic_axis_parse(v); ok {
				changed = self.elastic_axis != next
				self.elastic_axis = next
			}
		case "detent-axis":
			if next, ok := detent_axis_parse(v); ok {
				changed = self.detent_axis != next
				self.detent_axis = next
			}
		case "globe-pan":
			if v != "turntable" && v != "trackball" {
				return
			}
			trackball := v == "trackball"
			self.globe_trackball = trackball
			bounds := mln_engine.Camera_Settings_Options {
				globe_pan_mode = mln_engine.Globe_Pan_Mode.Trackball if trackball else .Turntable,
			}
			if trackball {
				self.bearing_preset = .Free
				bounds.bearing = mln_engine.Bearing_Limit_Free{}
			}
			camera_panel_state_apply(self, map_, bounds)
			append(&effects, Lab_Effect_Set_Globe_Trackball(trackball))
			changed = true
		case "pitch-limit":
			if preset, ok := pitch_limit_preset_parse(v); ok {
				self.pitch_preset = preset
				camera_panel_state_apply_pitch_limit(self, map_, true)
				changed = true
			}
		case "bearing-limit":
			if preset, ok := bearing_limit_preset_parse(v); ok {
				self.bearing_preset = preset
				camera_panel_state_apply_bearing_limit(self, map_, true)
				changed = true
			}
		}
	case f64:
		changed = true
		switch id {
		// Pose sliders emit a jump effect so host follow/camera pipelines stay unified.
		case "pitch":
			append(&effects, jump_effect({pitch = v}, allocator))
			changed = false
		case "bearing":
			append(&effects, jump_effect({bearing = v}, allocator))
			changed = false
		case "roll":
			append(&effects, jump_effect({roll = v}, allocator))
			changed = false
		case "fov":
			append(&effects, jump_effect({fov = v}, allocator))
			changed = false
		// Limits controls
		case "min-zoom":
			min_z := support.clamp_nan(v, 0.0, 22.0)
			max_z := support.max_num(self.max_zoom, min_z)
			self.min_zoom = min_z
			self.max_zoom = max_z
			camera_panel_state_apply(self, map_, {min_zoom = min_z, max_zoom = max_z})
		case "max-zoom":
			max_z := support.clamp_nan(v, 0.0, 22.0)
			min_z := support.min_num(self.min_zoom, max_z)
			self.min_zoom = min_z
			self.max_zoom = max_z
			camera_panel_state_apply(self, map_, {min_zoom = min_z, max_zoom = max_z})
		case "pitch-high":
			self.pitch_high = support.clamp_nan(v, 0.0, 85.0)
			self.pitch_low = support.min_num(self.pitch_low, self.pitch_high)
			camera_panel_state_apply_pitch_limit(self, map_, false)
		case "pitch-low-zoom":
			self.pitch_low_zoom = support.clamp_nan(v, 0.0, 21.5)
			if self.pitch_high_zoom <= self.pitch_low_zoom {
				self.pitch_high_zoom = support.min_num(self.pitch_low_zoom + 0.5, 22.0)
			}
			camera_panel_state_apply_pitch_limit(self, map_, false)
		case "pitch-high-zoom":
			self.pitch_high_zoom = support.clamp_nan(v, 0.5, 22.0)
			if self.pitch_low_zoom >= self.pitch_high_zoom {
				self.pitch_low_zoom = support.max_num(self.pitch_high_zoom - 0.5, 0.0)
			}
			camera_panel_state_apply_pitch_limit(self, map_, false)
		case "bearing-min-zoom":
			self.bearing_min_zoom = support.clamp_nan(v, 0.0, 16.0)
			camera_panel_state_apply_bearing_limit(self, map_, false)
		// Per-axis elasticity controls
		case "elastic-overscroll":
			min_o, max_o, _, _ := elastic_axis_overscroll_range(self.elastic_axis)
			axis := camera_panel_state_selected_elastic_axis(self)
			axis.max_overscroll = support.clamp_nan(v, min_o, max_o)
			camera_panel_state_set_selected_elastic_axis(self, axis)
			camera_panel_state_apply_elasticity(self, map_)
		case "elastic-resistance":
			axis := camera_panel_state_selected_elastic_axis(self)
			axis.resistance = support.clamp_nan(v, 0.10, 1.0)
			camera_panel_state_set_selected_elastic_axis(self, axis)
			camera_panel_state_apply_elasticity(self, map_)
		case "elastic-response":
			axis := camera_panel_state_selected_elastic_axis(self)
			ms := support.saturating_cast(u64, math.round(support.clamp_nan(v, 100.0, 800.0)))
			axis.response = time.Duration(ms) * time.Millisecond
			camera_panel_state_set_selected_elastic_axis(self, axis)
			camera_panel_state_apply_elasticity(self, map_)
		case "elastic-damping":
			axis := camera_panel_state_selected_elastic_axis(self)
			axis.damping_ratio = support.clamp_nan(v, 0.20, 1.50)
			camera_panel_state_set_selected_elastic_axis(self, axis)
			camera_panel_state_apply_elasticity(self, map_)
		case "detent-spacing", "detent-width", "detent-strength":
			detent := self.remembered_detents[detent_axis_index(self.detent_axis)]
			switch id {
			case "detent-spacing":
				min_s, max_s, _, _ := detent_axis_spacing_range(self.detent_axis)
				detent.spacing = support.clamp_nan(v, min_s, max_s)
			case "detent-width":
				min_w, max_w, _, _ := detent_axis_width_range(self.detent_axis)
				detent.width = support.clamp_nan(v, min_w, max_w)
			case:
				detent.strength = support.clamp_nan(v, 0.05, 1.0)
			}
			camera_panel_state_apply_detent(self, map_, detent)
		case:
			changed = false
		}
	case bool:
		switch id {
		case "elastic-enabled":
			restored := camera_panel_state_remembered_axis(self)
			next := mln_engine.AXIS_ELASTICITY_NONE
			if v {
				next =
					restored if mln_engine.axis_elasticity_is_enabled(restored) else elastic_axis_default_axis(self.elastic_axis)
			}
			camera_panel_state_set_selected_elastic_axis(self, next)
			camera_panel_state_apply_elasticity(self, map_)
			changed = true
		case "detent-enabled":
			remembered := self.remembered_detents[detent_axis_index(self.detent_axis)]
			detent := remembered if v else mln_engine.DETENT_DISABLED
			camera_panel_state_apply_detent(self, map_, detent)
			changed = true
		}
	case Control_Value_Trigger:
	}
	return changed, effects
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
camera_panel_state_apply_elasticity :: proc(self: ^Camera_Panel_State, map_: ^mln_engine.Map) {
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

@(private = "file")
camera_panel_state_selected_elastic_axis :: proc(self: ^Camera_Panel_State) -> mln_engine.Axis_Elasticity {
	return elasticity_axis(&self.elasticity, self.elastic_axis)^
}

@(private = "file")
camera_panel_state_remembered_axis :: proc(self: ^Camera_Panel_State) -> mln_engine.Axis_Elasticity {
	return elasticity_axis(&self.remembered_elasticity, self.elastic_axis)^
}

@(private = "file")
camera_panel_state_set_selected_elastic_axis :: proc(self: ^Camera_Panel_State, axis: mln_engine.Axis_Elasticity) {
	elasticity_axis(&self.elasticity, self.elastic_axis)^ = axis
	if mln_engine.axis_elasticity_is_enabled(axis) {
		elasticity_axis(&self.remembered_elasticity, self.elastic_axis)^ = axis
	}
}

// A `Lab_Effect` that jumps to `camera`, from `allocator`.
@(private = "file")
jump_effect :: proc(camera: mln_engine.Camera_Options, allocator := context.allocator) -> Lab_Effect {
	return new_clone(mln_engine.Camera_Update{mode = .Jump, camera = camera}, allocator)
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

// The options of `{value, label}` pairs, from `allocator`.
@(private = "file")
segment_options :: proc(pairs: [][2]string, allocator := context.allocator) -> []Segment_Option {
	options := make([dynamic]Segment_Option, 0, len(pairs), allocator)
	for pair in pairs {
		append(&options, segment_option_make(pair[0], pair[1], allocator))
	}
	return options[:]
}
