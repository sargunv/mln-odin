package mln_third_party_skrifa

import "core:slice"
import "core:sync"
import "mln:support"

// Maximum number of widths, same for Latin and CJK.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.h#L65>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afcjk.h#L55>
@(private)
MAX_WIDTHS :: 16

// Unscaled metrics for a single axis.
//
// This is the union of the Latin and CJK axis records.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.h#L88>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afcjk.h#L73>
//
// Destroy with `unscaled_axis_metrics_destroy`.
Unscaled_Axis_Metrics :: struct {
	// The dimension of this axis.
	dim:           Dimension,
	widths:        Unscaled_Widths, // Owned.
	// The unscaled width metrics for the axis.
	width_metrics: Width_Metrics,
	blues:         Unscaled_Blues, // Owned.
}

// Frees the widths and blues.
@(private)
unscaled_axis_metrics_destroy :: proc(self: ^Unscaled_Axis_Metrics) {
	delete(self.widths)
	delete(self.blues)
	self^ = {}
}

// Returns a copy in memory from `allocator`; free with
// `unscaled_axis_metrics_destroy`.
@(private)
unscaled_axis_metrics_clone :: proc(
	self: Unscaled_Axis_Metrics,
	allocator := context.allocator,
) -> Unscaled_Axis_Metrics {
	return {
		dim = self.dim,
		widths = slice.clone_to_dynamic(self.widths[:], allocator),
		width_metrics = self.width_metrics,
		blues = slice.clone_to_dynamic(self.blues[:], allocator),
	}
}

// Unscaled metrics for a single style and script.
//
// This is the union of the root, Latin and CJK style metrics but
// the latter two are actually identical.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aftypes.h#L413>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.h#L109>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afcjk.h#L95>
//
// Destroy with `unscaled_style_metrics_destroy`.
Unscaled_Style_Metrics :: struct {
	// Index of style class.
	class_ix:               u16,
	// Monospaced digits?
	digits_have_same_width: bool,
	// Per-dimension unscaled metrics.
	axes:                   [2]Unscaled_Axis_Metrics, // Owned.
}

// Frees both axes.
@(private)
unscaled_style_metrics_destroy :: proc(self: ^Unscaled_Style_Metrics) {
	support.destroy_all(self.axes[:], unscaled_axis_metrics_destroy)
	self^ = {}
}

// Returns a copy in memory from `allocator`; free with
// `unscaled_style_metrics_destroy`.
@(private)
unscaled_style_metrics_clone :: proc(
	self: Unscaled_Style_Metrics,
	allocator := context.allocator,
) -> Unscaled_Style_Metrics {
	return {
		class_ix = self.class_ix,
		digits_have_same_width = self.digits_have_same_width,
		axes = {
			unscaled_axis_metrics_clone(self.axes[0], allocator),
			unscaled_axis_metrics_clone(self.axes[1], allocator),
		},
	}
}

// The set of unscaled style metrics for a single font.
//
// For a variable font, this is dependent on the location in variation space.
// Destroy with `unscaled_style_metrics_set_destroy`.
@(private)
Unscaled_Style_Metrics_Set :: union #no_nil {
	// Every style's metrics, computed up front.
	[dynamic]Unscaled_Style_Metrics, // Owned.
	// Each style's metrics, computed when first asked for.
	^Unscaled_Style_Metrics_Set_Lazy, // Strong.
}

// The shared, lazily filled metrics of `Unscaled_Style_Metrics_Set`.
//
// Make one with `support.arc_create(Unscaled_Style_Metrics_Set_Lazy{metrics =
// ..}, unscaled_style_metrics_set_lazy_destroy, allocator)`. Crosses threads.
@(private)
Unscaled_Style_Metrics_Set_Lazy :: struct {
	using arc: support.Arc,
	lock:      sync.RW_Mutex,
	metrics:   [dynamic]Maybe(Unscaled_Style_Metrics), // Owned; guarded by lock
}

// Destroys the metrics that were computed and frees their array. The last
// release calls it.
@(private)
unscaled_style_metrics_set_lazy_destroy :: proc(self: ^Unscaled_Style_Metrics_Set_Lazy) {
	for &metrics in self.metrics {
		if m, ok := &metrics.?; ok {
			unscaled_style_metrics_destroy(m)
		}
	}
	delete(self.metrics)
}

// Destroys the set: the precomputed metrics, or the set's reference to the
// shared ones.
@(private)
unscaled_style_metrics_set_destroy :: proc(self: ^Unscaled_Style_Metrics_Set) {
	switch &set in self {
	case [dynamic]Unscaled_Style_Metrics:
		support.destroy_list(&set, unscaled_style_metrics_destroy)
	case ^Unscaled_Style_Metrics_Set_Lazy:
		support.arc_release(set)
	}
	self^ = {}
}

// Metrics for the set of stems along a single axis.
Width_Metrics :: struct {
	// Used for creating edges.
	edge_distance_threshold: i32,
	// Default stem thickness.
	standard_width:          i32,
	// Is standard width very light?
	is_extra_light:          bool,
}

// At most `MAX_WIDTHS` widths.
@(private)
Unscaled_Widths :: [dynamic]i32
