package mln_examples_common

// Showcase: "Neon & watercolor" (the `image_process` plugin).
//
// Real OpenFreeMap vector tiles routed through scaled offscreen targets for
// two stylized looks:
// - **Neon (Shinjuku, Tokyo)**: multi-color roads and railways routed into a
//   half-resolution `lights` target for wide bloom and tight halo beneath
//   white-hot cores, cyan coastline (`dilate` minus `erode`), Laplacian
//   building outlines, subtle scanlines, radial vignette, and neon-haloed
//   place and station labels.
// - **Watercolor (London)**: warm cotton paper with streets carved out as
//   wandering bare paper (`combine: subtract`), multi-octave sienna/ochre/rose
//   land wash with dried sepia edges, off-register building glazes, wet-in-wet
//   park greens, deep teal Thames with dark pooled banks and tide bands, paper
//   tooth, horizon dissolve, and warm sepia/deep-blue typography.

import "base:runtime"
import "core:strings"
import "core:time"
import mln_image_process "mln:plugins/image_process"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

@(private = "file")
OPENFREEMAP_TILES :: "https://tiles.openfreemap.org/planet"
@(private = "file")
OPENFREEMAP_GLYPHS :: "https://tiles.openfreemap.org/fonts/{fontstack}/{range}.pbf"

// Make it with `image_effects_probe_default`; free it with
// `image_effects_probe_destroy`.
@(private)
Image_Effects_Probe :: struct {
	probe:      Probe,
	look:       string, // Owned.
	spread:     f64,
	atmosphere: bool,
	allocator:  runtime.Allocator,
}

@(private = "file", rodata)
image_effects_probe_vtable := Probe_VTable {
	meta = image_effects_probe_meta,
	controls = image_effects_probe_controls,
	activate = image_effects_probe_activate,
	on_control = image_effects_probe_on_control,
	destroy = proc(self: ^Probe) {
		self := container_of(self, Image_Effects_Probe, "probe")
		allocator := self.allocator
		image_effects_probe_destroy(self)
		free(self, allocator)
	},
}

// Returns memory from `allocator`; free it with `image_effects_probe_destroy`.
@(private, require_results)
image_effects_probe_default :: proc(allocator := context.allocator) -> Image_Effects_Probe {
	return {
		probe = {vtable = &image_effects_probe_vtable},
		look = strings.clone("neon", allocator),
		spread = 11.0,
		atmosphere = true,
		allocator = allocator,
	}
}

@(private)
image_effects_probe_destroy :: proc(self: ^Image_Effects_Probe) {
	delete(self.look, self.allocator)
	self^ = {}
}

// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
image_effects_probe_build_style_json :: proc(self: ^Image_Effects_Probe, allocator := context.allocator) -> string {
	if self.look == "watercolor" {
		return image_effects_probe_build_watercolor_style(self, allocator)
	}
	return image_effects_probe_build_neon_style(self, allocator)
}

