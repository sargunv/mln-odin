package mln_engine

import "core:strings"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// Validates a map or target scale factor (device pixels per logical pixel)
// and returns its single-precision `f32` view for renderer and sprite
// boundaries.
//
// Fails with `.Invalid_Argument` unless `scale_factor` is finite, positive,
// and representable as a finite positive `f32`. The error lives in temp
// memory.
validate_scale_factor :: proc(scale_factor: f64) -> (pixel_ratio: f32, err: mln_style.Error) {
	pixel_ratio = f32(scale_factor)
	if !support.is_finite(scale_factor) ||
	   scale_factor <= 0.0 ||
	   !support.is_finite(pixel_ratio) ||
	   pixel_ratio <= 0.0 {
		message := strings.builder_make(context.temp_allocator)
		strings.write_string(&message, "scale factor ")
		support.write_rust_display_f64(&message, scale_factor)
		strings.write_string(&message, " isn't finite and positive")
		return 0, mln_style.error_invalid_argument(strings.to_string(message))
	}
	return pixel_ratio, nil
}

// What a map does with a style image once no layer uses it.
Unused_Style_Image_Policy :: enum {
	// Remove it from the style, unless the image sets `keep_unused`. A
	// layer that uses it again reports it missing with
	// `Map_Event_Style_Image_Missing`.
	Remove,
	// Keep it in the style.
	Keep,
}

// How a map renders and lays itself out.
//
// Start from `MAP_OPTIONS_DEFAULT`, not from the zero value. The options own
// their strings, from one allocator, which `map_options_clone` and
// `map_options_destroy` take.
Map_Options :: struct {
	// Continuous by default, so the map renders as data arrives from the
	// network and reacts immediately to state changes.
	map_mode:                  Map_Mode,
	// Overrides the platform players for video sources.
	video_players:             ^Video_Players, // Strong; may be nil.
	// Limits how far the map can move off the world. `Height_Only` by
	// default.
	constrain_mode:            Constrain_Mode,
	// Which way north points on the screen. Upwards by default.
	north_orientation:         North_Orientation,
	// Whether the symbols of layers that set no collision groups
	// (`org.maplibre.mlnrs:symbol-collision-groups`) collide across sources.
	// On by default.
	cross_source_collisions:   bool,
	// The size of the map and its renderer backend.
	size:                      mln_style.Size,
	// Device pixels per logical pixel (`1.0` by default). Must be finite,
	// positive, and representable as a finite positive `f32`.
	scale_factor:              f64,
	// How long a continuous map's symbols fade in and out as placement
	// changes what shows, and its patterns cross-fade as the zoom crosses
	// an integer: placement runs again
	// once a fade has had this long, sooner while the map zooms out. By
	// default, the style's transition duration, with placement waiting at
	// least the default transition's 300 ms. Either way, nothing fades
	// until the map first goes idle, so what it shows first doesn't fade
	// in.
	fade_duration:             Maybe(time.Duration),
	// What the map does with a style image once no layer uses it. By
	// default, it removes the image.
	unused_style_image_policy: Unused_Style_Image_Policy,
	// Whether the center stands on the terrain, as
	// `Viewport.center_clamped_to_ground` describes. On by default.
	center_clamped_to_ground:  bool,
	// How the map draws its terrain, for the map's lifetime.
	terrain:                   Terrain_Options,
	// JSON text of fallback font faces for scripts/glyphs the style's fonts do
	// not cover. When set, suppresses automatic system font shaping fallback.
	fallback_font_faces:       Maybe(string), // Owned.
	// Whether the map falls back to the platform's system fonts for scripts
	// and glyphs the style's fonts do not cover. On by default.
	system_fonts:              bool,
	// Whether CJK ideographs, kana, and hangul are rasterized locally before
	// fetching glyph PBFs. On by default.
	local_ideographs:          bool,
	// Whether attached renderers keep tiles in memory after they leave the
	// view. On by default.
	tile_cache_enabled:        bool,
	// The language of the map's text, a BCP 47 tag such as `"sr"` or
	// `"zh-Hant"`: nil, the default, draws each font's default forms.
	text_language:             Maybe(string), // Owned.
	// Samples per pixel for multisample antialiasing of what the map draws, 1
	// by default. 0 and 1 turn it off. Of a value above 1, the map draws with
	// the highest count that the device and backend support and that isn't
	// above it, or with 1 where there is none. WebGPU has 1 and 4 only, so 4
	// is the value to ask for everywhere.
	antialiasing_sample_count: u32,
}

// The defaults that the fields of `Map_Options` name. Owns no memory.
MAP_OPTIONS_DEFAULT :: Map_Options {
	map_mode = .Continuous,
	constrain_mode = .Height_Only,
	north_orientation = .Upwards,
	cross_source_collisions = true,
	size = {width = 64, height = 64},
	scale_factor = 1.0,
	unused_style_image_policy = .Remove,
	center_clamped_to_ground = true,
	terrain = TERRAIN_OPTIONS_DEFAULT,
	system_fonts = true,
	local_ideographs = true,
	tile_cache_enabled = true,
	antialiasing_sample_count = 1,
}

// A copy that shares the video players. Returns memory from `allocator`; free
// it with `map_options_destroy`.
@(require_results)
map_options_clone :: proc(self: ^Map_Options, allocator := context.allocator) -> Map_Options {
	clone := self^
	clone.video_players = video_players_retain(self.video_players)
	clone.fallback_font_faces = maybe_string_clone(self.fallback_font_faces, allocator)
	clone.text_language = maybe_string_clone(self.text_language, allocator)
	return clone
}

// `allocator` is the one that the strings came from.
map_options_destroy :: proc(self: ^Map_Options, allocator := context.allocator) {
	video_players_release(self.video_players)
	maybe_string_destroy(self.fallback_font_faces, allocator)
	maybe_string_destroy(self.text_language, allocator)
	self^ = {}
}

// How far the skirts that hang from the edges of terrain tiles reach down.
// Skirts hide the cracks where the edges of neighboring tiles don't meet,
// and show through where the layers draped over the terrain are
// translucent.
Terrain_Skirt_Length :: enum {
	// A fifth of a tile's width at the map's zoom, in meters at the
	// equator, or in a registered projection in its meters per world unit.
	Auto,
	// No skirts.
	None,
}

// How a map draws its terrain, for the map's lifetime.
Terrain_Options :: struct {
	// How far the skirts of terrain tiles reach down. `Auto` by default.
	skirt_length:       Terrain_Skirt_Length,
	// The most bytes of GPU memory the textures that the terrain drapes
	// its layers onto hold, with their mips and the depth and stencil they
	// draw with. Past it, the drapes of the tiles farthest from the view's
	// center take fewer texels, and look blurrier; no tile loses its
	// drape. nil, the default, sets no limit: the drapes hold what the
	// view's tiles need.
	drape_memory_limit: Maybe(u64),
}

// The zero value.
TERRAIN_OPTIONS_DEFAULT :: Terrain_Options {
	skirt_length = .Auto,
}
