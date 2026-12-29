package mln_engine

import "core:math"
import "core:math/linalg"
import mln_style "mln:style"
import "mln:support"

@(private)
Transitioning_Light :: mln_style.Light_Properties(.Transitioning)

// The style's light, evaluated for the frame. Copy one with
// `mln_style.light_properties_clone` and free it with
// `mln_style.light_properties_destroy`.
Evaluated_Light :: mln_style.Light_Properties(.Possibly_Evaluated)

// Evaluated per-frame lighting vectors and RGB terms for ground, terrain,
// globe, and shadow shading.
@(private)
Ground_Light :: struct {
	// Normalized light direction in the map frame (`x` east, `y` south, `z` up).
	map_dir:    [3]f32,
	// Normalized light direction in the globe's unit-sphere frame.
	globe_dir:  [3]f32,
	// Ambient light RGB (`ambient_color * ambient_intensity`, or
	// `color * (1 - intensity)` when unset).
	ambient:    [3]f32,
	// Direct light RGB (`color * intensity`).
	direct:     [3]f32,
	// Flat horizontal `N · L` (`clamp(map_dir.z, 0.0, 1.0)`).
	flat_ndotl: f32,
}

// Derives normalized directional vectors and ambient/direct RGB terms from
// `light` in `view`.
@(private, require_results)
ground_light_of :: proc(light: ^Evaluated_Light, view: ^View) -> Ground_Light {
	normalize :: proc(v: [3]f32) -> [3]f32 {
		len_ := math.sqrt(linalg.dot(v, v))
		return v / len_ if support.is_finite(len_) && len_ > 1e-6 else {0.0, 0.0, 1.0}
	}
	map_dir := normalize(light_position(light, view))
	// `map_dir.xy` points away from the light (shadow direction) while
	// `map_dir.z` points toward it; negate `xy` so `globe_dir` points
	// toward the light on the unit sphere (e.g. azimuth 90° lights the
	// eastern hemisphere).
	east, south, up := globe_tangent_frame(view)
	globe_dir := normalize(([3]f32)(east * -f64(map_dir.x) + south * -f64(map_dir.y) + up * f64(map_dir.z)))
	intensity := support.clamp_nan(mln_style.evaluated_uniform(&light.intensity), 0.0, 1.0)
	color := mln_style.color_to_premultiplied(mln_style.evaluated_uniform(&light.color)).rgb
	ambient := color * (1.0 - intensity)
	if ambient_color, ambient_intensity, ok := mln_style.light_properties_ambient(light); ok {
		ambient = mln_style.color_to_premultiplied(ambient_color).rgb * support.clamp_nan(ambient_intensity, 0.0, 1.0)
	}
	return {
		map_dir = map_dir,
		globe_dir = globe_dir,
		ambient = ambient,
		direct = color * intensity,
		flat_ndotl = support.clamp_nan(map_dir.z, 0.0, 1.0),
	}
}

// Per-channel RGB lighting factor `mix(1, min(1, ambient + direct * flat_ndotl), lighting_mix)`
// for flat horizontal Mercator surfaces (used for solid background clears).
@(private, require_results)
ground_light_flat_factor :: proc(self: ^Ground_Light, lighting_mix: f32) -> (factor: [3]f32) {
	mix := support.clamp_nan(lighting_mix, 0.0, 1.0)
	if mix <= 0.0 {
		return 1.0
	}
	for c in 0 ..< 3 {
		lit := support.min_num(self.ambient[c] + self.direct[c] * self.flat_ndotl, 1.0)
		factor[c] = 1.0 + (lit - 1.0) * mix
	}
	return factor
}

// Per-channel relative darkening `(1 - shadowed / unshadowed)` on flat
// horizontal ground for effective `shadow_intensity` in `[0, 1]`.
//
// The shadow pass multiplies an already lit surface, so both colors
// must include the layer's mix before taking their ratio.
@(private, require_results)
ground_light_shadow_darkening_rgb :: proc(
	self: ^Ground_Light,
	shadow_intensity, neutral, mix: f32,
) -> (
	darkening: [3]f32,
) {
	if mix <= 0.0 {
		return neutral
	}
	s := support.clamp_nan(shadow_intensity, 0.0, 1.0)
	unshadowed := ground_light_flat_factor(self, mix)
	for c in 0 ..< 3 {
		if unshadowed[c] <= 1e-5 {
			continue
		}
		lit := support.min_num(self.ambient[c] + self.direct[c] * self.flat_ndotl * (1.0 - s), 1.0)
		shadowed := (1.0 - mix) * (1.0 - neutral) + mix * lit
		darkening[c] = support.clamp_nan(1.0 - shadowed / unshadowed[c], 0.0, 1.0)
	}
	return darkening
}

@(private)
Render_Light :: struct {
	light:         ^mln_style.Light, // Strong.
	transitioning: Transitioning_Light, // Owned.
	evaluated:     Evaluated_Light, // Owned.
}

// Takes ownership of `light`, one strong reference. Free it with
// `render_light_destroy`.
@(private, require_results)
render_light_make :: proc(light: ^mln_style.Light) -> Render_Light {
	return {light = light, transitioning = mln_style.light_properties_untransitioned(&light.properties)}
}

@(private)
render_light_destroy :: proc(self: ^Render_Light) {
	support.arc_release(self.light)
	mln_style.light_properties_destroy(&self.transitioning)
	mln_style.light_properties_destroy(&self.evaluated)
	self^ = {}
}

@(private)
render_light_transition :: proc(self: ^Render_Light, parameters: ^mln_style.Transition_Parameters) {
	prior := self.transitioning
	self.transitioning = {}
	self.transitioning = mln_style.light_properties_transitioned(&self.light.properties, parameters, prior)
}

@(private)
render_light_evaluate :: proc(self: ^Render_Light, parameters: ^mln_style.Property_Evaluation_Parameters) {
	previous := self.evaluated
	self.evaluated = mln_style.light_properties_evaluate_with_previous(&self.transitioning, parameters, &previous)
	mln_style.light_properties_destroy(&previous)
}

@(private)
render_light_dependencies :: proc(self: ^Render_Light) -> mln_style.Dependencies {
	return mln_style.light_properties_dependencies(&self.transitioning)
}

@(private)
render_light_has_transition :: proc(self: ^Render_Light) -> bool {
	return mln_style.light_properties_has_transition(&self.transitioning)
}