// Returns memory from `allocator`; free it with `delete`.
@(private = "file", require_results)
image_effects_probe_build_neon_style :: proc(self: ^Image_Effects_Probe, allocator := context.allocator) -> string {
	object :: serde_json.json_object
	array :: serde_json.json_array
	context.allocator = context.temp_allocator // the tree that `to_string` writes

	spread := support.clamp_nan(self.spread, 4.0, 20.0)
	wide_lo := support.max_num(spread * 0.55, 2.0)
	wide_hi := support.max_num(spread * 1.25, 4.0)
	tight_lo := support.max_num(spread * 0.14, 1.0)
	tight_hi := support.max_num(spread * 0.28, 1.5)
	coast_lo := support.max_num(spread * 0.36, 2.0)
	coast_hi := support.max_num(spread * 0.82, 4.0)

	targets := make(serde_json.Array)
	append(
		&targets,
		object({"id", "lights"}, {"max-scale", 0.5}),
		object({"id", "water"}, {"max-scale", u64(1)}),
		object({"id", "water-in"}, {"max-scale", u64(1)}),
		object({"id", "coast"}, {"max-scale", u64(1)}),
	)
	if self.atmosphere {
		append(&targets, object({"id", "blocks"}, {"max-scale", u64(1)}))
		append(&targets, object({"id", "outlines"}, {"max-scale", u64(1)}))
	}

	// A line layer of the roads or railways of `classes`, drawn into `dest`.
	road_layer :: proc(
		id: string,
		classes: []string,
		minzoom: f64,
		color: string,
		z_lo, w_lo, w_mid, w_hi: f64,
		dest: Maybe(string),
		opacity: Maybe(f64),
	) -> serde_json.Value {
		paint := serde_json.object_make()
		object_set(&paint, "line-color", color)
		object_set(
			&paint,
			"line-width",
			array("interpolate", array("exponential", 1.5), array("zoom"), z_lo, w_lo, u64(14), w_mid, u64(18), w_hi),
		)
		if op, ok := opacity.?; ok {
			object_set(&paint, "line-opacity", op)
		}
		layer := serde_json.object_make()
		object_set(&layer, "id", id)
		object_set(&layer, "type", "line")
		object_set(&layer, "source", "openmaptiles")
		object_set(&layer, "source-layer", "transportation")
		object_set(
			&layer,
			"filter",
			array(
				"all",
				array("==", array("geometry-type"), "LineString"),
				array("in", array("get", "class"), array("literal", array_from_strings(classes))),
			),
		)
		object_set(&layer, "minzoom", minzoom)
		object_set(&layer, "layout", object({"line-cap", "round"}, {"line-join", "round"}))
		object_set(&layer, "paint", paint)
		if target, ok := dest.?; ok {
			object_set(&layer, "org.maplibre.mlnrs:destination-target", target)
		}
		return layer
	}

	layers := make(serde_json.Array)
	append(
		&layers,
		object({"id", "night"}, {"type", "background"}, {"paint", object({"background-color", "#06051a"})}),
		object(
			{"id", "parks"},
			{"type", "fill"},
			{"source", "openmaptiles"},
			{"source-layer", "park"},
			{"paint", object({"fill-color", "#08201e"}, {"fill-opacity", 0.9})},
		),
		object(
			{"id", "water-base"},
			{"type", "fill"},
			{"source", "openmaptiles"},
			{"source-layer", "water"},
			{"paint", object({"fill-color", "#030c1e"})},
		),
		object(
			{"id", "draw-water"},
			{"type", "fill"},
			{"source", "openmaptiles"},
			{"source-layer", "water"},
			{"org.maplibre.mlnrs:destination-target", "water"},
			{"paint", object({"fill-color", "#ffffff"}, {"fill-antialias", false})},
		),
		object(
			{"id", "water-shrunk"},
			{"type", mln_image_process.LAYER_TYPE},
			{"org.maplibre.mlnrs.plugin:source-target", "water"},
			{"org.maplibre.mlnrs:destination-target", "water-in"},
			{
				"org.maplibre.mlnrs.plugin:operations",
				array(
					object(
						{"type", "erode"},
						{"size", array("interpolate", array("linear"), array("zoom"), u64(10), 1.0, u64(16), 2.0)},
					),
				),
			},
		),
		object(
			{"id", "coastline"},
			{"type", mln_image_process.LAYER_TYPE},
			{"org.maplibre.mlnrs.plugin:source-target", "water"},
			{"org.maplibre.mlnrs:destination-target", "coast"},
			{
				"org.maplibre.mlnrs.plugin:operations",
				array(
					object(
						{"type", "dilate"},
						{"size", array("interpolate", array("linear"), array("zoom"), u64(10), 1.0, u64(16), 2.0)},
					),
					object({"type", "combine"}, {"target", "water-in"}, {"mode", "subtract"}),
				),
			},
		),
		object(
			{"id", "coast-bloom"},
			{"type", mln_image_process.LAYER_TYPE},
			{"org.maplibre.mlnrs.plugin:source-target", "coast"},
			{
				"org.maplibre.mlnrs.plugin:operations",
				array(
					object(
						{"type", "blur"},
						{
							"size",
							array("interpolate", array("linear"), array("zoom"), u64(10), coast_lo, u64(16), coast_hi),
						},
					),
					object({"type", "color"}, {"color", "#00c8ff"}),
					object({"type", "opacity"}, {"value", 0.9}),
				),
			},
		),
		object(
			{"id", "coast-rim"},
			{"type", mln_image_process.LAYER_TYPE},
			{"org.maplibre.mlnrs.plugin:source-target", "coast"},
			{
				"org.maplibre.mlnrs.plugin:operations",
				array(object({"type", "color"}, {"color", "#9ff8ff"}), object({"type", "opacity"}, {"value", 0.95})),
			},
		),
		object(
			{"id", "buildings"},
			{"type", "fill"},
			{"source", "openmaptiles"},
			{"source-layer", "building"},
			{"minzoom", u64(13)},
			{
				"paint",
				object(
					{"fill-color", "#0f0c2c"},
					{
						"fill-opacity",
						array("interpolate", array("linear"), array("zoom"), u64(13), u64(0), u64(14), u64(1)),
					},
				),
			},
		),
	)

	if self.atmosphere {
		append(
			&layers,
			object(
				{"id", "draw-blocks"},
				{"type", "fill"},
				{"source", "openmaptiles"},
				{"source-layer", "building"},
				{"org.maplibre.mlnrs:destination-target", "blocks"},
				{"minzoom", 13.5},
				{"paint", object({"fill-color", "#ffffff"}, {"fill-antialias", false})},
			),
			object(
				{"id", "block-edges"},
				{"type", mln_image_process.LAYER_TYPE},
				{"org.maplibre.mlnrs.plugin:source-target", "blocks"},
				{"org.maplibre.mlnrs:destination-target", "outlines"},
				{"minzoom", 13.5},
				{
					"org.maplibre.mlnrs.plugin:operations",
					array(
						object(
							{"type", "convolve"},
							{
								"kernel",
								array(i64(-1), i64(-1), i64(-1), i64(-1), u64(8), i64(-1), i64(-1), i64(-1), i64(-1)),
							},
						),
						object({"type", "luminance"}),
						object(
							{"type", "ramp"},
							{
								"stops",
								array(
									array(0.08, "rgba(0, 0, 0, 0)"),
									array(0.32, "rgba(196, 140, 255, 0.78)"),
									array(0.85, "rgba(235, 212, 255, 1)"),
								),
							},
						),
					),
				},
			),
			object(
				{"id", "block-glow"},
				{"type", mln_image_process.LAYER_TYPE},
				{"org.maplibre.mlnrs.plugin:source-target", "outlines"},
				{"minzoom", 13.5},
				{
					"org.maplibre.mlnrs.plugin:operations",
					array(
						object({"type", "blur"}, {"size", 2.6}),
						object(
							{"type", "opacity"},
							{
								"value",
								array(
									"interpolate",
									array("linear"),
									array("zoom"),
									13.5,
									0.0,
									14.5,
									0.48,
									u64(17),
									0.72,
								),
							},
						),
					),
				},
			),
			object(
				{"id", "block-lines"},
				{"type", mln_image_process.LAYER_TYPE},
				{"org.maplibre.mlnrs.plugin:source-target", "outlines"},
				{"minzoom", 13.5},
				{
					"org.maplibre.mlnrs.plugin:operations",
					array(
						object(
							{"type", "opacity"},
							{
								"value",
								array(
									"interpolate",
									array("linear"),
									array("zoom"),
									13.5,
									0.0,
									14.5,
									0.34,
									u64(17),
									0.55,
								),
							},
						),
					),
				},
			),
		)
	}

	// Multi-color neon streets & railways routed into `lights` (max-scale: 0.5).
	append(
		&layers,
		road_layer("paint-minor", {"minor", "service"}, 13.0, "#3b3bd6", 12.0, 0.45, 1.0, 6.0, "lights", nil),
		road_layer("paint-mid", {"secondary", "tertiary"}, 10.0, "#a35cff", 10.0, 0.55, 1.8, 10.0, "lights", nil),
		road_layer("paint-primary", {"primary", "trunk"}, 8.0, "#ff7a2e", 8.0, 0.65, 2.5, 14.0, "lights", nil),
		road_layer("paint-motorway", {"motorway"}, 6.0, "#ff2fa8", 6.0, 0.7, 3.4, 18.0, "lights", nil),
		road_layer("paint-rail", {"rail", "transit"}, 10.0, "#ffd23f", 10.0, 0.55, 1.8, 6.5, "lights", nil),
		// Wide atmospheric bloom + tight intense halo + crisp color pass.
		object(
			{"id", "glow-wide"},
			{"type", mln_image_process.LAYER_TYPE},
			{"org.maplibre.mlnrs.plugin:source-target", "lights"},
			{
				"org.maplibre.mlnrs.plugin:operations",
				array(
					object(
						{"type", "blur"},
						{
							"size",
							array("interpolate", array("linear"), array("zoom"), u64(10), wide_lo, u64(16), wide_hi),
						},
					),
					object({"type", "opacity"}, {"value", 0.9}),
				),
			},
		),
		object(
			{"id", "glow-tight"},
			{"type", mln_image_process.LAYER_TYPE},
			{"org.maplibre.mlnrs.plugin:source-target", "lights"},
			{
				"org.maplibre.mlnrs.plugin:operations",
				array(
					object(
						{"type", "blur"},
						{
							"size",
							array("interpolate", array("linear"), array("zoom"), u64(10), tight_lo, u64(16), tight_hi),
						},
					),
				),
			},
		),
		object(
			{"id", "lights-sharp"},
			{"type", mln_image_process.LAYER_TYPE},
			{"org.maplibre.mlnrs.plugin:source-target", "lights"},
			{"org.maplibre.mlnrs.plugin:operations", array()},
		),
		// White-hot incandescent cores drawn directly at full device resolution.
		road_layer("core-primary", {"primary", "trunk"}, 8.0, "#ffe8f6", 8.0, 0.25, 0.9, 5.6, nil, 0.92),
		road_layer("core-motorway", {"motorway"}, 6.0, "#ffffff", 6.0, 0.28, 1.25, 7.2, nil, 0.95),
		road_layer("core-rail", {"rail", "transit"}, 10.0, "#fff8d6", 10.0, 0.2, 0.65, 2.8, nil, 0.85),
	)

	// Neon-haloed place & station typography.
	append(
		&layers,
		object(
			{"id", "place-names"},
			{"type", "symbol"},
			{"source", "openmaptiles"},
			{"source-layer", "place"},
			{"filter", array("in", array("get", "class"), array("literal", array("city", "town", "suburb")))},
			{
				"layout",
				object(
					{"text-field", array("coalesce", array("get", "name:latin"), array("get", "name"))},
					{"text-font", array("Noto Sans Bold")},
					{
						"text-size",
						array("interpolate", array("linear"), array("zoom"), u64(10), u64(12), u64(16), u64(18)),
					},
					{"text-letter-spacing", 0.2},
					{"text-transform", "uppercase"},
					{"text-max-width", u64(8)},
					{"text-padding", u64(12)},
				),
			},
			{
				"paint",
				object(
					{"text-color", "#ffd6f0"},
					{"text-halo-color", "rgba(255, 47, 168, 0.58)"},
					{"text-halo-width", 2.0},
					{"text-halo-blur", 2.0},
				),
			},
		),
		object(
			{"id", "stations"},
			{"type", "symbol"},
			{"source", "openmaptiles"},
			{"source-layer", "poi"},
			{"filter", array("all", array("==", array("get", "class"), "railway"), array("has", "name"))},
			{"minzoom", u64(13)},
			{
				"layout",
				object(
					{"text-field", array("coalesce", array("get", "name:latin"), array("get", "name"))},
					{"text-font", array("Noto Sans Regular")},
					{"text-size", u64(11)},
					{"text-letter-spacing", 0.1},
				),
			},
			{
				"paint",
				object(
					{"text-color", "#fff4c2"},
					{"text-halo-color", "rgba(255, 210, 63, 0.52)"},
					{"text-halo-width", 1.6},
					{"text-halo-blur", 1.5},
				),
			},
		),
	)

	if self.atmosphere {
		append(
			&layers,
			// Standalone scanlines (no dummy target needed).
			object(
				{"id", "scanlines"},
				{"type", mln_image_process.LAYER_TYPE},
				{
					"org.maplibre.mlnrs.plugin:operations",
					array(
						object({"type", "gradient"}, {"kind", "linear"}, {"angle", u64(0)}),
						object({"type", "bands"}, {"count", u64(240)}, {"width", 0.42}),
						object({"type", "color"}, {"color", "#000000"}),
						object({"type", "opacity"}, {"value", 0.12}),
					),
				},
			),
			// Standalone radial vignette.
			object(
				{"id", "vignette"},
				{"type", mln_image_process.LAYER_TYPE},
				{
					"org.maplibre.mlnrs.plugin:operations",
					array(
						object({"type", "gradient"}, {"kind", "radial"}),
						object(
							{"type", "ramp"},
							{
								"stops",
								array(
									array(0.0, "rgba(0, 0, 0, 0)"),
									array(0.54, "rgba(0, 0, 0, 0)"),
									array(1.0, "rgba(6, 0, 22, 0.78)"),
								),
							},
						),
					),
				},
			),
		)
	}

	// Shinjuku Station neon beacon.
	append(
		&layers,
		object(
			{"id", "marker-glow"},
			{"type", "circle"},
			{"source", "marker"},
			{
				"paint",
				object(
					{"circle-radius", u64(16)},
					{"circle-color", "#ff2fa8"},
					{"circle-blur", 1.0},
					{"circle-opacity", 0.82},
				),
			},
		),
		object(
			{"id", "marker"},
			{"type", "circle"},
			{"source", "marker"},
			{
				"paint",
				object(
					{"circle-radius", 6.5},
					{"circle-color", "#ffffff"},
					{"circle-stroke-color", "#ff2fa8"},
					{"circle-stroke-width", 2.5},
				),
			},
		),
		object(
			{"id", "marker-label"},
			{"type", "symbol"},
			{"source", "marker"},
			{
				"layout",
				object(
					{"text-field", "Shinjuku Station"},
					{"text-font", array("Noto Sans Bold")},
					{"text-size", u64(13)},
					{"text-anchor", "bottom"},
					{"text-offset", array(u64(0), -0.9)},
					{"text-allow-overlap", true},
				),
			},
			{
				"paint",
				object(
					{"text-color", "#ffffff"},
					{"text-halo-color", "rgba(255, 47, 168, 0.85)"},
					{"text-halo-width", 1.8},
				),
			},
		),
	)

	style := object(
		{"version", u64(8)},
		{"name", "OpenFreeMap · Neon (Shinjuku)"},
		{"glyphs", OPENFREEMAP_GLYPHS},
		{"center", array(139.7005, 35.6905)},
		{"zoom", 14.2},
		{"pitch", u64(55)},
		{"bearing", i64(-25)},
		{
			"sky",
			object(
				{"sky-color", "#0b0630"},
				{"horizon-color", "#40104a"},
				{"fog-color", "#1a0a35"},
				{"fog-ground-blend", 0.4},
				{"horizon-fog-blend", 0.6},
				{"sky-horizon-blend", 0.6},
			),
		},
		{"org.maplibre.mlnrs:targets", targets},
		{
			"sources",
			object(
				{"openmaptiles", object({"type", "vector"}, {"url", OPENFREEMAP_TILES})},
				{
					"marker",
					object(
						{"type", "geojson"},
						{
							"data",
							object(
								{"type", "Feature"},
								{"properties", object()},
								{"geometry", object({"type", "Point"}, {"coordinates", array(139.7005, 35.6905)})},
							),
						},
					),
				},
			),
		},
		{"layers", layers},
	)
	return serde_json.to_string(style, allocator)
}

