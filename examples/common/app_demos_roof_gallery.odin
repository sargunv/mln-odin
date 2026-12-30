package mln_examples_common

// Showcase: "Roof gallery" (`fill-extrusion` roofs + `mln:plugins/projections`:
// all 17 `fill-extrusion-roof-shape` values organized by architectural family
// on a `200 × 140 m` `org.maplibre.mlnrs.plugin.planar` table).
//
// Switches every pavilion live across Standard, L-plan, T-plan, and Courtyard
// footprints, exercises `fill-extrusion-roof-orientation`,
// `fill-extrusion-roof-direction`, and omitted-height default pitch vs custom
// `fill-extrusion-roof-height`, and supports roof-aware tap inspection.

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import mln_engine "mln:engine"
import mln_projections "mln:plugins/projections"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

@(private)
BUILDINGS_LAYER :: "gallery-buildings"
@(private)
ROOF_ORIENTATION_PROP :: "org.maplibre.mlnrs:fill-extrusion-roof-orientation"

// The deepest zoom with tiles of the pavilions. Its tiles are 12.5 m wide
// (`max(200, 140) / 16`), and a tile holds a polygon whole that is under two
// tiles across: every pavilion, the widest being 16 m. A deeper tile would
// hold only a part of a pavilion, and the roof over a part isn't the roof
// over the whole.
@(private = "file")
BUILDINGS_MAX_ZOOM :: u8(4)

// Wall height (in meters) used when an explicit custom roof height is active,
// and for the flat reference pavilion.
@(private = "file")
BASE_WALL_HEIGHT :: f64(7.0)

@(private = "file")
Footprint_Set :: enum {
	Standard,
	L_Plan,
	T_Plan,
	Courtyard,
}

@(private = "file", rodata)
footprint_sets := [Footprint_Set]Ui_Option(Footprint_Set) {
	.Standard  = {.Standard, "standard", "Standard"},
	.L_Plan    = {.L_Plan, "l_plan", "L-plan"},
	.T_Plan    = {.T_Plan, "t_plan", "T-plan"},
	.Courtyard = {.Courtyard, "courtyard", "Courtyard"},
}

@(private = "file")
Orientation_Mode :: enum {
	Along,
	Across,
	Bearing,
}

@(private = "file")
Family :: enum {
	Pitched,
	Hipped,
	Mansard_Saltbox,
	Radial,
}

// The y in meters of each family's row.
@(private = "file", rodata)
family_row_y := [Family]f64 {
	.Pitched         = 117.0,
	.Hipped          = 86.0,
	.Mansard_Saltbox = 55.0,
	.Radial          = 24.0,
}

@(private = "file", rodata)
family_titles := [Family]string {
	.Pitched         = "PITCHED & VAULTED",
	.Hipped          = "HIPPED",
	.Mansard_Saltbox = "MANSARD & SALTBOX",
	.Radial          = "RADIAL & DOMED",
}

// Its strings are constants.
@(private = "file")
Specimen :: struct {
	label:                string,
	shape:                string,
	family:               Family,
	cx:                   f64,
	// Total building height in meters used in default-pitch mode so every
	// roof clears its walls at its spec pitch without clamping.
	default_total_height: f64,
	roof_color:           string,
}

@(private = "file", require_results)
needs_side_bearing :: proc(shape: string) -> bool {
	return shape == "side_hipped" || shape == "side_half_hipped"
}

@(private = "file")
WALL_COLOR :: "#e9e3d7"

