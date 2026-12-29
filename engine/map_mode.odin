package mln_engine

import mln_style "mln:style"

// Whether the map draws frames as it changes or one still image, which a
// source and a layout load and lay out tiles for.
// derive(Debug, Wire)
Map_Mode :: enum u32 {
	// continually updating map
	Continuous,
	// a once-off still image of an arbitrary viewport
	Static,
	// a once-off still image of a single tile
	Tile,
}

// Checks a still request before it is submitted to a map of this mode. nil is
// success; the error lives in temp memory.
@(require_results)
map_mode_check_still_image :: proc(self: Map_Mode) -> mln_style.Error {
	switch self {
	case .Static, .Tile:
	case .Continuous:
		return mln_style.error_invalid_state("the map is not in static or tile mode")
	}
	return nil
}

// Checks a repaint request before it is submitted to a map of this mode. nil
// is success; the error lives in temp memory.
@(require_results)
map_mode_check_repaint :: proc(self: Map_Mode) -> mln_style.Error {
	switch self {
	case .Continuous:
	case .Static, .Tile:
		return mln_style.error_invalid_state("map is not in continuous mode")
	}
	return nil
}
