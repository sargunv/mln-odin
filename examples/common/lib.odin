// Package mln_examples_common is what the desktop and web examples share: the
// demo app (`App`), whose demos and panels describe rows of controls
// (`App_Snapshot`), take edits (`app_edit`) and ask the host for what it owns
// (`Host_Request`), the registry with every first-party plugin
// (`registry_with_handles`), the style catalog, edits of a loaded style, and
// the colors of the user interface (`tokens`). Windows, input and the drawing
// of controls are the host's.
package mln_examples_common

import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_plugin "mln:plugin_sdk"
import mln_camera_scale "mln:plugins/camera_scale"
import mln_clip "mln:plugins/clip"
import mln_debug_overlays "mln:plugins/debug_overlays"
import mln_gltf "mln:plugins/gltf"
import mln_image_process "mln:plugins/image_process"
import mln_location_puck "mln:plugins/location_puck"
import mln_opening_hours "mln:plugins/opening_hours"
import mln_particles "mln:plugins/particles"
import mln_projections "mln:plugins/projections"
import mln_regex "mln:plugins/regex"
import mln_space "mln:plugins/space"
import mln_vector_sprites "mln:plugins/vector_sprites"

// Default simulated local timestamp for `org.maplibre.mlnrs.plugin.is-open-now`:
// Wednesday, 2024-01-10 14:30:00 (a normal non-holiday weekday afternoon).
DEFAULT_OPENING_HOURS_UNIX_SECONDS :: i64(1_704_897_000)

// Dimensions (in meters) of the registered `org.maplibre.mlnrs.plugin.planar` roof gallery.
PLANAR_WIDTH_METERS :: f64(200.0)
PLANAR_HEIGHT_METERS :: f64(140.0)

// Host handles shared with stateful plugins registered in `registry_with_handles`.
//
// Free it with `plugin_handles_destroy`.
Plugin_Handles :: struct {
	// Clock read by `org.maplibre.mlnrs.plugin.is-open-now`.
	opening_hours_clock: ^mln_opening_hours.Opening_Hours_Clock, // Strong.
}

// Releases the clock.
plugin_handles_destroy :: proc(self: ^Plugin_Handles) {
	mln_opening_hours.opening_hours_clock_destroy(self.opening_hours_clock)
	self^ = {}
}

// Updates the opening-hours clock read by `org.maplibre.mlnrs.plugin.is-open-now`.
plugin_handles_set_opening_hours_unix_seconds :: proc(self: ^Plugin_Handles, unix_seconds: i64) {
	mln_opening_hours.opening_hours_clock_set_unix_seconds(self.opening_hours_clock, unix_seconds)
}

// Builds the demo app's runtime registry — all built-ins plus every first-party
// layer, sprite, expression, and projection plugin — along with its shared host
// handles.
//
// The registry is a strong reference (release it with `support.arc_release`),
// the handles the caller's (`plugin_handles_destroy`). Both come from
// `allocator`, which must be thread-safe, as both cross threads.
@(require_results)
registry_with_handles :: proc(
	allocator := context.allocator,
) -> (
	registry_: ^mln_engine.Registry,
	handles: Plugin_Handles,
) {
	clock := mln_opening_hours.opening_hours_clock_create(DEFAULT_OPENING_HOURS_UNIX_SECONDS, allocator)
	registry_ = registry_with_clock(mln_opening_hours.opening_hours_clock_clone(clock), allocator)
	return registry_, Plugin_Handles{opening_hours_clock = clock}
}

// Ends the process with `message` if `err` is set.
@(private = "file")
expect_registered :: proc(err: mln_plugin.Error, message: string) {
	assert(err == nil, message)
}