@(private, rodata)
specimens := [17]Specimen {
	// Row 1 (North): Pitched & vaulted
	{"Flat", "flat", .Pitched, 46.0, BASE_WALL_HEIGHT, "#8f98a3"},
	{"Skillion", "skillion", .Pitched, 79.5, 10.0, "#b85a3a"},
	{"Gabled", "gabled", .Pitched, 113.0, 10.0, "#b85a3a"},
	{"Gambrel", "gambrel", .Pitched, 146.5, 12.0, "#b85a3a"},
	{"Round", "round", .Pitched, 180.0, 10.0, "#b85a3a"},
	// Row 2: Hipped
	{"Hipped", "hipped", .Hipped, 52.0, 10.0, "#4f6d84"},
	{"Half-hipped", "half_hipped", .Hipped, 93.0, 10.0, "#4f6d84"},
	{"Side-hipped", "side_hipped", .Hipped, 134.0, 10.0, "#4f6d84"},
	{"Side half-hipped", "side_half_hipped", .Hipped, 175.0, 10.0, "#4f6d84"},
	// Row 3: Mansard & saltbox
	{"Mansard", "mansard", .Mansard_Saltbox, 52.0, 12.0, "#8a5a3c"},
	{"Saltbox", "saltbox", .Mansard_Saltbox, 93.0, 10.0, "#8a5a3c"},
	{"Double saltbox", "double_saltbox", .Mansard_Saltbox, 134.0, 10.0, "#8a5a3c"},
	{"Quadruple saltbox", "quadruple_saltbox", .Mansard_Saltbox, 175.0, 10.0, "#8a5a3c"},
	// Row 4 (South): Radial & domed
	{"Pyramidal", "pyramidal", .Radial, 52.0, 10.5, "#3e7c71"},
	{"Cone", "cone", .Radial, 93.0, 10.5, "#3e7c71"},
	{"Dome", "dome", .Radial, 134.0, 12.5, "#3e7c71"},
	{"Onion", "onion", .Radial, 175.0, 16.5, "#3e7c71"},
}

@(private)
Roof_Gallery :: struct {
	demo:              Demo,
	footprint:         Footprint_Set,
	orientation:       Orientation_Mode,
	bearing:           f64,
	use_default_pitch: bool,
	roof_height:       f64,
	view:              string, // A constant.
	planar:            mln_projections.Planar_Plugin, // Owned.
}

@(private)
roof_gallery_destroy :: proc(self: ^Roof_Gallery) {
	mln_projections.planar_plugin_destroy(&self.planar)
	self^ = {}
}

// Returns memory from `allocator`; free it with `roof_gallery_destroy`.
@(private, require_results)
roof_gallery_make :: proc(allocator := context.allocator) -> Roof_Gallery {
	return {
		footprint = .Standard,
		orientation = .Along,
		bearing = 90.0,
		use_default_pitch = true,
		roof_height = 5.0,
		view = "iso",
		planar = mln_projections.planar_plugin_make(PLANAR_WIDTH_METERS, PLANAR_HEIGHT_METERS, allocator),
	}
}

@(private)
ROOF_GALLERY_INFO :: Demo_Info {
	id          = "roof-gallery",
	title       = "Roof gallery",
	icon        = "building-2",
	description = "All 17 roof shapes across simple and complex building footprints.",
	base        = Base_Standalone{},
}

@(private, require_results)
roof_gallery_create :: proc(allocator: runtime.Allocator) -> ^Demo {
	return demo_create(roof_gallery_make(allocator), &roof_gallery_vtable, allocator)
}

@(private = "file", require_results)
roof_gallery_meter_to_lnglat :: proc(self: ^Roof_Gallery, x, y: f64) -> [2]f64 {
	ll := mln_projections.planar_plugin_inverse(&self.planar, {x = x, y = y}) or_else {}
	return {ll.longitude, ll.latitude}
}

// Returns memory from `allocator`; free it with `delete`.
@(private = "file", require_results)
roof_gallery_ring_lnglat :: proc(
	self: ^Roof_Gallery,
	pts: [][2]f64,
	allocator := context.allocator,
) -> [dynamic][2]f64 {
	ring := make([dynamic][2]f64, 0, len(pts) + 1, allocator)
	for p in pts {
		append(&ring, roof_gallery_meter_to_lnglat(self, p.x, p.y))
	}
	if len(ring) > 0 {
		append(&ring, ring[0])
	}
	return ring
}

