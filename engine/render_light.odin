package mln_engine

import mln_style "mln:style"
import "mln:support"

@(private)
Transitioning_Light :: mln_style.Light_Properties(.Transitioning)

// The style's light, evaluated for the frame. Copy one with
// `mln_style.light_properties_clone` and free it with
// `mln_style.light_properties_destroy`.
Evaluated_Light :: mln_style.Light_Properties(.Possibly_Evaluated)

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