// Returns memory from `allocator`; free it with `delete`.
@(private = "file", require_results)
image_effects_probe_build_watercolor_style :: proc(
	self: ^Image_Effects_Probe,
	allocator := context.allocator,
) -> string {
	object :: serde_json.json_object
	array :: serde_json.json_array
	context.allocator = context.temp_allocator // the tree that `to_string` writes

	spread := support.clamp_nan(self.spread, 4.0, 20.0)
	soften := spread / 11.0

	pitch_widen :: proc(base: f64) -> serde_json.Value {
		return array(
			"*",
			base,
			array("interpolate", array("linear"), array("pitch"), u64(0), 1.0, u64(30), 1.04, u64(60), 1.18),
		)
	}

	// Takes ownership of `width`.
	street_reserve :: proc(id: string, classes: []string, minzoom: f64, width: serde_json.Value) -> serde_json.Value {
		return object(
			{"id", id},
			{"type", "line"},
			{"source", "openmaptiles"},
			{"source-layer", "transportation"},
			{"org.maplibre.mlnrs:destination-target", "roads"},
			{
				"filter",
				array(
					"all",
					array("==", array("geometry-type"), "LineString"),
					array("in", array("get", "class"), array("literal", array_from_strings(classes))),
				),
			},
			{"minzoom", minzoom},
			{"layout", object({"line-cap", "butt"}, {"line-join", "round"})},
			{"paint", object({"line-color", "#ffffff"}, {"line-width", width})},
		)
	}

	targets := make(serde_json.Array)
	append(
		&targets,
		object({"id", "roads"}, {"max-scale", u64(1)}),
		object({"id", "reserve"}, {"max-scale", u64(1)}),
		object({"id", "water-raw"}, {"max-scale", u64(1)}),
		object({"id", "water"}, {"max-scale", u64(1)}, {"precision", "high"}),
		object({"id", "water-blur"}, {"max-scale", 0.5}, {"precision", "high"}),
		object({"id", "green-raw"}, {"max-scale", u64(1)}),
		object({"id", "green"}, {"max-scale", u64(1)}),
	)
	if self.atmosphere {
		append(&targets, object({"id", "blocks"}, {"max-scale", u64(1)}))
	}

	layers := make(serde_json.Array)
	append(
		&layers,
		// 1. Source geometry routed into lean scaled targets.
		street_reserve(
			"streets-tertiary",
			{"tertiary"},
			13.9,
			array(
				"interpolate",
				array("exponential", 1.2),
				array("zoom"),
				13.9,
				pitch_widen(0.0),
				u64(14),
				pitch_widen(1.6),
				u64(15),
				pitch_widen(3.0),
				u64(16),
				pitch_widen(4.8),
				u64(18),
				pitch_widen(12.0),
			),
		),
		street_reserve(
			"streets-secondary",
			{"secondary"},
			13.3,
			array(
				"interpolate",
				array("exponential", 1.2),
				array("zoom"),
				13.3,
				pitch_widen(0.0),
				13.4,
				pitch_widen(2.4),
				u64(14),
				pitch_widen(3.2),
				u64(15),
				pitch_widen(5.0),
				u64(16),
				pitch_widen(7.5),
				u64(18),
				pitch_widen(17.0),
			),
		),
		street_reserve(
			"streets-primary",
			{"primary"},
			10.0,
			array(
				"interpolate",
				array("exponential", 1.2),
				array("zoom"),
				u64(10),
				pitch_widen(1.6),
				u64(12),
				pitch_widen(3.2),
				u64(14),
				pitch_widen(6.2),
				u64(16),
				pitch_widen(13.0),
				u64(18),
				pitch_widen(26.0),
			),
		),
		street_reserve(
			"streets-trunk",
			{"motorway", "trunk"},
			10.0,
			array(
				"interpolate",
				array("exponential", 1.2),
				array("zoom"),
				u64(10),
				pitch_widen(3.0),
				u64(12),
				pitch_widen(6.0),
				u64(14),
				pitch_widen(11.0),
				u64(16),
				pitch_widen(21.0),
				u64(18),
				pitch_widen(40.0),
			),
		),
		// Wandering bare-paper street reserve.
		object(
			{"id", "streets-reserve"},
			{"type", mln_image_process.LAYER_TYPE},
			{"org.maplibre.mlnrs.plugin:source-target", "roads"},
			{"org.maplibre.mlnrs:destination-target", "reserve"},
			{
				"org.maplibre.mlnrs.plugin:operations",
				array(
					object({"type", "dilate"}, {"size", 1.2}),
					object(
						{"type", "blur"},
						{
							"size",
							array(
								"interpolate",
								array("linear"),
								array("zoom"),
								u64(12),
								1.8 * soften,
								u64(16),
								3.0 * soften,
							),
						},
					),
					object({"type", "noise"}, {"size", u64(72)}, {"amount", 0.19}, {"anchor", "adaptive"}),
					object({"type", "noise"}, {"size", u64(20)}, {"amount", 0.15}, {"anchor", "adaptive"}),
					object({"type", "noise"}, {"size", u64(7)}, {"amount", 0.09}, {"anchor", "adaptive"}),
					object({"type", "threshold"}, {"cutoff", 0.44}),
				),
			},
		),
		// Water polygons & rivers.
		object(
			{"id", "paint-water"},
			{"type", "fill"},
			{"source", "openmaptiles"},
			{"source-layer", "water"},
			{"org.maplibre.mlnrs:destination-target", "water-raw"},
			{"paint", object({"fill-color", "#ffffff"}, {"fill-antialias", false})},
		),
		object(
			{"id", "paint-waterway"},
			{"type", "line"},
			{"source", "openmaptiles"},
			{"source-layer", "waterway"},
			{"org.maplibre.mlnrs:destination-target", "water-raw"},
			{
				"filter",
				array(
					"all",
					array("in", array("get", "class"), array("literal", array("river", "canal"))),
					array("!=", array("get", "brunnel"), "tunnel"),
				),
			},
			{"layout", object({"line-cap", "round"}, {"line-join", "round"})},
			{
				"paint",
				object(
					{"line-color", "#ffffff"},
					{
						"line-width",
						array(
							"interpolate",
							array("exponential", 1.3),
							array("zoom"),
							u64(10),
							0.8,
							u64(14),
							3.0,
							u64(18),
							10.0,
						),
					},
				),
			},
		),
		object(
			{"id", "water-mask"},
			{"type", mln_image_process.LAYER_TYPE},
			{"org.maplibre.mlnrs.plugin:source-target", "water-raw"},
			{"org.maplibre.mlnrs:destination-target", "water"},
			{
				"org.maplibre.mlnrs.plugin:operations",
				array(
					object(
						{"type", "blur"},
						{
							"size",
							array(
								"interpolate",
								array("linear"),
								array("zoom"),
								u64(12),
								2.4 * soften,
								u64(14),
								3.2 * soften,
								u64(16),
								4.6 * soften,
							),
						},
					),
					object({"type", "noise"}, {"size", u64(58)}, {"amount", 0.16}, {"anchor", "adaptive"}),
					object({"type", "noise"}, {"size", u64(14)}, {"amount", 0.09}, {"anchor", "adaptive"}),
					object({"type", "threshold"}, {"cutoff", 0.38}),
					object({"type", "combine"}, {"target", "reserve"}, {"mode", "subtract"}),
				),
			},
		),
		object(
			{"id", "water-blur-mask"},
			{"type", mln_image_process.LAYER_TYPE},
			{"org.maplibre.mlnrs.plugin:source-target", "water"},
			{"org.maplibre.mlnrs:destination-target", "water-blur"},
			{
				"org.maplibre.mlnrs.plugin:operations",
				array(
					object(
						{"type", "blur"},
						{
							"size",
							array(
								"interpolate",
								array("linear"),
								array("zoom"),
								u64(12),
								5.0 * soften,
								u64(16),
								10.0 * soften,
							),
						},
					),
				),
			},
		),
		// Parks & green areas.
		object(
			{"id", "paint-park"},
			{"type", "fill"},
			{"source", "openmaptiles"},
			{"source-layer", "park"},
			{"org.maplibre.mlnrs:destination-target", "green-raw"},
			{"paint", object({"fill-color", "#ffffff"}, {"fill-antialias", false})},
		),
		object(
			{"id", "paint-landcover"},
			{"type", "fill"},
			{"source", "openmaptiles"},
			{"source-layer", "landcover"},
			{"org.maplibre.mlnrs:destination-target", "green-raw"},
			{"filter", array("in", array("get", "class"), array("literal", array("wood", "grass", "farmland")))},
			{"paint", object({"fill-color", "#ffffff"}, {"fill-antialias", false})},
		),
		object(
			{"id", "paint-landuse"},
			{"type", "fill"},
			{"source", "openmaptiles"},
			{"source-layer", "landuse"},
			{"org.maplibre.mlnrs:destination-target", "green-raw"},
			{
				"filter",
				array(
					"in",
					array("get", "class"),
					array("literal", array("cemetery", "stadium", "park", "recreation_ground")),
				),
			},
			{"paint", object({"fill-color", "#ffffff"}, {"fill-antialias", false})},
		),
		object(
			{"id", "green-mask"},
			{"type", mln_image_process.LAYER_TYPE},
			{"org.maplibre.mlnrs.plugin:source-target", "green-raw"},
			{"org.maplibre.mlnrs:destination-target", "green"},
			{
				"org.maplibre.mlnrs.plugin:operations",
				array(
					object(
						{"type", "blur"},
						{
							"size",
							array(
								"interpolate",
								array("linear"),
								array("zoom"),
								u64(12),
								2.8 * soften,
								u64(14),
								3.6 * soften,
								u64(16),
								5.0 * soften,
							),
						},
					),
					object({"type", "noise"}, {"size", u64(58)}, {"amount", 0.16}, {"anchor", "adaptive"}),
					object({"type", "noise"}, {"size", u64(14)}, {"amount", 0.09}, {"anchor", "adaptive"}),
					object({"type", "threshold"}, {"cutoff", 0.64}),
					object({"type", "combine"}, {"target", "reserve"}, {"mode", "subtract"}),
				),
			},
		),
	)

	if self.atmosphere {
		append(
			&layers,
			object(
				{"id", "draw-blocks"},
				{"type", "fill"},
				{"source", "openmaptiles"},
				{"source-layer", "building"},
				{"org.maplibre.mlnrs:destination-target", "blocks"},
				{"minzoom", u64(13)},
				{
					"paint",
					object(
						{"fill-color", "#000000"},
						{
							"fill-opacity",
							array(
								"match",
								array("%", array("to-number", array("id"), u64(0)), u64(4)),
								u64(0),
								0.7,
								u64(1),
								0.85,
								u64(2),
								1.0,
								0.6,
							),
						},
					),
				},
			),
		)
	}

	// 2. Visible watercolor composition on warm cotton paper.
	append(
		&layers,
		object({"id", "paper"}, {"type", "background"}, {"paint", object({"background-color", "#f9f3e3"})}),
		// Multi-octave sienna / ochre / rose land wash with bare-paper roads carved out.
		object(
			{"id", "land-wash"},
			{"type", mln_image_process.LAYER_TYPE},
			{
				"org.maplibre.mlnrs.plugin:operations",
				array(
					object({"type", "gradient"}, {"kind", "linear"}, {"length", 1_000_000_000.0}),
					object({"type", "noise"}, {"size", u64(560)}, {"amount", 0.45}, {"anchor", "adaptive"}),
					object({"type", "noise"}, {"size", u64(140)}, {"amount", 0.25}, {"anchor", "adaptive"}),
					object({"type", "noise"}, {"size", u64(36)}, {"amount", 0.10}, {"anchor", "adaptive"}),
					object(
						{"type", "ramp"},
						{
							"stops",
							array(
								array(0.14, "rgba(180, 166, 180, 0.62)"),
								array(0.28, "rgba(169, 164, 99, 0.55)"),
								array(0.40, "rgba(221, 182, 110, 0.55)"),
								array(0.50, "rgba(236, 217, 138, 0.42)"),
								array(0.60, "rgba(221, 182, 110, 0.62)"),
								array(0.72, "rgba(218, 154, 92, 0.66)"),
								array(0.84, "rgba(201, 122, 128, 0.62)"),
								array(0.95, "rgba(200, 116, 62, 0.75)"),
							),
						},
					),
					object({"type", "combine"}, {"target", "reserve"}, {"mode", "subtract"}),
				),
			},
		),
		// Wet-in-wet olive-gold bleed around park borders.
		object(
			{"id", "parks-bleed"},
			{"type", mln_image_process.LAYER_TYPE},
			{"org.maplibre.mlnrs.plugin:source-target", "green"},
			{
				"org.maplibre.mlnrs.plugin:operations",
				array(
					object(
						{"type", "blur"},
						{
							"size",
							array(
								"interpolate",
								array("linear"),
								array("zoom"),
								u64(12),
								4.0 * soften,
								u64(16),
								7.0 * soften,
							),
						},
					),
					object({"type", "noise"}, {"size", u64(38)}, {"amount", 0.14}, {"anchor", "adaptive"}),
					object(
						{"type", "ramp"},
						{
							"stops",
							array(
								array(0.10, "rgba(0, 0, 0, 0)"),
								array(0.18, "rgba(173, 173, 102, 0.52)"),
								array(0.48, "rgba(173, 173, 102, 0.28)"),
							),
						},
					),
					object({"type", "combine"}, {"target", "green"}, {"mode", "subtract"}),
					object({"type", "combine"}, {"target", "reserve"}, {"mode", "subtract"}),
				),
			},
		),
	)

	if self.atmosphere {
		// Two translucent off-register building glazes + dried land wash edge.
		glaze_opacity :: proc(a, b, c_: f64) -> serde_json.Value {
			return array(
				"interpolate",
				array("linear"),
				array("zoom"),
				u64(13),
				array("*", a, array("interpolate", array("linear"), array("pitch"), u64(30), 1.0, u64(60), 0.58)),
				u64(15),
				array("*", b, array("interpolate", array("linear"), array("pitch"), u64(30), 1.0, u64(60), 0.58)),
				u64(17),
				array("*", c_, array("interpolate", array("linear"), array("pitch"), u64(30), 1.0, u64(60), 0.58)),
			)
		}
		append(
			&layers,
			object(
				{"id", "glaze-warm"},
				{"type", mln_image_process.LAYER_TYPE},
				{"org.maplibre.mlnrs.plugin:source-target", "blocks"},
				{"minzoom", u64(13)},
				{
					"org.maplibre.mlnrs.plugin:operations",
					array(
						object(
							{"type", "offset"},
							{
								"translate",
								array(
									"interpolate",
									array("linear"),
									array("zoom"),
									u64(13),
									array("literal", array(1.0, 0.7)),
									u64(16),
									array("literal", array(1.6, 1.1)),
								),
							},
						),
						object({"type", "color"}, {"color", "#8a5040"}),
						object({"type", "opacity"}, {"value", glaze_opacity(0.16, 0.34, 0.36)}),
						object({"type", "combine"}, {"target", "reserve"}, {"mode", "subtract"}),
					),
				},
			),
			object(
				{"id", "glaze-cool"},
				{"type", mln_image_process.LAYER_TYPE},
				{"org.maplibre.mlnrs.plugin:source-target", "blocks"},
				{"minzoom", u64(13)},
				{
					"org.maplibre.mlnrs.plugin:operations",
					array(
						object(
							{"type", "blur"},
							{"size", array("interpolate", array("linear"), array("zoom"), u64(13), 0.8, u64(16), 1.3)},
						),
						object(
							{"type", "offset"},
							{
								"translate",
								array(
									"interpolate",
									array("linear"),
									array("zoom"),
									u64(13),
									array("literal", array(-1.2, -1.5)),
									u64(16),
									array("literal", array(-2.0, -2.4)),
								),
							},
						),
						object({"type", "color"}, {"color", "#7a6478"}),
						object({"type", "opacity"}, {"value", glaze_opacity(0.14, 0.28, 0.32)}),
						object({"type", "combine"}, {"target", "reserve"}, {"mode", "subtract"}),
					),
				},
			),
			// Dried dark sepia rim along the borders of each land wash.
			object(
				{"id", "land-dried-edge"},
				{"type", mln_image_process.LAYER_TYPE},
				{"org.maplibre.mlnrs.plugin:source-target", "reserve"},
				{
					"org.maplibre.mlnrs.plugin:operations",
					array(
						object({"type", "invert"}),
						object(
							{"type", "high-pass"},
							{"size", array("interpolate", array("linear"), array("zoom"), u64(12), 2.2, u64(16), 3.4)},
						),
						object({"type", "noise"}, {"size", u64(24)}, {"amount", 0.16}, {"anchor", "adaptive"}),
						object(
							{"type", "ramp"},
							{
								"stops",
								array(
									array(0.08, "rgba(0, 0, 0, 0)"),
									array(0.22, "rgba(110, 58, 28, 0.22)"),
									array(0.42, "rgba(110, 58, 28, 0.48)"),
								),
							},
						),
						object({"type", "combine"}, {"target", "reserve"}, {"mode", "subtract"}),
					),
				},
			),
		)
	}

	// Deep teal Thames water wash + tide lines + dark pooled banks, and dual-green park wash.
	append(
		&layers,
		object(
			{"id", "water-wash"},
			{"type", mln_image_process.LAYER_TYPE},
			{"org.maplibre.mlnrs.plugin:source-target", "water-blur"},
			{
				"org.maplibre.mlnrs.plugin:operations",
				array(
					object({"type", "noise"}, {"size", u64(80)}, {"amount", 0.06}, {"anchor", "adaptive"}),
					object(
						{"type", "ramp"},
						{
							"stops",
							array(
								array(0.48, "rgba(42, 104, 120, 1)"),
								array(0.70, "rgba(79, 141, 152, 1)"),
								array(0.95, "rgba(122, 170, 168, 1)"),
							),
						},
					),
					object({"type", "combine"}, {"target", "water"}, {"mode", "multiply"}),
				),
			},
		),
		object(
			{"id", "green-wash"},
			{"type", mln_image_process.LAYER_TYPE},
			{"org.maplibre.mlnrs.plugin:source-target", "green"},
			{
				"org.maplibre.mlnrs.plugin:operations",
				array(
					object({"type", "opacity"}, {"value", 0.74}),
					object({"type", "noise"}, {"size", u64(170)}, {"amount", 0.42}, {"anchor", "adaptive"}),
					object({"type", "noise"}, {"size", u64(42)}, {"amount", 0.20}, {"anchor", "adaptive"}),
					object(
						{"type", "ramp"},
						{
							"stops",
							array(
								array(0.18, "rgba(70, 105, 74, 1)"),
								array(0.34, "rgba(111, 152, 120, 1)"),
								array(0.55, "rgba(129, 160, 109, 1)"),
								array(0.72, "rgba(147, 168, 98, 1)"),
								array(0.90, "rgba(180, 183, 102, 1)"),
							),
						},
					),
					object({"type", "combine"}, {"target", "green"}, {"mode", "multiply"}),
				),
			},
		),
		object(
			{"id", "water-bank"},
			{"type", mln_image_process.LAYER_TYPE},
			{"org.maplibre.mlnrs.plugin:source-target", "water"},
			{
				"org.maplibre.mlnrs.plugin:operations",
				array(
					object(
						{"type", "high-pass"},
						{"size", array("interpolate", array("linear"), array("zoom"), u64(12), 1.5, u64(16), 2.4)},
					),
					object({"type", "noise"}, {"size", u64(20)}, {"amount", 0.12}, {"anchor", "adaptive"}),
					object(
						{"type", "ramp"},
						{
							"stops",
							array(
								array(0.05, "rgba(0, 0, 0, 0)"),
								array(0.20, "rgba(29, 74, 88, 0.65)"),
								array(0.42, "rgba(29, 74, 88, 0.88)"),
							),
						},
					),
					object({"type", "combine"}, {"target", "water"}, {"mode", "multiply"}),
				),
			},
		),
	)

	if self.atmosphere {
		append(
			&layers,
			// Interior tide bands inside the Thames.
			object(
				{"id", "water-tides"},
				{"type", mln_image_process.LAYER_TYPE},
				{"org.maplibre.mlnrs.plugin:source-target", "water-blur"},
				{
					"org.maplibre.mlnrs.plugin:operations",
					array(
						object({"type", "noise"}, {"size", u64(40)}, {"amount", 0.06}, {"anchor", "adaptive"}),
						object({"type", "opacity"}, {"value", 0.93}),
						object({"type", "bands"}, {"count", u64(3)}, {"width", 0.035}),
						object({"type", "color"}, {"color", "#1d4a58"}),
						object({"type", "opacity"}, {"value", 0.42}),
						object({"type", "combine"}, {"target", "water"}, {"mode", "multiply"}),
					),
				},
			),
			// Fine paper tooth & pigment granulation.
			object(
				{"id", "paper-tooth"},
				{"type", mln_image_process.LAYER_TYPE},
				{
					"org.maplibre.mlnrs.plugin:operations",
					array(
						object({"type", "gradient"}, {"kind", "linear"}, {"length", 1_000_000_000.0}),
						object({"type", "noise"}, {"size", u64(4)}, {"amount", 0.42}, {"anchor", "viewport"}),
						object({"type", "noise"}, {"size", u64(14)}, {"amount", 0.18}, {"anchor", "viewport"}),
						object(
							{"type", "ramp"},
							{"stops", array(array(0.55, "rgba(0, 0, 0, 0)"), array(0.82, "rgba(74, 56, 38, 0.14)"))},
						),
						object(
							{"type", "opacity"},
							{
								"value",
								array(
									"interpolate",
									array("linear"),
									array("pitch"),
									u64(0),
									1.0,
									u64(40),
									0.72,
									u64(60),
									0.45,
								),
							},
						),
					),
				},
			),
			// Warm tea-stained rim around the sheet.
			object(
				{"id", "paper-rim"},
				{"type", mln_image_process.LAYER_TYPE},
				{
					"org.maplibre.mlnrs.plugin:operations",
					array(
						object({"type", "gradient"}, {"kind", "radial"}),
						object({"type", "noise"}, {"size", u64(180)}, {"amount", 0.14}, {"anchor", "viewport"}),
						object(
							{"type", "ramp"},
							{
								"stops",
								array(
									array(0.44, "rgba(0, 0, 0, 0)"),
									array(0.76, "rgba(138, 90, 46, 0.14)"),
									array(1.0, "rgba(138, 90, 46, 0.36)"),
								),
							},
						),
					),
				},
			),
		)
	}

	// Tilted-view horizon dissolve into cotton paper + warm sepia / deep blue typography.
	append(
		&layers,
		object(
			{"id", "horizon-dissolve"},
			{"type", mln_image_process.LAYER_TYPE},
			{
				"org.maplibre.mlnrs.plugin:operations",
				array(
					object({"type", "gradient"}, {"kind", "linear"}, {"angle", u64(0)}),
					object(
						{"type", "ramp"},
						{
							"stops",
							array(
								array(0.0, "rgba(249, 243, 227, 0.82)"),
								array(0.22, "rgba(249, 243, 227, 0.42)"),
								array(0.45, "rgba(249, 243, 227, 0)"),
							),
						},
					),
					object(
						{"type", "opacity"},
						{
							"value",
							array(
								"interpolate",
								array("linear"),
								array("pitch"),
								u64(25),
								0.0,
								u64(50),
								0.85,
								u64(70),
								1.0,
							),
						},
					),
				),
			},
		),
		object(
			{"id", "river-names"},
			{"type", "symbol"},
			{"source", "openmaptiles"},
			{"source-layer", "waterway"},
			{
				"filter",
				array(
					"all",
					array("==", array("get", "class"), "river"),
					array("!=", array("get", "brunnel"), "tunnel"),
				),
			},
			{"minzoom", u64(12)},
			{
				"layout",
				object(
					{"symbol-placement", "line"},
					{"text-field", array("get", "name")},
					{"text-font", array("Noto Sans Italic")},
					{
						"text-size",
						array("interpolate", array("linear"), array("zoom"), u64(12), u64(13), u64(16), u64(18)),
					},
					{"text-letter-spacing", 0.4},
					{
						"symbol-spacing",
						array("interpolate", array("linear"), array("zoom"), u64(12), u64(520), u64(16), u64(900)),
					},
					{"text-max-angle", u64(25)},
				),
			},
			{
				"paint",
				object(
					{"text-color", "#174a78"},
					{"text-halo-color", "rgba(150, 190, 196, 0.6)"},
					{"text-halo-width", 1.0},
				),
			},
		),
		object(
			{"id", "district-names"},
			{"type", "symbol"},
			{"source", "openmaptiles"},
			{"source-layer", "place"},
			{
				"filter",
				array(
					"any",
					array("==", array("get", "class"), "suburb"),
					array("all", array("==", array("get", "class"), "quarter"), array(">=", array("zoom"), u64(14))),
				),
			},
			{
				"layout",
				object(
					{"text-field", array("get", "name")},
					{"text-font", array("Noto Sans Bold")},
					{"text-transform", "uppercase"},
					{
						"text-size",
						array(
							"interpolate",
							array("linear"),
							array("zoom"),
							u64(11),
							array("match", array("get", "class"), "suburb", u64(11), u64(10)),
							u64(16),
							array("match", array("get", "class"), "suburb", u64(15), 12.5),
						),
					},
					{"text-letter-spacing", 0.32},
					{"text-max-width", u64(9)},
					{
						"text-padding",
						array("interpolate", array("linear"), array("zoom"), u64(12), u64(46), u64(16), u64(14)),
					},
				),
			},
			{
				"paint",
				object(
					{"text-color", "#7b4a26"},
					{"text-halo-color", "rgba(249, 243, 227, 0.85)"},
					{"text-halo-width", 1.5},
					{"text-halo-blur", 0.5},
				),
			},
		),
		object(
			{"id", "neighbourhood-names"},
			{"type", "symbol"},
			{"source", "openmaptiles"},
			{"source-layer", "place"},
			{"filter", array("==", array("get", "class"), "neighbourhood")},
			{"minzoom", u64(15)},
			{
				"layout",
				object(
					{"text-field", array("get", "name")},
					{"text-font", array("Noto Sans Italic")},
					{
						"text-size",
						array("interpolate", array("linear"), array("zoom"), u64(15), u64(12), u64(17), u64(14)),
					},
					{"text-letter-spacing", 0.08},
					{"text-max-width", u64(8)},
					{"text-padding", u64(14)},
				),
			},
			{
				"paint",
				object(
					{"text-color", "#7b4a26"},
					{"text-halo-color", "rgba(249, 243, 227, 0.85)"},
					{"text-halo-width", 1.3},
				),
			},
		),
		object(
			{"id", "city-name"},
			{"type", "symbol"},
			{"source", "openmaptiles"},
			{"source-layer", "place"},
			{"filter", array("==", array("get", "class"), "city")},
			{"maxzoom", 11.5},
			{
				"layout",
				object(
					{"text-field", array("get", "name")},
					{"text-font", array("Noto Sans Bold")},
					{"text-size", u64(20)},
					{"text-letter-spacing", 0.45},
					{"text-transform", "uppercase"},
				),
			},
			{
				"paint",
				object(
					{"text-color", "#7b4a26"},
					{"text-halo-color", "rgba(249, 243, 227, 0.85)"},
					{"text-halo-width", 1.6},
				),
			},
		),
	)

	style := object(
		{"version", u64(8)},
		{"name", "OpenFreeMap · Watercolor (London)"},
		{"glyphs", OPENFREEMAP_GLYPHS},
		{"center", array(-0.1122, 51.5063)},
		{"zoom", 14.2},
		{"pitch", u64(55)},
		{"bearing", u64(75)},
		{
			"sky",
			object(
				{"sky-color", "#f9f3e3"},
				{"horizon-color", "#f9f3e3"},
				{"fog-color", "#f9f3e3"},
				{"fog-ground-blend", 0.5},
				{"horizon-fog-blend", 0.8},
				{"sky-horizon-blend", 0.8},
			),
		},
		{"org.maplibre.mlnrs:targets", targets},
		{"sources", object({"openmaptiles", object({"type", "vector"}, {"url", OPENFREEMAP_TILES})})},
		{"layers", layers},
	)
	return serde_json.to_string(style, allocator)
}

