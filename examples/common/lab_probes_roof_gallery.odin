package mln_examples_common

// Showcase: "Roof gallery" (`fill-extrusion` roofs + `mln:plugins/projections`:
// the style spec's roof shapes on a `200 × 100 m`
// `org.maplibre.mlnrs.plugin.planar` table).
//
// Displays the eleven `fill-extrusion-roof-shape` values, on L-shaped,
// T-shaped, courtyard-holed, circular and square-base footprints too, with
// live roof-height scaling, sun azimuth, opacity, ambient occlusion, camera
// presets, and roof-aware tap inspection.

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:strings"
import mln_engine "mln:engine"
import mln_plugin "mln:plugin_sdk"
import mln_projections "mln:plugins/projections"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

@(private = "file")
BUILDINGS_LAYER :: "gallery-buildings"

// The deepest zoom with tiles of the pavilions. Its tiles are 12.5 m wide,
// and a tile holds a polygon whole that is under two tiles across: every
// pavilion, the widest being 20 m. A deeper tile would hold only a part of
// a pavilion, and the roof over a part isn't the roof over the whole.
@(private = "file")
BUILDINGS_MAX_ZOOM :: u8(4)

// Ambient occlusion's wall and ground intensity while the switch is on.
@(private = "file")
AMBIENT_OCCLUSION_INTENSITY :: f64(0.3)

@(private = "file")
Footprint_Kind :: union #no_nil {
	Footprint_Kind_Rect,
	Footprint_Kind_L_Shape,
	Footprint_Kind_T_Shape,
	Footprint_Kind_Courtyard,
	Footprint_Kind_Circle,
}

@(private = "file")
Footprint_Kind_Rect :: struct {
	w: f64,
	d: f64,
}

@(private = "file")
Footprint_Kind_L_Shape :: struct {
	w:     f64,
	d:     f64,
	arm_w: f64,
	arm_d: f64,
}

@(private = "file")
Footprint_Kind_T_Shape :: struct {
	w:      f64,
	d:      f64,
	stem_w: f64,
	bar_d:  f64,
}

@(private = "file")
Footprint_Kind_Courtyard :: struct {
	w:      f64,
	d:      f64,
	hole_w: f64,
	hole_d: f64,
}

@(private = "file")
Footprint_Kind_Circle :: struct {
	radius: f64,
	sides:  int,
}

// Its strings are constants.
@(private)
Pavilion :: struct {
	name:           string,
	label:          string,
	shape:          string,
	footprint_note: string,
	cx:             f64,
	cy:             f64,
	footprint:      Footprint_Kind,
	wall_height:    f64,
	roof_height:    f64,
	wall_color:     string,
	roof_color:     string,
}

