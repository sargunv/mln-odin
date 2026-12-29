package mln_examples_desktop

import mln_engine "mln:engine"
import mln_style "mln:style"

// The camera and options the app starts with, which the command line overrides.
@(private)
Settings :: struct {
	longitude:      f64,
	latitude:       f64,
	altitude:       f64,
	zoom:           f64,
	bearing:        f64,
	pitch:          f64,
	roll:           f64,
	fov:            f64,
	max_pitch:      f64,
	network:        Network,
	// Don't keep what the map loads in the cache database.
	cache_disabled: bool,
	// Drags and zooms on the globe turn the bearing with the planet.
	free_bearing:   bool,
}

// Central Amsterdam, as the web demo opens.
@(private, require_results)
settings_default :: proc() -> Settings {
	return Settings {
		longitude      = 4.89,
		latitude       = 52.37,
		altitude       = 0,
		zoom           = 13,
		bearing        = 0,
		pitch          = 0,
		roll           = 0,
		fov            = mln_style.rad2deg(mln_engine.DEFAULT_FOV),
		// Past the map's default of 60°, to look across terrain.
		max_pitch      = 85,
		network        = .Online,
		cache_disabled = false,
		free_bearing   = false,
	}
}