@(private = "file")
image_effects_probe_reload :: proc(self: ^Image_Effects_Probe, cx: ^Probe_Cx) {
	probe_cx_emit(
		cx,
		Lab_Effect_Load_Style_Json {
			json = image_effects_probe_build_style_json(self, cx.effects.allocator),
			dark = self.look != "watercolor",
		},
	)
}

@(private = "file")
image_effects_probe_move_to_scene :: proc(self: ^Image_Effects_Probe, cx: ^Probe_Cx, animate: bool) {
	lat, lon, zoom, pitch, bearing: f64
	if self.look == "watercolor" {
		lat, lon, zoom, pitch, bearing = 51.5063, -0.1122, 14.2, 55.0, 75.0 // London & River Thames
	} else {
		lat, lon, zoom, pitch, bearing = 35.6905, 139.7005, 14.2, 55.0, -25.0 // Shinjuku, Tokyo
	}
	if center, err := mln_style.lat_lng_make(lat, lon); err == nil {
		probe_cx_camera(
			cx,
			{
				mode = .Ease if animate else .Jump,
				camera = {center = center, zoom = zoom, pitch = pitch, bearing = bearing},
				animation = {duration = 650 * time.Millisecond if animate else 0},
			},
		)
	}
}

@(private = "file")
image_effects_probe_meta :: proc(self: ^Probe) -> Probe_Meta {
	return {
		id = "image-effects",
		title = "Neon & watercolor",
		icon = "sparkles",
		description = "Tokyo neon lights and London watercolor on live map tiles.",
		needs_tap = false,
		owns_style = true,
	}
}

