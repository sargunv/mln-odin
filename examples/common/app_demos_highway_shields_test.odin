#+test
#+private file
package mln_examples_common

import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

SAMPLE_AMERICANA :: `{
	"version": 8,
	"sources": { "openmaptiles": { "type": "vector", "tiles": ["https://example.org/{z}/{x}/{y}.pbf"] } },
	"layers": [
		{ "id": "bg", "type": "background", "paint": { "background-color": "#f6f0e6" } },
		{
			"id": "highway-shield",
			"type": "symbol",
			"source": "openmaptiles",
			"source-layer": "transportation_name",
			"layout": {
				"text-font": ["Americana-Regular"],
				"text-rotation-alignment": "viewport-glyph",
				"text-letter-spacing": 0.7,
				"symbol-placement": "line",
				"text-field": [
					"format",
					[
						"case",
						["has", "route_1_network"],
						[
							"image",
							[
								"concat",
								"shield",
								"\n",
								["coalesce", ["get", "route_1_network"], ""],
								"\n",
								["coalesce", ["get", "route_1_ref"], ""],
								"\n",
								["coalesce", ["get", "route_1_name"], ""],
								"\n",
								["coalesce", ["get", "route_1_color"], ""]
							]
						],
						["literal", ""]
					]
				]
			}
		},
		{
			"id": "airport_ref_label",
			"type": "symbol",
			"source": "openmaptiles",
			"source-layer": "aerodrome_label",
			"layout": {
				"text-field": ["coalesce", ["get", "iata"], ["get", "icao"]],
				"text-font": ["Americana-Bold"],
				"text-size": 10,
				"icon-image": [
					"match",
					["get", "class"],
					"military",
					"poi\nsprite=poi_military_plane\ncolor=hsl(273, 100%, 28%)",
					"poi\nsprite=poi_plane\ncolor=hsl(273, 100%, 28%)"
				]
			},
			"paint": { "text-color": "hsl(250, 71%, 29%)" }
		},
		{
			"id": "poi",
			"type": "symbol",
			"source": "openmaptiles",
			"source-layer": "poi",
			"layout": {
				"text-font": ["Americana-Regular"],
				"icon-optional": false,
				"text-field": ["step", ["zoom"], "", 16, ["coalesce", ["get", "name"], ""]],
				"icon-image": [
					"concat",
					"poi\n",
					["match", ["get", "class"], "cafe", "sprite=poi_coffee_cup\ncolor=#bf5700", "poi"]
				]
			},
			"paint": { "text-color": "#bf5700" }
		}
	]
}`

// The layout of the layer `i` of `style`.
layout_of :: proc(style: serde_json.Value, i: int) -> serde_json.Value {
	layers, _ := serde_json.value_index(style, "layers").(serde_json.Array)
	return serde_json.value_index(layers[i], "layout")
}

// The property's JSON, "" when `layout` has none. In temp memory.
property_text :: proc(layout: serde_json.Value, property: string) -> string {
	value, ok := serde_json.value_get(layout, property)
	return serde_json.to_string(value, context.temp_allocator) if ok else ""
}

@(test)
app__demos__highway_shields__tests__patches_americana_shields_and_pois_with_color_font :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture: App_Fixture
	app_fixture_init(t, &fixture)
	defer app_fixture_destroy(&fixture)
	app, map_ := &fixture.app, &fixture.map_
	opened := app_select_demo(app, "highway-shields", map_)
	defer host_requests_destroy(&opened)
	patched := app_on_fetch_result(app, find_fetch(t, opened[:]), SAMPLE_AMERICANA, nil, map_)
	defer host_requests_destroy(&patched)
	style_json := find_demo_style(t, patched[:])

	parsed := parse_json(t, style_json)
	font := serde_json.value_index(serde_json.value_index(parsed, "font-faces"), FONT_NAME)
	expect_json(t, font, `"asset://highway-shields/americana-shields.woff2"`)
	shield := layout_of(parsed, 1)
	testing.expect_value(t, property_text(shield, "text-font"), `["` + FONT_NAME + `"]`)
	testing.expect_value(t, property_text(shield, "text-letter-spacing"), "0")
	testing.expect_value(t, property_text(shield, "text-rotation-alignment"), `"viewport-glyph"`)
	field := property_text(shield, "text-field")
	testing.expect(t, !strings.contains(field, `"image"`))
	testing.expect(t, strings.contains(field, "route_1_network"))
	testing.expect(t, strings.contains(field, "route_1_ref"))
	testing.expect(t, !strings.contains(field, "route_1_name"))

	airport := layout_of(parsed, 2)
	testing.expect_value(t, property_text(airport, "icon-image"), "")
	testing.expect(t, strings.contains(property_text(airport, "text-field"), "poi_plane"))

	poi := layout_of(parsed, 3)
	testing.expect_value(t, property_text(poi, "icon-image"), "")
	testing.expect_value(t, property_text(poi, "icon-optional"), "")
	testing.expect(t, strings.contains(property_text(poi, "text-field"), "poi_coffee_cup"))

	// Must parse cleanly against the app registry.
	reg := registry()
	defer support.arc_release(reg)
	style, err := mln_style.style_from_json(reg.style, style_json)
	defer mln_style.style_destroy(&style)
	testing.expect(t, err == nil, "patched Americana style parses")

	// Disabling the toggle restores raw Americana without font-faces.
	raw := app_edit(app, {panel = Panel_Demo(app.visit), id = "shields", value = false}, map_)
	defer host_requests_destroy(&raw)
	off := parse_json(t, find_demo_style(t, raw[:]))
	_, has_faces := serde_json.value_get(off, "font-faces")
	testing.expect(t, !has_faces)
	testing.expect(t, strings.contains(property_text(layout_of(off, 1), "text-field"), `"image"`))
	testing.expect(t, property_text(layout_of(off, 2), "icon-image") != "")
}
