package mln_engine

import mln_style "mln:style"
import "mln:support"

@(private)
Transitioning_Sky :: mln_style.Sky_Properties(.Transitioning)

// The style's sky, evaluated for the frame. Copy one with
// `mln_style.sky_properties_clone` and free it with
// `mln_style.sky_properties_destroy`.
@(private)
Evaluated_Sky :: mln_style.Sky_Properties(.Possibly_Evaluated)

@(private)
Render_Sky :: struct {
	sky:           ^mln_style.Sky, // Strong.
	transitioning: Transitioning_Sky, // Owned.
	evaluated:     Evaluated_Sky, // Owned.
}

// Takes ownership of `sky`, one strong reference. Free it with
// `render_sky_destroy`.
@(private, require_results)
render_sky_make :: proc(sky: ^mln_style.Sky) -> Render_Sky {
	return {sky = sky, transitioning = mln_style.sky_properties_untransitioned(&sky.properties)}
}

@(private)
render_sky_destroy :: proc(self: ^Render_Sky) {
	support.arc_release(self.sky)
	mln_style.sky_properties_destroy(&self.transitioning)
	mln_style.sky_properties_destroy(&self.evaluated)
	self^ = {}
}

@(private)
render_sky_transition :: proc(self: ^Render_Sky, parameters: ^mln_style.Transition_Parameters) {
	prior := self.transitioning
	self.transitioning = {}
	self.transitioning = mln_style.sky_properties_transitioned(&self.sky.properties, parameters, prior)
}

@(private)
render_sky_evaluate :: proc(self: ^Render_Sky, parameters: ^mln_style.Property_Evaluation_Parameters) {
	previous := self.evaluated
	self.evaluated = mln_style.sky_properties_evaluate_with_previous(&self.transitioning, parameters, &previous)
	mln_style.sky_properties_destroy(&previous)
}

@(private)
render_sky_dependencies :: proc(self: ^Render_Sky) -> mln_style.Dependencies {
	return mln_style.sky_properties_dependencies(&self.transitioning)
}

@(private)
render_sky_has_transition :: proc(self: ^Render_Sky) -> bool {
	return mln_style.sky_properties_has_transition(&self.transitioning)
}