@(private = "file")
image_effects_probe_controls :: proc(self: ^Probe, _: ^Host_State, allocator: runtime.Allocator) -> []Control {
	self := container_of(self, Image_Effects_Probe, "probe")
	spread_label, atmosphere_label: string
	if self.look == "watercolor" {
		spread_label, atmosphere_label = "Wash softness", "Paper & glazes"
	} else {
		spread_label, atmosphere_label = "Glow spread", "Outlines & vignette"
	}
	looks := make([dynamic]Segment_Option, allocator)
	append(
		&looks,
		segment_option_make("neon", "Neon", allocator),
		segment_option_make("watercolor", "Watercolor", allocator),
	)
	controls := make([dynamic]Control, allocator)
	append(
		&controls,
		control_segmented("look", "Look", self.look, looks[:], allocator),
		control_slider("spread", spread_label, self.spread, 4.0, 20.0, 1.0, " px", allocator),
		control_switch("atmosphere", atmosphere_label, self.atmosphere, allocator),
		control_stat("source", "Live OpenFreeMap vector tiles (OpenStreetMap)", allocator),
	)
	return controls[:]
}

@(private = "file")
image_effects_probe_activate :: proc(self: ^Probe, cx: ^Probe_Cx) {
	self := container_of(self, Image_Effects_Probe, "probe")
	image_effects_probe_reload(self, cx)
	image_effects_probe_move_to_scene(self, cx, false)
}