// The rings of the specimen's polygon on the footprint `set`, and what the
// footprint is, a constant. The list and each ring are from `allocator`, and the
// caller's to delete.
@(private = "file", require_results)
roof_gallery_specimen_rings :: proc(
	self: ^Roof_Gallery,
	s: ^Specimen,
	set: Footprint_Set,
	allocator := context.allocator,
) -> (
	rings: [dynamic][dynamic][2]f64,
	description: string,
) {
	rings = make([dynamic][dynamic][2]f64, allocator)
	cx, cy := s.cx, family_row_y[s.family]
	switch set {
	case .Standard:
		if s.family == .Radial {
			// 12-gon so flat-faceted `pyramidal` contrasts clearly against
			// smooth-shaded `cone`, `dome`, and overhanging `onion`.
			SIDES :: 12
			radius := 6.0
			pts: [SIDES][2]f64
			for &p, i in pts {
				a := math.TAU * f64(i) / f64(SIDES) + math.PI / f64(SIDES)
				sin, cos := support.sin_cos(a)
				p = {cx + radius * cos, cy + radius * sin}
			}
			append(&rings, roof_gallery_ring_lnglat(self, pts[:], allocator))
			return rings, "12-gon · 12 m"
		}
		hw, hd := 7.5, 5.0
		outer := [?][2]f64{{cx - hw, cy - hd}, {cx + hw, cy - hd}, {cx + hw, cy + hd}, {cx - hw, cy + hd}}
		append(&rings, roof_gallery_ring_lnglat(self, outer[:], allocator))
		return rings, "Rectangle · 15 × 10 m"
	case .L_Plan:
		w, d, arm_w, arm_d := 15.5, 13.0, 7.5, 6.5
		x0, x1 := cx - w * 0.5, cx + w * 0.5
		y0, y1 := cy - d * 0.5, cy + d * 0.5
		outer := [?][2]f64{{x0, y0}, {x1, y0}, {x1, y0 + arm_d}, {x0 + arm_w, y0 + arm_d}, {x0 + arm_w, y1}, {x0, y1}}
		append(&rings, roof_gallery_ring_lnglat(self, outer[:], allocator))
		return rings, "L-plan · 15.5 × 13 m"
	case .T_Plan:
		w, d, stem_w, bar_d := 16.0, 13.0, 7.0, 6.0
		x0, x1 := cx - w * 0.5, cx + w * 0.5
		y0, y1 := cy - d * 0.5, cy + d * 0.5
		sx0, sx1 := cx - stem_w * 0.5, cx + stem_w * 0.5
		y_bar := y1 - bar_d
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
		append(&rings, roof_gallery_ring_lnglat(self, outer[:], allocator))
		return rings, "T-plan · 16 × 13 m"
	case .Courtyard:
		hw, hd := 8.0, 6.5
		ihw, ihd := 3.5, 2.75
		outer := [?][2]f64{{cx - hw, cy - hd}, {cx + hw, cy - hd}, {cx + hw, cy + hd}, {cx - hw, cy + hd}}
		hole := [?][2]f64{{cx - ihw, cy - ihd}, {cx - ihw, cy + ihd}, {cx + ihw, cy + ihd}, {cx + ihw, cy - ihd}}
		append(
			&rings,
			roof_gallery_ring_lnglat(self, outer[:], allocator),
			roof_gallery_ring_lnglat(self, hole[:], allocator),
		)
		return rings, "Courtyard · 16 × 13 m"
	}
	return
}

// The values below that are arrays are from `allocator`; free them with
// `serde_json.value_destroy`. Their strings are constants.

@(private = "file", require_results)
roof_gallery_footprint_filter :: proc(self: ^Roof_Gallery, allocator := context.allocator) -> serde_json.Value {
	array :: serde_json.json_array
	context.allocator = allocator
	return array("==", array("get", "footprint"), footprint_sets[self.footprint].key)
}

@(private = "file", require_results)
roof_gallery_roof_orientation_json :: proc(self: ^Roof_Gallery) -> serde_json.Value {
	return "across" if self.orientation == .Across else "along"
}

@(private = "file", require_results)
roof_gallery_roof_direction_json :: proc(self: ^Roof_Gallery, allocator := context.allocator) -> serde_json.Value {
	switch self.orientation {
	// `side_hipped` and `side_half_hipped` need a bearing to pick a hip
	// end; all other shapes omit the property so `orientation` applies.
	case .Along:
		return serde_json.json_array("get", "side_dir_along", allocator = allocator)
	case .Across:
		return serde_json.json_array("get", "side_dir_across", allocator = allocator)
	case .Bearing:
		return self.bearing
	}
	return {}
}

