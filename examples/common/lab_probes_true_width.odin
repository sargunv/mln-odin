package mln_examples_common

// Showcase: "True-width streets" (`mln:plugins/camera_scale`).
//
// Compares real OpenFreeMap (OpenStreetMap) road widths rendered with
// `["/", width_m, ["org.maplibre.mlnrs.plugin.camera-scale"]]` against an honest
// zoom-only exponential expression calibrated at 45° N. In Web Mercator,
// ground meters per pixel scales with `cos(latitude)`, so a zoom-only
// approximation is accurate near 45° N, +41% too wide near the Equator, and
// −51% too narrow near the Arctic Circle, while `camera-scale` stays exact
// everywhere.

import "base:runtime"
import "core:c/libc"
import "core:fmt"
import "core:math"
import "core:strings"
import mln_camera_scale "mln:plugins/camera_scale"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// Reference latitude for the honest zoom-only baseline expression.
@(private = "file")
CALIBRATION_LAT_DEG :: f64(45.0)

// Its strings are constants.
@(private = "file")
Road_Class :: struct {
	layer_id: string,
	classes:  []string, // Borrowed: static.
	width_m:  f64,
	color:    string,
}

// Real OpenMapTiles `transportation` classes mapped to representative
// curb-to-curb widths in meters.
@(private = "file", rodata)
road_classes := [?]Road_Class {
	{layer_id = "tw-service", classes = []string{"service", "path", "track"}, width_m = 3.5, color = "#cbd5e1"},
	{layer_id = "tw-minor", classes = []string{"minor"}, width_m = 7.5, color = "#94a3b8"},
	{layer_id = "tw-tertiary", classes = []string{"tertiary"}, width_m = 11.0, color = "#f59e0b"},
	{layer_id = "tw-secondary", classes = []string{"secondary"}, width_m = 15.0, color = "#14b8a6"},
	{layer_id = "tw-primary", classes = []string{"primary"}, width_m = 20.0, color = "#0284c7"},
	{layer_id = "tw-major", classes = []string{"motorway", "trunk"}, width_m = 26.0, color = "#1d4ed8"},
}

// Its strings are constants.
@(private = "file")
City_Preset :: struct {
	id:    string,
	label: string,
	lat:   f64,
	lng:   f64,
	zoom:  f64,
}

// Three real cities spanning Equator -> mid-latitude -> Arctic Circle.
@(private = "file", rodata)
cities := [?]City_Preset {
	{id = "singapore", label = "Singapore 1°", lat = 1.2838, lng = 103.8515, zoom = 16.0},
	{id = "turin", label = "Turin 45°", lat = 45.0703, lng = 7.6869, zoom = 16.0},
	{id = "tromso", label = "Tromsø 70°", lat = 69.6492, lng = 18.9553, zoom = 16.0},
}

// Make it with `true_width_probe_default`; free it with
// `true_width_probe_destroy`.
@(private)
True_Width_Probe :: struct {
	probe:        Probe,
	mode:         string, // Owned.
	city:         string, // Owned.
	scale_factor: f64,
	allocator:    runtime.Allocator,
}

@(private)
true_width_probe_destroy :: proc(self: ^True_Width_Probe) {
	delete(self.mode, self.allocator)
	delete(self.city, self.allocator)
	self^ = {}
}

// Returns memory from `allocator`; free it with `true_width_probe_destroy`.
@(private, require_results)
true_width_probe_default :: proc(allocator := context.allocator) -> True_Width_Probe {
	return {
		probe = {vtable = &true_width_probe_vtable},
		mode = strings.clone("real", allocator),
		city = strings.clone("singapore", allocator),
		scale_factor = 1.0,
		allocator = allocator,
	}
}

