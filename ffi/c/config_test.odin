#+test
#+private file
package mln_ffi_c

import "core:testing"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_style "mln:style"
import "mln:support/testkit"

// Each feature reads the define of the package that implements it, with that
// package's default. The asserts are compile-time ones, so the check of every
// feature set (`build.sh check-features`) proves them for its defines too.
@(test)
port__config__features_agree_with_the_packages_that_read_them :: proc(t: ^testing.T) {
	testkit.begin(t)

	#assert(FEATURE_METAL == mln_engine.FEATURE_METAL)
	#assert(FEATURE_LOCALE == mln_style.FEATURE_LOCALE)
	#assert(FEATURE_SPATIAL_EXPRESSIONS == mln_style.FEATURE_SPATIAL_EXPRESSIONS)
	#assert(FEATURE_PMTILES == mln_engine.FEATURE_PMTILES)
	#assert(FEATURE_MVT == mln_engine.FEATURE_MVT)
	#assert(FEATURE_MLT == mln_engine.FEATURE_MLT)
	#assert(FEATURE_MLT_V2 == mln_engine.FEATURE_MLT_V2)
	#assert(FEATURE_SQLITE_CACHE == mln_engine.FEATURE_SQLITE_CACHE)
	#assert(FEATURE_MEMORY_CACHE == mln_engine.FEATURE_MEMORY_CACHE)
	#assert(FEATURE_FONT_FACE_SHAPER == mln_engine.FEATURE_FONT_FACE_SHAPER)
	#assert(FEATURE_SYSTEM_FONTS == mln_engine.FEATURE_SYSTEM_FONTS)
	#assert(BACKEND_METAL == mln_engine.HAS_METAL)

	#assert(FEATURE_METAL == mln_runtime.FEATURE_METAL)
	#assert(FEATURE_LOCALE == mln_runtime.FEATURE_LOCALE)
	#assert(FEATURE_SPATIAL_EXPRESSIONS == mln_runtime.FEATURE_SPATIAL_EXPRESSIONS)
	#assert(FEATURE_PMTILES == mln_runtime.FEATURE_PMTILES)
	#assert(FEATURE_MVT == mln_runtime.FEATURE_MVT)
	#assert(FEATURE_SQLITE_CACHE == mln_runtime.FEATURE_SQLITE_CACHE)
	#assert(FEATURE_MEMORY_CACHE == mln_runtime.FEATURE_MEMORY_CACHE)
	#assert(FEATURE_FONT_FACE_SHAPER == mln_runtime.FEATURE_FONT_FACE_SHAPER)
	#assert(FEATURE_SYSTEM_FONTS == mln_runtime.FEATURE_SYSTEM_FONTS)
	#assert(FEATURE_VIDEO == mln_runtime.FEATURE_VIDEO)

	#assert(FEATURE_VIDEO == mln_builtins.FEATURE_VIDEO)
	// builtins' `gpu-conformance` turns every layer type on.
	when !mln_builtins.FEATURE_GPU_CONFORMANCE {
		#assert(FEATURE_LAYER_BACKGROUND == mln_builtins.FEATURE_LAYER_BACKGROUND)
		#assert(FEATURE_LAYER_CIRCLE == mln_builtins.FEATURE_LAYER_CIRCLE)
		#assert(FEATURE_LAYER_COLOR_RELIEF == mln_builtins.FEATURE_LAYER_COLOR_RELIEF)
		#assert(FEATURE_LAYER_FILL == mln_builtins.FEATURE_LAYER_FILL)
		#assert(FEATURE_LAYER_FILL_EXTRUSION == mln_builtins.FEATURE_LAYER_FILL_EXTRUSION)
		#assert(FEATURE_FILL_EXTRUSION_ROOF == mln_builtins.FEATURE_FILL_EXTRUSION_ROOF)
		#assert(FEATURE_LAYER_HEATMAP == mln_builtins.FEATURE_LAYER_HEATMAP)
		#assert(FEATURE_LAYER_HILLSHADE == mln_builtins.FEATURE_LAYER_HILLSHADE)
		#assert(FEATURE_LAYER_LINE == mln_builtins.FEATURE_LAYER_LINE)
		#assert(FEATURE_LAYER_RASTER == mln_builtins.FEATURE_LAYER_RASTER)
		// And its `bench` the symbol layer.
		#assert(FEATURE_LAYER_SYMBOL == mln_builtins.FEATURE_LAYER_SYMBOL || mln_builtins.FEATURE_BENCH)
	}
}