@(private = "file", require_results)
roof_gallery_total_height_json :: proc(self: ^Roof_Gallery, allocator := context.allocator) -> serde_json.Value {
	if self.use_default_pitch {
		return serde_json.json_array("get", "default_height", allocator = allocator)
	}
	return BASE_WALL_HEIGHT + self.roof_height
}

@(private = "file", require_results)
roof_gallery_roof_height_json :: proc(self: ^Roof_Gallery) -> serde_json.Value {
	if self.use_default_pitch {
		return nil
	}
	return self.roof_height
}

// Sets `property` of the pavilions' layer to `value`.
@(private = "file")
set_buildings_property :: proc(cx: ^Scene, property: string, value: serde_json.Value) {
	scene_set_layer_property(cx, BUILDINGS_LAYER, property, serde_json.to_string(value, context.temp_allocator))
}

@(private = "file")
roof_gallery_sync_orientation :: proc(self: ^Roof_Gallery, cx: ^Scene) {
	set_buildings_property(cx, ROOF_ORIENTATION_PROP, roof_gallery_roof_orientation_json(self))
	direction := roof_gallery_roof_direction_json(self, context.temp_allocator)
	set_buildings_property(cx, "fill-extrusion-roof-direction", direction)
}

@(private = "file")
roof_gallery_sync_height :: proc(self: ^Roof_Gallery, cx: ^Scene) {
	height := roof_gallery_total_height_json(self, context.temp_allocator)
	set_buildings_property(cx, "fill-extrusion-height", height)
	set_buildings_property(cx, "fill-extrusion-roof-height", roof_gallery_roof_height_json(self))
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
roof_gallery_build_style_json :: proc(self: ^Roof_Gallery, allocator := context.allocator) -> string {
	object :: serde_json.json_object
	array :: serde_json.json_array
	context.allocator = context.temp_allocator // the tree that `to_string` writes

	point_feature :: proc(at: [2]f64, properties: serde_json.Value) -> serde_json.Value {
		return object(
			{"type", "Feature"},
			{"geometry", object({"type", "Point"}, {"coordinates", array(at.x, at.y)})},
			{"properties", properties},
		)
	}
	collection_source :: proc(features: serde_json.Array) -> serde_json.Value {
		return object({"type", "geojson"}, {"data", object({"type", "FeatureCollection"}, {"features", features})})
	}

	building_features := make(serde_json.Array, 0, len(specimens) * len(Footprint_Set))
	label_features := make(serde_json.Array, 0, len(specimens))

	for &s in specimens {
		for set in Footprint_Set {
			rings, description := roof_gallery_specimen_rings(self, &s, set)
			coordinates := make(serde_json.Array, 0, len(rings))
			for ring in rings {
				append(&coordinates, positions_json(ring[:]))
			}
			properties := serde_json.object_make()
			object_set(&properties, "label", s.label)
			object_set(&properties, "shape", s.shape)
			object_set(&properties, "footprint", footprint_sets[set].key)
			object_set(&properties, "footprint_desc", description)
			object_set(&properties, "default_height", s.default_total_height)
			object_set(&properties, "roof_color", s.roof_color)
			if needs_side_bearing(s.shape) {
				object_set(&properties, "side_dir_along", 90.0)
				object_set(&properties, "side_dir_across", 0.0)
			}
			append(
				&building_features,
				object(
					{"type", "Feature"},
					{"geometry", object({"type", "Polygon"}, {"coordinates", coordinates})},
					{"properties", properties},
				),
			)
		}
		label := roof_gallery_meter_to_lnglat(self, s.cx, family_row_y[s.family] - 9.4)
		append(&label_features, point_feature(label, object({"label", s.label})))
	}

	bay_features := make(serde_json.Array, 0, len(Family))
	header_features := make(serde_json.Array, 0, len(Family))
	for family in Family {
		cy := family_row_y[family]
		bay := roof_gallery_ring_lnglat(
			self,
			{{10.0, cy - 11.5}, {192.0, cy - 11.5}, {192.0, cy + 12.0}, {10.0, cy + 12.0}},
		)
		append(
			&bay_features,
			object(
				{"type", "Feature"},
				{"geometry", object({"type", "Polygon"}, {"coordinates", array(positions_json(bay[:]))})},
				{"properties", object()},
			),
		)
		header := roof_gallery_meter_to_lnglat(self, 13.0, cy - 0.5)
		append(&header_features, point_feature(header, object({"title", family_titles[family]})))
	}

	minor_grid := make(serde_json.Array)
	major_grid := make(serde_json.Array)
	for x := 0; x <= 200; x += 10 {
		line := [2][2]f64 {
			roof_gallery_meter_to_lnglat(self, f64(x), 0.0),
			roof_gallery_meter_to_lnglat(self, f64(x), PLANAR_HEIGHT_METERS),
		}
		append(&major_grid if x % 20 == 0 else &minor_grid, line_feature_json(line[:]))
	}
	for y := 0; y <= 140; y += 10 {
		line := [2][2]f64 {
			roof_gallery_meter_to_lnglat(self, 0.0, f64(y)),
			roof_gallery_meter_to_lnglat(self, PLANAR_WIDTH_METERS, f64(y)),
		}
		append(&major_grid if y % 20 == 0 else &minor_grid, line_feature_json(line[:]))
	}

	plinth := roof_gallery_ring_lnglat(
		self,
		{
			{6.0, 6.0},
			{PLANAR_WIDTH_METERS - 6.0, 6.0},
			{PLANAR_WIDTH_METERS - 6.0, PLANAR_HEIGHT_METERS - 6.0},
			{6.0, PLANAR_HEIGHT_METERS - 6.0},
		},
	)

	layout := serde_json.object_make()
	object_set(&layout, "fill-extrusion-roof-shape", array("get", "shape"))
	object_set(&layout, ROOF_ORIENTATION_PROP, roof_gallery_roof_orientation_json(self))
	object_set(&layout, "fill-extrusion-roof-direction", roof_gallery_roof_direction_json(self))

	paint := serde_json.object_make()
	object_set(&paint, "fill-extrusion-height", roof_gallery_total_height_json(self))
	if !self.use_default_pitch {
		object_set(&paint, "fill-extrusion-roof-height", roof_gallery_roof_height_json(self))
	}
	object_set(&paint, "fill-extrusion-color", WALL_COLOR)
	object_set(&paint, "fill-extrusion-roof-color", array("get", "roof_color"))
	object_set(&paint, "fill-extrusion-ambient-occlusion-wall-intensity", 0.25)
	object_set(&paint, "fill-extrusion-ambient-occlusion-wall-radius", 3.5)
	object_set(&paint, "fill-extrusion-ambient-occlusion-ground-intensity", 0.25)
	object_set(&paint, "fill-extrusion-ambient-occlusion-ground-radius", 2.5)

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
		{"bays", collection_source(bay_features)},
		{"grid-minor", collection_source(minor_grid)},
		{"grid-major", collection_source(major_grid)},
		{
			"buildings",
			object(
				{"type", "geojson"},
				{"maxzoom", u64(BUILDINGS_MAX_ZOOM)},
				{"data", object({"type", "FeatureCollection"}, {"features", building_features})},
			),
		},
		{"labels", collection_source(label_features)},
		{"headers", collection_source(header_features)},
	)
	layers := array(
		object({"id", "bg"}, {"type", "background"}, {"paint", object({"background-color", "#f4f1ea"})}),
		object(
			{"id", "plinth-fill"},
			{"type", "fill"},
			{"source", "plinth"},
			{"paint", object({"fill-color", "#ece7dc"})},
		),
		object({"id", "bay-fill"}, {"type", "fill"}, {"source", "bays"}, {"paint", object({"fill-color", "#e6e0d2"})}),
		object(
			{"id", "grid-minor"},
			{"type", "line"},
			{"source", "grid-minor"},
			{"paint", object({"line-color", "#dfd8ca"}, {"line-width", 0.7})},
		),
		object(
			{"id", "grid-major"},
			{"type", "line"},
			{"source", "grid-major"},
			{"paint", object({"line-color", "#d2c8b6"}, {"line-width", 1.0})},
		),
		object(
			{"id", "bay-border"},
			{"type", "line"},
			{"source", "bays"},
			{"paint", object({"line-color", "#cfc4b1"}, {"line-width", 1.0})},
		),
		object(
			{"id", "plinth-border"},
			{"type", "line"},
			{"source", "plinth"},
			{"paint", object({"line-color", "#b4a894"}, {"line-width", 2.0})},
		),
		object(
			{"id", "row-headers"},
			{"type", "symbol"},
			{"source", "headers"},
			{
				"layout",
				object(
					{"text-field", array("get", "title")},
					{"text-font", array("Noto Sans Bold")},
					{"text-size", 9.5},
					{"text-letter-spacing", 0.08},
					{"text-max-width", 7.5},
					{"text-justify", "left"},
					{"text-anchor", "left"},
					{"text-pitch-alignment", "map"},
					{"text-rotation-alignment", "map"},
					{"text-allow-overlap", true},
				),
			},
			{"paint", object({"text-color", "#6e6456"}, {"text-halo-color", "#e6e0d2"}, {"text-halo-width", 1.2})},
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
			{"paint", object({"text-color", "#3d362d"}, {"text-halo-color", "#e6e0d2"}, {"text-halo-width", 1.3})},
		),
		object(
			{"id", BUILDINGS_LAYER},
			{"type", "fill-extrusion"},
			{"source", "buildings"},
			{"filter", roof_gallery_footprint_filter(self)},
			{"layout", layout},
			{"paint", paint},
		),
	)

	style := object(
		{"version", u64(8)},
		{"name", "Roof gallery · 200 × 140 m"},
		{"glyphs", "https://tiles.openfreemap.org/fonts/{fontstack}/{range}.pbf"},
		{"projection", object({"type", mln_projections.PLANAR_NAME})},
		{
			"light",
			object(
				{"anchor", "map"},
				{"color", "#fff8ee"},
				{"intensity", 0.54},
				{"position", array(1.5, 132.0, 50.0)},
				{"shadow-intensity", 0.55},
			),
		},
		{"sources", sources},
		{"layers", layers},
	)
	return serde_json.to_string(style, allocator)
}