@(private = "file", require_results)
mercator_meters_per_pixel :: proc(latitude, zoom: f64) -> f64 {
	lat_lng := mln_style.lat_lng_saturating(latitude, 0.0, .Unwrapped)
	return(
		mln_style.world_mapping_height_meters_per_world_unit(&mln_style.mercator, &lat_lng) /
		(mln_style.TILE_SIZE_D * libc.exp2(zoom)) \
	)
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
true_width_probe_width_expr :: proc(
	self: ^True_Width_Probe,
	road: ^Road_Class,
	allocator := context.allocator,
) -> serde_json.Value {
	array :: serde_json.json_array
	context.allocator = allocator
	meters := road.width_m * self.scale_factor
	if self.mode == "zoom" {
		// Best-effort standard MapLibre expression without camera-scale:
		// exact at 45° N across zooms 10..20, distorted at other latitudes.
		px_z10 := meters / mercator_meters_per_pixel(CALIBRATION_LAT_DEG, 10.0)
		px_z20 := meters / mercator_meters_per_pixel(CALIBRATION_LAT_DEG, 20.0)
		return array("interpolate", array("exponential", u64(2)), array("zoom"), u64(10), px_z10, u64(20), px_z20)
	}
	return array("/", meters, array(mln_camera_scale.CAMERA_SCALE_EXPRESSION))
}

// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
true_width_probe_build_style_json :: proc(self: ^True_Width_Probe, allocator := context.allocator) -> string {
	object :: serde_json.json_object
	array :: serde_json.json_array
	context.allocator = context.temp_allocator // the tree that `to_string` writes

	layers := make(serde_json.Array)
	append(
		&layers,
		object({"id", "bg"}, {"type", "background"}, {"paint", object({"background-color", "#f4f5f7"})}),
		object(
			{"id", "parks"},
			{"type", "fill"},
			{"source", "openmaptiles"},
			{"source-layer", "park"},
			{"paint", object({"fill-color", "#dcecd8"})},
		),
		object(
			{"id", "water"},
			{"type", "fill"},
			{"source", "openmaptiles"},
			{"source-layer", "water"},
			{"paint", object({"fill-color", "#cfe2f3"})},
		),
		object(
			{"id", "buildings-fill"},
			{"type", "fill"},
			{"source", "openmaptiles"},
			{"source-layer", "building"},
			{"paint", object({"fill-color", "#e2e6ec"})},
		),
	)

	// Opaque road fills avoid alpha-blending dark dots at vector segment joints.
	for &road in road_classes {
		classes := make(serde_json.Array, 0, len(road.classes))
		for class in road.classes {
			append(&classes, class)
		}
		append(
			&layers,
			object(
				{"id", road.layer_id},
				{"type", "line"},
				{"source", "openmaptiles"},
				{"source-layer", "transportation"},
				{"filter", array("in", array("get", "class"), array("literal", classes))},
				{"layout", object({"line-cap", "round"}, {"line-join", "round"})},
				{
					"paint",
					object({"line-width", true_width_probe_width_expr(self, &road)}, {"line-color", road.color}),
				},
			),
		)
	}

	// Draw crisp building outlines above roads so oversized zoom-only roads
	// visibly spill past building footprints near the Equator.
	append(
		&layers,
		object(
			{"id", "buildings-outline"},
			{"type", "line"},
			{"source", "openmaptiles"},
			{"source-layer", "building"},
			{"paint", object({"line-color", "#64748b"}, {"line-width", 0.9}, {"line-opacity", 0.7})},
		),
	)

	append(
		&layers,
		object(
			{"id", "street-labels"},
			{"type", "symbol"},
			{"source", "openmaptiles"},
			{"source-layer", "transportation_name"},
			{
				"layout",
				object(
					{"symbol-placement", "line"},
					{"text-field", array("get", "name")},
					{"text-font", array("Noto Sans Regular")},
					{"text-size", u64(11)},
					{"text-max-angle", u64(30)},
				),
			},
			{"paint", object({"text-color", "#141b24"}, {"text-halo-color", "#f4f5f7"}, {"text-halo-width", 1.6})},
		),
	)

	style := object(
		{"version", u64(8)},
		{"name", "OpenFreeMap · True-width"},
		{"glyphs", "https://tiles.openfreemap.org/fonts/{fontstack}/{range}.pbf"},
		{
			"sources",
			object({"openmaptiles", object({"type", "vector"}, {"url", "https://tiles.openfreemap.org/planet"})}),
		},
		{"layers", layers},
	)
	return serde_json.to_string(style, allocator)
}

@(private = "file")
true_width_probe_sync_widths :: proc(self: ^True_Width_Probe, cx: ^Probe_Cx) {
	for &road in road_classes {
		width := true_width_probe_width_expr(self, &road, context.temp_allocator)
		probe_cx_set_layer_property(
			cx,
			road.layer_id,
			"line-width",
			serde_json.to_string(width, context.temp_allocator),
		)
	}
}

@(private = "file")
true_width_probe_jump_to_city :: proc(self: ^True_Width_Probe, cx: ^Probe_Cx) {
	preset := &cities[0]
	for &city in cities {
		if city.id == self.city {
			preset = &city
			break
		}
	}
	center, err := mln_style.lat_lng_make(preset.lat, preset.lng)
	if err != nil {
		return
	}
	probe_cx_camera(
		cx,
		{
			mode = .Jump,
			camera = {center = center, zoom = preset.zoom, pitch = 0.0, bearing = 0.0},
			animation = {},
			phase = .None,
		},
	)
}

@(private = "file", rodata)
true_width_probe_vtable := Probe_VTable {
	meta = true_width_probe_meta,
	controls = true_width_probe_controls,
	activate = true_width_probe_activate,
	on_control = true_width_probe_on_control,
	destroy = proc(self: ^Probe) {
		self := container_of(self, True_Width_Probe, "probe")
		allocator := self.allocator
		true_width_probe_destroy(self)
		free(self, allocator)
	},
}

@(private = "file")
true_width_probe_meta :: proc(self: ^Probe) -> Probe_Meta {
	return {
		id = "true-width",
		title = "True-width streets",
		icon = "ruler",
		description = "Real roads in physical meters vs a 45° N zoom approximation.",
		needs_tap = false,
		owns_style = true,
	}
}

@(private = "file")
true_width_probe_controls :: proc(self: ^Probe, host: ^Host_State, allocator: runtime.Allocator) -> []Control {
	self := container_of(self, True_Width_Probe, "probe")
	lat := host.camera.latitude
	zoom := host.camera.zoom
	mpp := mercator_meters_per_pixel(lat, zoom)
	ref_mpp := mercator_meters_per_pixel(CALIBRATION_LAT_DEG, zoom)
	// Zoom-only width in ground meters divided by true width in ground meters:
	// (width_m / ref_mpp) * mpp / width_m = mpp / ref_mpp.
	zoom_err_pct := ((mpp / ref_mpp) - 1.0) * 100.0
	err_rounded := support.saturating_cast(i32, math.round(zoom_err_pct))
	err_label := "exact"
	if err_rounded > 0 {
		err_label = fmt.tprintf("+%d%% wide", err_rounded)
	} else if err_rounded < 0 {
		err_label = fmt.tprintf("%d%% narrow", err_rounded)
	}
	hemi := "N" if lat >= 0.0 else "S"
	mpp_str := fixed_text(mpp, 0) if mpp >= 10.0 else fixed_text(mpp, 2)

	modes := make([dynamic]Segment_Option, 0, 2, allocator)
	append(
		&modes,
		segment_option_make("real", "True meters", allocator),
		segment_option_make("zoom", "Zoom (45° N)", allocator),
	)
	city_options := make([dynamic]Segment_Option, 0, len(cities), allocator)
	for city in cities {
		append(&city_options, segment_option_make(city.id, city.label, allocator))
	}

	controls := make([dynamic]Control, 0, 4, allocator)
	append(
		&controls,
		control_segmented("mode", "Road widths", self.mode, modes[:], allocator),
		control_segmented("city", "Latitude", self.city, city_options[:], allocator),
		control_slider_display(
			"scale",
			"Width multiplier",
			self.scale_factor,
			0.5,
			2.0,
			0.1,
			fmt.tprintf("%s×", fixed_text(self.scale_factor, 1)),
			allocator,
		),
		control_stat(
			"scale-stat",
			fmt.tprintf(
				"Live OpenFreeMap · %s° %s · 1 px = %s m · Zoom (45° N) is %s",
				fixed_text(abs(lat), 1),
				hemi,
				mpp_str,
				err_label,
			),
			allocator,
		),
	)
	return controls[:]
}

@(private = "file")
true_width_probe_activate :: proc(self: ^Probe, cx: ^Probe_Cx) {
	self := container_of(self, True_Width_Probe, "probe")
	probe_cx_emit(
		cx,
		Lab_Effect_Load_Style_Json{json = true_width_probe_build_style_json(self, cx.effects.allocator), dark = false},
	)
	true_width_probe_jump_to_city(self, cx)
}

@(private = "file")
true_width_probe_on_control :: proc(self: ^Probe, id: string, value: Control_Value, cx: ^Probe_Cx) {
	self := container_of(self, True_Width_Probe, "probe")
	switch id {
	case "mode":
		if v, ok := value.(string); ok {
			delete(self.mode, self.allocator)
			self.mode = strings.clone(v, self.allocator)
			true_width_probe_sync_widths(self, cx)
		}
	case "city":
		if v, ok := value.(string); ok {
			delete(self.city, self.allocator)
			self.city = strings.clone(v, self.allocator)
			true_width_probe_jump_to_city(self, cx)
		}
	case "scale":
		if v, ok := value.(f64); ok {
			self.scale_factor = v
			true_width_probe_sync_widths(self, cx)
		}
	}
}