@(private, rodata)
pavilions := [?]Pavilion {
	// Row 1 (North, y = 79): classic pitched & multi-slope roofs
	{
		name = "Gabled Hall",
		label = "Gabled",
		shape = "gabled",
		footprint_note = "17 × 11 m",
		cx = 26.0,
		cy = 79.0,
		footprint = Footprint_Kind_Rect{w = 17.0, d = 11.0},
		wall_height = 7.0,
		roof_height = 5.5,
		wall_color = "#e8e1d3",
		roof_color = "#b85a3a",
	},
	{
		name = "Hipped Wing",
		label = "Hipped (L-plan)",
		shape = "hipped",
		footprint_note = "17 × 14 m L-plan",
		cx = 63.0,
		cy = 79.0,
		footprint = Footprint_Kind_L_Shape{w = 17.0, d = 14.0, arm_w = 8.5, arm_d = 7.5},
		wall_height = 7.0,
		roof_height = 5.0,
		wall_color = "#ebe5d8",
		roof_color = "#52697d",
	},
	{
		name = "Half-Hipped House",
		label = "Half-hipped",
		shape = "half_hipped",
		footprint_note = "17 × 11 m",
		cx = 100.0,
		cy = 79.0,
		footprint = Footprint_Kind_Rect{w = 17.0, d = 11.0},
		wall_height = 7.0,
		roof_height = 5.5,
		wall_color = "#e6d8be",
		roof_color = "#a84f37",
	},
	{
		name = "Gambrel Barn",
		label = "Gambrel",
		shape = "gambrel",
		footprint_note = "17 × 12 m",
		cx = 137.0,
		cy = 79.0,
		footprint = Footprint_Kind_Rect{w = 17.0, d = 12.0},
		wall_height = 7.0,
		roof_height = 6.5,
		wall_color = "#ded6c8",
		roof_color = "#9d3b32",
	},
	{
		name = "Saltbox Cottage",
		label = "Saltbox",
		shape = "saltbox",
		footprint_note = "16 × 12 m",
		cx = 174.0,
		cy = 79.0,
		footprint = Footprint_Kind_Rect{w = 16.0, d = 12.0},
		wall_height = 6.5,
		roof_height = 6.0,
		wall_color = "#e9e4d9",
		roof_color = "#8b5a3c",
	},
	// Row 2 (Middle, y = 50): courtyard mansard, vaulted, tilted & flat roofs
	{
		name = "Courtyard Mansard",
		label = "Mansard",
		shape = "mansard",
		footprint_note = "20 × 14 m courtyard",
		cx = 26.0,
		cy = 50.0,
		footprint = Footprint_Kind_Courtyard{w = 20.0, d = 14.0, hole_w = 8.0, hole_d = 5.5},
		wall_height = 8.0,
		roof_height = 5.0,
		wall_color = "#e6dfd2",
		roof_color = "#4a5a6a",
	},
	{
		name = "Skillion Studio",
		label = "Skillion",
		shape = "skillion",
		footprint_note = "17 × 11 m",
		cx = 63.0,
		cy = 50.0,
		footprint = Footprint_Kind_Rect{w = 17.0, d = 11.0},
		wall_height = 6.5,
		roof_height = 6.0,
		wall_color = "#dcd9d2",
		roof_color = "#475569",
	},
	{
		name = "Barrel Vault",
		label = "Round",
		shape = "round",
		footprint_note = "19 × 11 m",
		cx = 100.0,
		cy = 50.0,
		footprint = Footprint_Kind_Rect{w = 19.0, d = 11.0},
		wall_height = 7.0,
		roof_height = 6.0,
		wall_color = "#e8e0d0",
		roof_color = "#467d70",
	},
	{
		name = "Pyramid Pavilion",
		label = "Pyramidal",
		shape = "pyramidal",
		footprint_note = "13 × 13 m",
		cx = 137.0,
		cy = 50.0,
		footprint = Footprint_Kind_Rect{w = 13.0, d = 13.0},
		wall_height = 7.0,
		roof_height = 7.5,
		wall_color = "#e3d5bd",
		roof_color = "#c27d38",
	},
	{
		name = "Modernist Terrace",
		label = "Flat (T-plan)",
		shape = "flat",
		footprint_note = "17 × 13 m T-plan",
		cx = 174.0,
		cy = 50.0,
		footprint = Footprint_Kind_T_Shape{w = 17.0, d = 13.0, stem_w = 7.5, bar_d = 6.0},
		wall_height = 9.5,
		roof_height = 0.0,
		wall_color = "#e2e0da",
		roof_color = "#8f98a3",
	},
	// Row 3 (South, y = 21): domes, spires & complex footprints
	{
		name = "Rotunda Dome",
		label = "Dome",
		shape = "dome",
		footprint_note = "14 m diameter",
		cx = 26.0,
		cy = 21.0,
		footprint = Footprint_Kind_Circle{radius = 7.0, sides = 24},
		wall_height = 7.5,
		roof_height = 7.5,
		wall_color = "#ece8e0",
		roof_color = "#3e7c71",
	},
	{
		name = "Gabled Wing",
		label = "Gabled (L-plan)",
		shape = "gabled",
		footprint_note = "15 × 13 m L-plan",
		cx = 63.0,
		cy = 21.0,
		footprint = Footprint_Kind_L_Shape{w = 15.0, d = 13.0, arm_w = 7.0, arm_d = 6.5},
		wall_height = 7.0,
		roof_height = 4.5,
		wall_color = "#ede6d8",
		roof_color = "#c89332",
	},
	{
		name = "Conical Tower",
		label = "Pyramidal (round)",
		shape = "pyramidal",
		footprint_note = "11 m diameter",
		cx = 100.0,
		cy = 21.0,
		footprint = Footprint_Kind_Circle{radius = 5.5, sides = 24},
		wall_height = 8.0,
		roof_height = 10.0,
		wall_color = "#ddd6ca",
		roof_color = "#3b4d61",
	},
	{
		name = "T-Plan Villa",
		label = "Hipped (T-plan)",
		shape = "hipped",
		footprint_note = "19 × 14 m T-plan",
		cx = 137.0,
		cy = 21.0,
		footprint = Footprint_Kind_T_Shape{w = 19.0, d = 14.0, stem_w = 8.0, bar_d = 7.0},
		wall_height = 7.0,
		roof_height = 5.5,
		wall_color = "#eadcd0",
		roof_color = "#b4533c",
	},
	{
		name = "Square-Base Dome",
		label = "Dome (square)",
		shape = "dome",
		footprint_note = "13 × 13 m",
		cx = 174.0,
		cy = 21.0,
		footprint = Footprint_Kind_Rect{w = 13.0, d = 13.0},
		wall_height = 7.5,
		roof_height = 6.5,
		wall_color = "#e4d8c5",
		roof_color = "#7c5c43",
	},
}

