package mln_third_party_skrifa

import "core:sync"
import "mln:support"

// How the hinter shapes the characters it measures a style by.
@(private)
SHAPER_MODE :: Shaper_Mode.Best_Effort

// Set of derived glyph styles that are used for automatic hinting.
//
// These are invariant per font so can be precomputed and reused for multiple
// instances. A `Scaler_Font` stores them with its font and shares them
// automatically.
//
// Share them with `glyph_styles_clone`, release them with
// `glyph_styles_destroy`.
Glyph_Styles :: distinct ^Glyph_Style_Map // Strong.

// Adds a reference to the map.
@(private)
glyph_styles_clone :: proc(self: Glyph_Styles) -> Glyph_Styles {
	return Glyph_Styles(support.arc_clone((^Glyph_Style_Map)(self)))
}

// Releases the map.
@(private)
glyph_styles_destroy :: proc(self: ^Glyph_Styles) {
	support.arc_release(self^)
	self^ = {}
}

// The data the automatic hinter derives from a font at one location.
//
// It does not depend on the hinting target. Its reference count makes it shared
// between threads: make one with `support.arc_create(state,
// located_state_destroy, allocator)`.
@(private)
Located_State :: struct {
	using arc:      support.Arc,
	styles:         Glyph_Styles, // Owned.
	// Measured from the outlines at the location. Each style is measured when
	// first drawn.
	metrics:        Unscaled_Style_Metrics_Set, // Owned.
	is_fixed_width: bool,
	style:          Style,
}

// Destroys the fields. The last release calls it.
@(private)
located_state_destroy :: proc(self: ^Located_State) {
	glyph_styles_destroy(&self.styles)
	unscaled_style_metrics_set_destroy(&self.metrics)
}

// The outline sources a `Located_State` is measured from: the base source
// and whether `VARC` composites are drawn over it.
@(private)
Source_Key :: distinct int

// The data this package stores with a font at one location.
//
// Destroy with `scaling_data_destroy`.
@(private)
Scaling_Data :: struct {
	// The automatic hinter's state for each `Source_Key`.
	autohint: [SOURCE_KEY_COUNT]Once(^Located_State), // Strong.
}

// Releases each state that was built.
@(private)
scaling_data_destroy :: proc(self: ^Scaling_Data) {
	for &slot in self.autohint {
		support.arc_release(slot.value)
	}
	self^ = {}
}

// A cell its first `once_get_or_init` fills. The zero value is an empty cell.
// Crosses threads: callers on other threads wait while one fills it.
//
// The twin of read_fonts' `Once`, which is private to that package.
@(private)
Once :: struct($T: typeid) {
	once:  sync.Once,
	value: T, // Set once `once` is done; read only after `once_get_or_init`.
}

// The cell's value, which `init` makes when the cell is empty. `init` runs at
// most once per cell, even when threads race to fill it; the others wait for
// it. The result is valid until the cell is destroyed.
@(private)
once_get_or_init :: proc(self: ^Once($T), init: proc(data: ^$D) -> T, data: ^D) -> ^T {
	Init :: struct {
		self: ^Once(T), // Borrowed: valid until the call returns.
		init: proc(data: ^D) -> T,
		data: ^D,
	}
	arg := Init{self, init, data}
	sync.once_do_with_data(&self.once, proc(data: rawptr) {
			arg := (^Init)(data)
			arg.self.value = arg.init(arg.data)
		}, &arg)
	return &self.value
}

// The automatic hinter for one hinting target, sharing the font's located
// state.
//
// Clone with `instance_clone`, destroy with `instance_destroy`.
@(private)
Instance :: struct {
	state:  ^Located_State, // Strong.
	target: Target,
}

// Adds a reference to the state.
@(private)
instance_clone :: proc(self: Instance) -> Instance {
	return {state = support.arc_clone(self.state), target = self.target}
}

// Releases the state.
@(private)
instance_destroy :: proc(self: ^Instance) {
	support.arc_release(self.state)
	self^ = {}
}