@(private = "file")
roof_gallery_apply_camera :: proc(self: ^Roof_Gallery, cx: ^Scene, mode: mln_engine.Camera_Update_Mode) {
	cx_m, cy_m, zoom, bearing, pitch: f64
	switch self.view {
	case "low":
		cx_m, cy_m, zoom, bearing, pitch = PLANAR_WIDTH_METERS * 0.41, PLANAR_HEIGHT_METERS * 0.44, 0.78, -30.0, 64.0
	case "top":
		cx_m, cy_m, zoom, bearing, pitch = PLANAR_WIDTH_METERS * 0.36, PLANAR_HEIGHT_METERS * 0.50, 0.64, 0.0, 0.0
	case:
		cx_m, cy_m, zoom, bearing, pitch = PLANAR_WIDTH_METERS * 0.40, PLANAR_HEIGHT_METERS * 0.49, 0.66, -28.0, 47.0
	}
	center := roof_gallery_meter_to_lnglat(self, cx_m, cy_m)
	lat_lng, err := mln_style.lat_lng_make(center[1], center[0])
	if err != nil {
		return
	}
	scene_camera(cx, {mode = mode, camera = {center = lat_lng, zoom = zoom, bearing = bearing, pitch = pitch}})
}

@(private = "file", rodata)
roof_gallery_vtable := Demo_VTable {
	ui = roof_gallery_ui,
	open = roof_gallery_open,
	popup = roof_gallery_popup,
	destroy = proc(self: ^Demo) {roof_gallery_destroy(container_of(self, Roof_Gallery, "demo"))},
	pick_layers = []string{BUILDINGS_LAYER},
}