// A preset's option value and its label. Constants.
@(private = "file")
Camera_Preset_Option :: struct {
	value: string,
	label: string,
}

@(private = "file")
CAMERA_PRESETS :: [3]Camera_Preset_Option{{"iso", "Isometric"}, {"low", "Low angle"}, {"top", "Top down"}}

// Make it with `roof_gallery_probe_default`; free it with
// `roof_gallery_probe_destroy`.
@(private)
Roof_Gallery_Probe :: struct {
	probe:             Probe,
	roof_scale:        f64,
	sun_azimuth:       f64,
	sun_polar:         f64,
	shadow_intensity:  f64,
	opacity:           f64,
	ambient_occlusion: bool,
	view:              string, // Owned.
	planar:            mln_projections.Planar_Plugin, // Owned.
	allocator:         runtime.Allocator,
}

@(private)
roof_gallery_probe_destroy :: proc(self: ^Roof_Gallery_Probe) {
	delete(self.view, self.allocator)
	mln_projections.planar_plugin_destroy(&self.planar)
	self^ = {}
}

// Returns memory from `allocator`; free it with `roof_gallery_probe_destroy`.
@(private, require_results)
roof_gallery_probe_default :: proc(allocator := context.allocator) -> Roof_Gallery_Probe {
	return {
		probe = {vtable = &roof_gallery_probe_vtable},
		roof_scale = 1.0,
		sun_azimuth = 215.0,
		sun_polar = 52.0,
		shadow_intensity = 0.75,
		opacity = 1.0,
		ambient_occlusion = true,
		view = strings.clone("iso", allocator),
		planar = mln_projections.planar_plugin_make(PLANAR_WIDTH_METERS, PLANAR_HEIGHT_METERS, allocator),
		allocator = allocator,
	}
}

@(private = "file", require_results)
roof_gallery_probe_meter_to_lnglat :: proc(self: ^Roof_Gallery_Probe, x, y: f64) -> [2]f64 {
	ll := mln_projections.planar_plugin_inverse(&self.planar, {x = x, y = y}) or_else {}
	return {ll.longitude, ll.latitude}
}

// Returns memory from `allocator`; free it with `delete`.
@(private = "file", require_results)
roof_gallery_probe_ring_lnglat :: proc(
	self: ^Roof_Gallery_Probe,
	pts: [][2]f64,
	allocator := context.allocator,
) -> [dynamic][2]f64 {
	ring := make([dynamic][2]f64, 0, len(pts) + 1, allocator)
	for p in pts {
		append(&ring, roof_gallery_probe_meter_to_lnglat(self, p.x, p.y))
	}
	if len(ring) > 0 {
		append(&ring, ring[0])
	}
	return ring
}