@(private = "file")
image_effects_probe_on_control :: proc(self: ^Probe, id: string, value: Control_Value, cx: ^Probe_Cx) {
	self := container_of(self, Image_Effects_Probe, "probe")
	switch id {
	case "look":
		if v, ok := value.(string); ok {
			probe_set_string(&self.look, v, self.allocator)
			image_effects_probe_reload(self, cx)
			image_effects_probe_move_to_scene(self, cx, true)
		}
	case "spread":
		if v, ok := value.(f64); ok {
			self.spread = v
			image_effects_probe_reload(self, cx)
		}
	case "atmosphere":
		if v, ok := value.(bool); ok {
			self.atmosphere = v
			image_effects_probe_reload(self, cx)
		}
	}
}

// The JSON array of copies of `strings_`. Returns memory from `allocator`; free
// it with `serde_json.value_destroy`.
@(private, require_results)
array_from_strings :: proc(strings_: []string, allocator := context.allocator) -> serde_json.Value {
	array := make(serde_json.Array, 0, len(strings_), allocator)
	for s in strings_ {
		append(&array, serde_json.value_from_str(s, allocator))
	}
	return array
}

// Sets `key` to `value`, instead of the value it had. Copies `key`, and `value`
// when it is a string; takes ownership of another `value`. What is copied comes
// from the object's allocator, as `value` must.
@(private)
object_set :: proc(object: ^serde_json.Object, key: string, value: serde_json.Value) {
	value := value
	if s, ok := value.(string); ok {
		value = serde_json.value_from_str(s, object.allocator)
	}
	old, replaced := serde_json.object_insert(object, strings.clone(key, object.allocator), value)
	if replaced {
		serde_json.value_destroy(&old, object.allocator)
	}
}