@(private = "file")
roof_gallery_ui :: proc(self: ^Demo, ui: ^Ui) {
	self := container_of(self, Roof_Gallery, "demo")
	bearing_display: string
	switch self.orientation {
	case .Bearing:
		bearing_display = fmt.tprintf("%s°", fixed_text(self.bearing, 0))
	case .Along:
		bearing_display = "Along"
	case .Across:
		bearing_display = "Across"
	}
	height_display: string
	switch {
	case self.use_default_pitch:
		height_display = "Default pitch"
	case self.roof_height <= 0.01:
		height_display = "0 m (Flat)"
	case:
		height_display = fmt.tprintf("%s m", fixed_text(self.roof_height, 1))
	}

	footprint_options := footprint_sets
	if cx := ui_select(ui, "footprint", "Footprint", &self.footprint, slice.enumerated_array(&footprint_options));
	   cx != nil {
		scene_set_popup(cx, nil)
		filter := roof_gallery_footprint_filter(self, context.temp_allocator)
		set_buildings_property(cx, "filter", filter)
	}
	if cx := ui_select(
		ui,
		"orientation",
		"Orientation",
		&self.orientation,
		{{.Along, "along", "Along"}, {.Across, "across", "Across"}, {.Bearing, "bearing", "Bearing"}},
	); cx != nil {
		scene_set_popup(cx, nil)
		roof_gallery_sync_orientation(self, cx)
	}
	if v, cx := ui_slider_display(ui, "bearing", "Roof bearing", self.bearing, 0.0, 360.0, 5.0, bearing_display);
	   cx != nil {
		scene_set_popup(cx, nil)
		self.bearing = v
		self.orientation = .Bearing
		roof_gallery_sync_orientation(self, cx)
	}
	if cx := ui_switch(ui, "default_pitch", "Default pitch", &self.use_default_pitch); cx != nil {
		scene_set_popup(cx, nil)
		roof_gallery_sync_height(self, cx)
	}
	if v, cx := ui_slider_display(ui, "roof_height", "Roof height", self.roof_height, 0.0, 12.0, 0.5, height_display);
	   cx != nil {
		scene_set_popup(cx, nil)
		self.roof_height = v
		self.use_default_pitch = false
		roof_gallery_sync_height(self, cx)
	}
	if cx := ui_choice(
		ui,
		"view",
		"Camera",
		&self.view,
		{{"iso", "Isometric"}, {"low", "Low angle"}, {"top", "Top down"}},
	); cx != nil {
		scene_set_popup(cx, nil)
		roof_gallery_apply_camera(self, cx, .Ease)
	}
	ui_stat(ui, "hint", "17 roof shapes · Drag to orbit · Tap any roof to inspect")
}