// Builds the demo app's runtime registry with a caller-supplied `Opening_Hours_Clock`.
// Takes ownership of `clock` (one strong reference).
//
// A strong reference; release it with `support.arc_release`. It comes from
// `allocator`, which must be thread-safe, as a registry crosses threads.
@(require_results)
registry_with_clock :: proc(
	clock: ^mln_opening_hours.Opening_Hours_Clock,
	allocator := context.allocator,
) -> ^mln_engine.Registry {
	builder := mln_engine.registry_builder_make(allocator)
	mln_engine.registry_builder_enable_experimental_style(&builder)
	builtins_err := mln_builtins.register_builtins(&builder)
	assert(builtins_err == nil, "built-ins register into an empty builder")

	// Layer plugins
	expect_registered(
		mln_engine.registry_builder_add_layer_plugin(
			&builder,
			mln_debug_overlays.Collision_Boxes_Plugin{},
			&mln_debug_overlays.collision_boxes_plugin_type,
		),
		"collision-boxes registers once",
	)
	expect_registered(
		mln_engine.registry_builder_add_layer_plugin(
			&builder,
			mln_debug_overlays.Tile_Boundaries_Plugin{},
			&mln_debug_overlays.tile_boundaries_plugin_type,
		),
		"tile-boundaries registers once",
	)
	expect_registered(
		mln_engine.registry_builder_add_layer_plugin(
			&builder,
			mln_location_puck.Location_Puck_Plugin{},
			&mln_location_puck.location_puck_plugin_type,
		),
		"location-puck registers once",
	)
	expect_registered(
		mln_engine.registry_builder_add_layer_plugin(&builder, mln_gltf.Gltf_Plugin{}, &mln_gltf.gltf_plugin_type),
		"gltf registers once",
	)
	expect_registered(mln_image_process.register(&builder.plugin_registrar), "image-process registers once")
	expect_registered(mln_particles.register(&builder.plugin_registrar), "particles registers once")
	expect_registered(mln_space.register(&builder.plugin_registrar), "space registers once")
	expect_registered(mln_clip.register(&builder.plugin_registrar), "clip registers once")

	// Sprite plugins
	expect_registered(
		mln_plugin.plugin_registrar_add_sprite_plugin(
			&builder.plugin_registrar,
			Forecast_Sprites{},
			&forecast_sprites_type,
		),
		"forecast sprites register once",
	)
	expect_registered(mln_vector_sprites.register(&builder.plugin_registrar), "vector-sprites registers once")

	// Expression plugins
	expect_registered(
		mln_engine.registry_builder_add_expression_plugin(
			&builder,
			mln_camera_scale.Camera_Scale_Plugin{},
			&mln_camera_scale.camera_scale_plugin_type,
		),
		"camera-scale registers once",
	)
	expect_registered(
		mln_engine.registry_builder_add_expression_plugin(
			&builder,
			mln_debug_overlays.Tile_Debug_Color_Plugin{},
			&mln_debug_overlays.tile_debug_color_plugin_type,
		),
		"tile-debug-color registers once",
	)
	regex_cache := mln_regex.regex_cache_create(allocator)
	expect_registered(
		mln_engine.registry_builder_add_expression_plugin(
			&builder,
			mln_regex.Regex_Match_Plugin{cache = mln_regex.regex_cache_clone(regex_cache)},
			&mln_regex.regex_match_plugin_type,
		),
		"regex-match registers once",
	)
	// The plugin takes over `regex_cache`.
	expect_registered(
		mln_engine.registry_builder_add_expression_plugin(
			&builder,
			mln_regex.Regex_Replace_Plugin{cache = regex_cache},
			&mln_regex.regex_replace_plugin_type,
		),
		"regex-replace registers once",
	)
	expect_registered(
		mln_engine.registry_builder_add_expression_plugin(
			&builder,
			mln_opening_hours.is_open_now_plugin_make(clock, allocator),
			&mln_opening_hours.is_open_now_plugin_type,
		),
		"is-open-now registers once",
	)

	// Projection plugins
	expect_registered(
		mln_engine.registry_builder_add_projection_plugin(
			&builder,
			mln_projections.epsg3413_plugin_make(),
			&mln_projections.epsg3413_plugin_type,
		),
		"EPSG:3413 registers once",
	)
	expect_registered(
		mln_engine.registry_builder_add_projection_plugin(
			&builder,
			mln_projections.Epsg4326_Plugin{},
			&mln_projections.epsg4326_plugin_type,
		),
		"EPSG:4326 registers once",
	)
	expect_registered(
		mln_engine.registry_builder_add_projection_plugin(
			&builder,
			mln_projections.planar_plugin_make(PLANAR_WIDTH_METERS, PLANAR_HEIGHT_METERS, allocator),
			&mln_projections.planar_plugin_type,
		),
		"org.maplibre.mlnrs.plugin.planar registers once",
	)

	return mln_engine.registry_builder_build(builder)
}

// Convenience helper returning just the demo app's `Registry`: a strong reference
// from `allocator`, as `registry_with_handles` returns it.
@(require_results)
registry :: proc(allocator := context.allocator) -> ^mln_engine.Registry {
	registry_, handles := registry_with_handles(allocator)
	plugin_handles_destroy(&handles)
	return registry_
}

when ODIN_OS != .JS {
	// Directory containing shared showcase assets, examples/common/assets of the
	// sources that this was built from. A constant.
	ASSETS_DIR :: #directory + "assets"
}