// The rings of the pavilion's polygon, and its least y in meters. The list and
// each ring are from `allocator`, and the caller's to delete.
@(private = "file", require_results)
roof_gallery_probe_pavilion_rings :: proc(
	self: ^Roof_Gallery_Probe,
	p: ^Pavilion,
	allocator := context.allocator,
) -> (
	rings: [dynamic][dynamic][2]f64,
	min_y: f64,
) {
	rings = make([dynamic][dynamic][2]f64, allocator)
	cx, cy := p.cx, p.cy
	switch footprint in p.footprint {
	case Footprint_Kind_Rect:
		hw, hd := footprint.w * 0.5, footprint.d * 0.5
		outer := [?][2]f64{{cx - hw, cy - hd}, {cx + hw, cy - hd}, {cx + hw, cy + hd}, {cx - hw, cy + hd}}
		append(&rings, roof_gallery_probe_ring_lnglat(self, outer[:], allocator))
		min_y = cy - hd
	case Footprint_Kind_L_Shape:
		x0, x1 := cx - footprint.w * 0.5, cx + footprint.w * 0.5
		y0, y1 := cy - footprint.d * 0.5, cy + footprint.d * 0.5
		outer := [?][2]f64 {
			{x0, y0},
			{x1, y0},
			{x1, y0 + footprint.arm_d},
			{x0 + footprint.arm_w, y0 + footprint.arm_d},
			{x0 + footprint.arm_w, y1},
			{x0, y1},
		}
		append(&rings, roof_gallery_probe_ring_lnglat(self, outer[:], allocator))
		min_y = y0
	case Footprint_Kind_T_Shape:
		x0, x1 := cx - footprint.w * 0.5, cx + footprint.w * 0.5
		y0, y1 := cy - footprint.d * 0.5, cy + footprint.d * 0.5
		sx0, sx1 := cx - footprint.stem_w * 0.5, cx + footprint.stem_w * 0.5
		y_bar := y1 - footprint.bar_d
		outer := [?][2]f64 {
			{sx0, y0},
			{sx1, y0},
			{sx1, y_bar},
			{x1, y_bar},
			{x1, y1},
			{x0, y1},
			{x0, y_bar},
			{sx0, y_bar},
		}
		append(&rings, roof_gallery_probe_ring_lnglat(self, outer[:], allocator))
		min_y = y0
	case Footprint_Kind_Courtyard:
		hw, hd := footprint.w * 0.5, footprint.d * 0.5
		ihw, ihd := footprint.hole_w * 0.5, footprint.hole_d * 0.5
		outer := [?][2]f64{{cx - hw, cy - hd}, {cx + hw, cy - hd}, {cx + hw, cy + hd}, {cx - hw, cy + hd}}
		hole := [?][2]f64{{cx - ihw, cy - ihd}, {cx - ihw, cy + ihd}, {cx + ihw, cy + ihd}, {cx + ihw, cy - ihd}}
		append(
			&rings,
			roof_gallery_probe_ring_lnglat(self, outer[:], allocator),
			roof_gallery_probe_ring_lnglat(self, hole[:], allocator),
		)
		min_y = cy - hd
	case Footprint_Kind_Circle:
		pts := make([dynamic][2]f64, 0, footprint.sides, context.temp_allocator)
		for i in 0 ..< footprint.sides {
			a := math.TAU * f64(i) / f64(footprint.sides)
			sin_, cos_ := support.sin_cos(a)
			append(&pts, [2]f64{cx + footprint.radius * cos_, cy + footprint.radius * sin_})
		}
		append(&rings, roof_gallery_probe_ring_lnglat(self, pts[:], allocator))
		min_y = cy - footprint.radius
	}
	return rings, min_y
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
roof_gallery_probe_roof_height_expr :: proc(
	self: ^Roof_Gallery_Probe,
	allocator := context.allocator,
) -> serde_json.Value {
	array :: serde_json.json_array
	context.allocator = allocator
	return array("*", array("get", "roof_height"), self.roof_scale)
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
roof_gallery_probe_total_height_expr :: proc(
	self: ^Roof_Gallery_Probe,
	allocator := context.allocator,
) -> serde_json.Value {
	array :: serde_json.json_array
	context.allocator = allocator
	return array("+", array("get", "wall_height"), array("*", array("get", "roof_height"), self.roof_scale))
}

@(private = "file", require_results)
roof_gallery_probe_ambient_occlusion_intensity :: proc(self: ^Roof_Gallery_Probe) -> f64 {
	return AMBIENT_OCCLUSION_INTENSITY if self.ambient_occlusion else 0.0
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
roof_gallery_probe_light_json :: proc(self: ^Roof_Gallery_Probe, allocator := context.allocator) -> serde_json.Value {
	context.allocator = allocator
	return serde_json.json_object(
		{"anchor", "map"},
		{"color", "#fff8ee"},
		{"intensity", 0.48},
		{"position", serde_json.json_array(1.5, self.sun_azimuth, self.sun_polar)},
		{"shadow-intensity", self.shadow_intensity},
	)
}

// An array of `[longitude, latitude]` arrays. Returns memory from `allocator`;
// free it with `serde_json.value_destroy`.
@(private = "file", require_results)
positions_json :: proc(positions: [][2]f64, allocator := context.allocator) -> serde_json.Value {
	array := make(serde_json.Array, 0, len(positions), allocator)
	for p in positions {
		append(&array, serde_json.json_array(p.x, p.y, allocator = allocator))
	}
	return array
}

// The GeoJSON feature of a grid line. Returns memory from `allocator`; free it
// with `serde_json.value_destroy`.
@(private = "file", require_results)
line_feature_json :: proc(line: [][2]f64, allocator := context.allocator) -> serde_json.Value {
	object :: serde_json.json_object
	context.allocator = allocator
	return object(
		{"type", "Feature"},
		{"geometry", object({"type", "LineString"}, {"coordinates", positions_json(line)})},
		{"properties", object()},
	)
}

// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
roof_gallery_probe_build_style_json :: proc(self: ^Roof_Gallery_Probe, allocator := context.allocator) -> string {
	object :: serde_json.json_object
	array :: serde_json.json_array
	context.allocator = context.temp_allocator // the tree that `to_string` writes

	building_features := make(serde_json.Array, 0, len(pavilions))
	label_features := make(serde_json.Array, 0, len(pavilions))

	for &p in pavilions {
		rings, min_y := roof_gallery_probe_pavilion_rings(self, &p)
		coordinates := make(serde_json.Array, 0, len(rings))
		for ring in rings {
			append(&coordinates, positions_json(ring[:]))
		}
		append(
			&building_features,
			object(
				{"type", "Feature"},
				{"geometry", object({"type", "Polygon"}, {"coordinates", coordinates})},
				{
					"properties",
					object(
						{"name", p.name},
						{"shape", p.shape},
						{"footprint", p.footprint_note},
						{"wall_height", p.wall_height},
						{"roof_height", p.roof_height},
						{"wall_color", p.wall_color},
						{"roof_color", p.roof_color},
					),
				},
			),
		)
		label := roof_gallery_probe_meter_to_lnglat(self, p.cx, min_y - 2.6)
		append(
			&label_features,
			object(
				{"type", "Feature"},
				{"geometry", object({"type", "Point"}, {"coordinates", array(label.x, label.y)})},
				{"properties", object({"label", p.label})},
			),
		)
	}

	minor_grid := make(serde_json.Array)
	major_grid := make(serde_json.Array)
	for x := 0; x <= 200; x += 10 {
		line := [2][2]f64 {
			roof_gallery_probe_meter_to_lnglat(self, f64(x), 0.0),
			roof_gallery_probe_meter_to_lnglat(self, f64(x), 100.0),
		}
		append(&major_grid if x % 20 == 0 else &minor_grid, line_feature_json(line[:]))
	}
	for y := 0; y <= 100; y += 10 {
		line := [2][2]f64 {
			roof_gallery_probe_meter_to_lnglat(self, 0.0, f64(y)),
			roof_gallery_probe_meter_to_lnglat(self, 200.0, f64(y)),
		}
		append(&major_grid if y % 20 == 0 else &minor_grid, line_feature_json(line[:]))
	}

	plinth := roof_gallery_probe_ring_lnglat(self, {{6.0, 6.0}, {194.0, 6.0}, {194.0, 94.0}, {6.0, 94.0}})

	sources := object(
		{
			"plinth",
			object(
				{"type", "geojson"},
				{
					"data",
					object(
						{"type", "Feature"},
						{"geometry", object({"type", "Polygon"}, {"coordinates", array(positions_json(plinth[:]))})},
						{"properties", object()},
					),
				},
			),
		},
		{
			"grid-minor",
			object({"type", "geojson"}, {"data", object({"type", "FeatureCollection"}, {"features", minor_grid})}),
		},
		{
			"grid-major",
			object({"type", "geojson"}, {"data", object({"type", "FeatureCollection"}, {"features", major_grid})}),
		},
		{
			"buildings",
			object(
				{"type", "geojson"},
				{"maxzoom", u64(BUILDINGS_MAX_ZOOM)},
				{"data", object({"type", "FeatureCollection"}, {"features", building_features})},
			),
		},
		{
			"labels",
			object({"type", "geojson"}, {"data", object({"type", "FeatureCollection"}, {"features", label_features})}),
		},
	)
	layers := array(
		object({"id", "bg"}, {"type", "background"}, {"paint", object({"background-color", "#f4f1ea"})}),
		object(
			{"id", "plinth-fill"},
			{"type", "fill"},
			{"source", "plinth"},
			{"paint", object({"fill-color", "#ece7dc"})},
		),
		object(
			{"id", "grid-minor"},
			{"type", "line"},
			{"source", "grid-minor"},
			{"paint", object({"line-color", "#e3ddd0"}, {"line-width", 0.75})},
		),
		object(
			{"id", "grid-major"},
			{"type", "line"},
			{"source", "grid-major"},
			{"paint", object({"line-color", "#d5ccb9"}, {"line-width", 1.1})},
		),
		object(
			{"id", "plinth-border"},
			{"type", "line"},
			{"source", "plinth"},
			{"paint", object({"line-color", "#b4a894"}, {"line-width", 2.0})},
		),
		object(
			{"id", "pavilion-labels"},
			{"type", "symbol"},
			{"source", "labels"},
			{
				"layout",
				object(
					{"text-field", array("get", "label")},
					{"text-font", array("Noto Sans Regular")},
					{"text-size", 10.5},
					{"text-pitch-alignment", "map"},
					{"text-rotation-alignment", "map"},
					{"text-allow-overlap", true},
				),
			},
			{"paint", object({"text-color", "#443c32"}, {"text-halo-color", "#ece7dc"}, {"text-halo-width", 1.3})},
		),
		object(
			{"id", BUILDINGS_LAYER},
			{"type", "fill-extrusion"},
			{"source", "buildings"},
			{"layout", object({"fill-extrusion-roof-shape", array("get", "shape")})},
			{
				"paint",
				object(
					{"fill-extrusion-height", roof_gallery_probe_total_height_expr(self)},
					{"fill-extrusion-roof-height", roof_gallery_probe_roof_height_expr(self)},
					{"fill-extrusion-color", array("get", "wall_color")},
					{"fill-extrusion-roof-color", array("get", "roof_color")},
					{"fill-extrusion-opacity", self.opacity},
					{
						"fill-extrusion-ambient-occlusion-wall-intensity",
						roof_gallery_probe_ambient_occlusion_intensity(self),
					},
					{"fill-extrusion-ambient-occlusion-wall-radius", 4.0},
					{
						"fill-extrusion-ambient-occlusion-ground-intensity",
						roof_gallery_probe_ambient_occlusion_intensity(self),
					},
					{"fill-extrusion-ambient-occlusion-ground-radius", 2.5},
				),
			},
		),
	)

	style := object(
		{"version", u64(8)},
		{"name", "Roof gallery · 200 × 100 m"},
		{"glyphs", "https://tiles.openfreemap.org/fonts/{fontstack}/{range}.pbf"},
		{"projection", object({"type", mln_projections.PLANAR_NAME})},
		{"light", roof_gallery_probe_light_json(self)},
		{"sources", sources},
		{"layers", layers},
	)
	return serde_json.to_string(style, allocator)
}

@(private = "file")
roof_gallery_probe_apply_camera :: proc(
	self: ^Roof_Gallery_Probe,
	cx: ^Probe_Cx,
	mode: mln_engine.Camera_Update_Mode,
) {
	cx_m, cy_m, zoom, bearing, pitch: f64
	switch self.view {
	case "low":
		cx_m, cy_m, zoom, bearing, pitch = PLANAR_WIDTH_METERS * 0.38, PLANAR_HEIGHT_METERS * 0.44, 0.92, -16.0, 65.0
	case "top":
		cx_m, cy_m, zoom, bearing, pitch = PLANAR_WIDTH_METERS * 0.30, PLANAR_HEIGHT_METERS * 0.50, 0.78, 0.0, 0.0
	case:
		cx_m, cy_m, zoom, bearing, pitch = PLANAR_WIDTH_METERS * 0.34, PLANAR_HEIGHT_METERS * 0.50, 0.72, -15.0, 48.0
	}
	center := roof_gallery_probe_meter_to_lnglat(self, cx_m, cy_m)
	lat_lng, err := mln_style.lat_lng_make(center[1], center[0])
	if err != nil {
		return
	}
	probe_cx_camera(cx, {mode = mode, camera = {center = lat_lng, zoom = zoom, bearing = bearing, pitch = pitch}})
}

@(private = "file", rodata)
roof_gallery_probe_vtable := Probe_VTable {
	meta = roof_gallery_probe_meta,
	controls = roof_gallery_probe_controls,
	activate = roof_gallery_probe_activate,
	on_control = roof_gallery_probe_on_control,
	on_tap = roof_gallery_probe_on_tap,
	on_query_result = roof_gallery_probe_on_query_result,
	deactivate = roof_gallery_probe_deactivate,
	destroy = proc(self: ^Probe) {
		self := container_of(self, Roof_Gallery_Probe, "probe")
		allocator := self.allocator
		roof_gallery_probe_destroy(self)
		free(self, allocator)
	},
}

@(private = "file")
roof_gallery_probe_meta :: proc(self: ^Probe) -> Probe_Meta {
	return {
		id = "roof-gallery",
		title = "Roof gallery",
		icon = "building-2",
		description = "The style spec's roof shapes on a 200 × 100 m flat meter grid.",
		needs_tap = true,
		owns_style = true,
	}
}

@(private = "file")
roof_gallery_probe_controls :: proc(self: ^Probe, _: ^Host_State, allocator: runtime.Allocator) -> []Control {
	self := container_of(self, Roof_Gallery_Probe, "probe")
	percent :: proc(x: f64) -> string {
		return fmt.tprintf("%d%%", support.saturating_cast(i32, math.round(x * 100.0)))
	}
	scale_display := "Flat" if self.roof_scale <= 0.01 else fmt.tprintf("%s×", fixed_text(self.roof_scale, 1))
	shadow_display := "Off" if self.shadow_intensity <= 0.005 else percent(self.shadow_intensity)
	opacity_display := percent(self.opacity)
	views := make([dynamic]Segment_Option, 0, len(CAMERA_PRESETS), allocator)
	for preset in CAMERA_PRESETS {
		append(&views, segment_option_make(preset.value, preset.label, allocator))
	}

	controls := make([dynamic]Control, 0, 8, allocator)
	append(
		&controls,
		control_segmented_compact("view", "Camera", self.view, views[:], allocator),
		control_slider_display("roof_scale", "Roof height", self.roof_scale, 0.0, 2.0, 0.1, scale_display, allocator),
		control_slider_display(
			"shadow_intensity",
			"Shadows",
			self.shadow_intensity,
			0.0,
			1.0,
			0.05,
			shadow_display,
			allocator,
		),
		control_slider("sun_azimuth", "Sun angle", self.sun_azimuth, 0.0, 360.0, 5.0, "°", allocator),
		control_slider("sun_polar", "Sun tilt", self.sun_polar, 10.0, 80.0, 5.0, "°", allocator),
		control_slider_display("opacity", "Opacity", self.opacity, 0.3, 1.0, 0.05, opacity_display, allocator),
		control_switch("ambient_occlusion", "Ambient occlusion", self.ambient_occlusion, allocator),
		control_stat("hint", "200 × 100 m grid · Drag to orbit · Tap any roof to inspect", allocator),
	)
	return controls[:]
}

@(private = "file")
roof_gallery_probe_activate :: proc(self: ^Probe, cx: ^Probe_Cx) {
	self := container_of(self, Roof_Gallery_Probe, "probe")
	probe_cx_emit(cx, Lab_Effect_Set_Projection{nil})
	probe_cx_emit(
		cx,
		Lab_Effect_Load_Style_Json {
			json = roof_gallery_probe_build_style_json(self, cx.effects.allocator),
			dark = false,
		},
	)
	roof_gallery_probe_apply_camera(self, cx, .Jump)
}

@(private = "file")
roof_gallery_probe_on_control :: proc(self: ^Probe, id: string, value: Control_Value, cx: ^Probe_Cx) {
	self := container_of(self, Roof_Gallery_Probe, "probe")
	temp := context.temp_allocator
	text :: serde_json.to_string
	switch id {
	case "view":
		if v, ok := value.(string); ok {
			delete(self.view, self.allocator)
			self.view = strings.clone(v, self.allocator)
			roof_gallery_probe_apply_camera(self, cx, .Ease)
		}
	case "roof_scale":
		if v, ok := value.(f64); ok {
			self.roof_scale = support.clamp_nan(v, 0.0, 2.0)
			probe_cx_set_layer_property(
				cx,
				BUILDINGS_LAYER,
				"fill-extrusion-roof-height",
				text(roof_gallery_probe_roof_height_expr(self, temp), temp),
			)
			probe_cx_set_layer_property(
				cx,
				BUILDINGS_LAYER,
				"fill-extrusion-height",
				text(roof_gallery_probe_total_height_expr(self, temp), temp),
			)
		}
	case "shadow_intensity":
		if v, ok := value.(f64); ok {
			self.shadow_intensity = support.clamp_nan(v, 0.0, 1.0)
			probe_cx_set_root_property(cx, "light", text(roof_gallery_probe_light_json(self, temp), temp))
		}
	case "sun_azimuth":
		if v, ok := value.(f64); ok {
			self.sun_azimuth = support.rem_euclid(v, 360.0)
			probe_cx_set_root_property(cx, "light", text(roof_gallery_probe_light_json(self, temp), temp))
		}
	case "sun_polar":
		if v, ok := value.(f64); ok {
			self.sun_polar = support.clamp_nan(v, 10.0, 80.0)
			probe_cx_set_root_property(cx, "light", text(roof_gallery_probe_light_json(self, temp), temp))
		}
	case "opacity":
		if v, ok := value.(f64); ok {
			self.opacity = support.clamp_nan(v, 0.3, 1.0)
			probe_cx_set_layer_property(cx, BUILDINGS_LAYER, "fill-extrusion-opacity", fixed_text(self.opacity, 2))
		}
	case "ambient_occlusion":
		if on, ok := value.(bool); ok {
			self.ambient_occlusion = on
			b := strings.builder_make(temp)
			support.write_rust_display_f64(&b, roof_gallery_probe_ambient_occlusion_intensity(self))
			intensity := strings.to_string(b)
			probe_cx_set_layer_property(
				cx,
				BUILDINGS_LAYER,
				"fill-extrusion-ambient-occlusion-wall-intensity",
				intensity,
			)
			probe_cx_set_layer_property(
				cx,
				BUILDINGS_LAYER,
				"fill-extrusion-ambient-occlusion-ground-intensity",
				intensity,
			)
		}
	}
}

@(private = "file")
roof_gallery_probe_on_tap :: proc(self: ^Probe, tap: Tap_Event, cx: ^Probe_Cx) {
	allocator := cx.effects.allocator
	layers := make([dynamic]string, 0, 1, allocator)
	append(&layers, strings.clone(BUILDINGS_LAYER, allocator))
	probe_cx_emit(cx, Lab_Effect_Query_Rendered_Features{screen = tap.screen, layers = layers})
}

@(private = "file")
roof_gallery_probe_on_query_result :: proc(self: ^Probe, tap: Tap_Event, hits: []Query_Hit, cx: ^Probe_Cx) {
	self := container_of(self, Roof_Gallery_Probe, "probe")
	allocator := self.allocator
	hit: ^Query_Hit
	for &h in hits {
		if h.layer == BUILDINGS_LAYER {
			hit = &h
			break
		}
	}
	if hit == nil {
		probe_cx_set_popup(cx, nil)
		return
	}
	title := query_hit_prop(hit, "name") or_else "Pavilion"
	shape := query_hit_prop(hit, "shape") or_else "flat"
	footprint := query_hit_prop(hit, "footprint") or_else "—"
	wall_h := support.parse_f64(query_hit_prop(hit, "wall_height") or_else "") or_else 0.0
	base_roof_h := support.parse_f64(query_hit_prop(hit, "roof_height") or_else "") or_else 0.0
	roof_h := base_roof_h * self.roof_scale
	total_h := wall_h + roof_h

	rows := make([dynamic]Map_Popup_Row, 0, 4, allocator)
	append(
		&rows,
		Map_Popup_Row{strings.clone("Footprint", allocator), strings.clone(footprint, allocator)},
		Map_Popup_Row {
			strings.clone("Total height", allocator),
			fmt.aprintf("%s m", fixed_text(total_h, 1), allocator = allocator),
		},
		Map_Popup_Row {
			strings.clone("Roof height", allocator),
			fmt.aprintf("%s m", fixed_text(roof_h, 1), allocator = allocator),
		},
	)
	if pos, has_pos := tap.lng_lat.?; has_pos {
		location := mln_plugin.Lat_Lng {
			latitude  = pos.lat,
			longitude = pos.lon,
		}
		if pt, on_plane := mln_projections.planar_plugin_forward(&self.planar, location); on_plane {
			append(
				&rows,
				Map_Popup_Row {
					strings.clone("Planar pos", allocator),
					fmt.aprintf("x = %s m, y = %s m", fixed_text(pt.x, 1), fixed_text(pt.y, 1), allocator = allocator),
				},
			)
		}
	}
	probe_cx_set_popup(
		cx,
		Map_Popup {
			screen_x = tap.screen.x,
			screen_y = tap.screen.y,
			title = strings.clone(title, allocator),
			subtitle = fmt.aprintf("%s roof", shape, allocator = allocator),
			rows = rows,
			allocator = allocator,
		},
	)
}

@(private = "file")
roof_gallery_probe_deactivate :: proc(self: ^Probe, cx: ^Probe_Cx) {
	// Return to Amsterdam so closing the non-geographic planar showcase
	// doesn't leave the map stranded at (0°, 0°) in the Atlantic.
	center, err := mln_style.lat_lng_make(52.37, 4.89)
	if err != nil {
		return
	}
	probe_cx_camera(cx, {mode = .Jump, camera = {center = center, zoom = 13.0, bearing = 0.0, pitch = 0.0}})
}