@(private = "file")
roof_gallery_open :: proc(self: ^Demo, cx: ^Scene) {
	self := container_of(self, Roof_Gallery, "demo")
	scene_emit(cx, Host_Request_Set_Projection{nil})
	scene_load_json(cx, roof_gallery_build_style_json(self, context.temp_allocator), false)
	roof_gallery_apply_camera(self, cx, .Jump)
}

@(private = "file")
roof_gallery_popup :: proc(
	self: ^Demo,
	tap: Tap_Event,
	hit: ^Query_Hit,
	allocator: runtime.Allocator,
) -> (
	popup: Map_Popup,
	ok: bool,
) {
	self := container_of(self, Roof_Gallery, "demo")
	title := query_hit_prop(hit, "label") or_else "Roof"
	shape := query_hit_prop(hit, "shape") or_else "flat"
	footprint := query_hit_prop(hit, "footprint_desc") or_else "—"

	height_setting: string
	switch {
	case shape == "flat":
		height_setting = "Flat (0 m)"
	case self.use_default_pitch:
		height_setting = "Default pitch"
	case:
		height_setting = fmt.tprintf("%s m", fixed_text(self.roof_height, 1))
	}

	orientation_setting := "—"
	if shape != "flat" {
		switch self.orientation {
		case .Bearing:
			orientation_setting = fmt.tprintf("%s°", fixed_text(self.bearing, 0))
		case .Along:
			orientation_setting = "90° (hip end)" if needs_side_bearing(shape) else "Along"
		case .Across:
			orientation_setting = "0° (hip end)" if needs_side_bearing(shape) else "Across"
		}
	}

	rows := make([dynamic]Map_Popup_Row, 0, 3, allocator)
	append(
		&rows,
		Map_Popup_Row{strings.clone("Footprint", allocator), strings.clone(footprint, allocator)},
		Map_Popup_Row{strings.clone("Height setting", allocator), strings.clone(height_setting, allocator)},
		Map_Popup_Row{strings.clone("Orientation setting", allocator), strings.clone(orientation_setting, allocator)},
	)
	return Map_Popup {
			screen_x = tap.screen.x,
			screen_y = tap.screen.y,
			title = strings.clone(title, allocator),
			subtitle = strings.clone(shape, allocator),
			rows = rows,
			allocator = allocator,
		},
		true
}
