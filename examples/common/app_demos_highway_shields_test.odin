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
	"sprite": "https://americanamap.org/sprites/sprite",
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
				"text-variable-anchor": ["bottom", "right", "left"],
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
			"id": "airport_label",
			"type": "symbol",
			"source": "openmaptiles",
			"source-layer": "aerodrome_label",
			"layout": {
				"text-field": ["get", "name"],
				"text-font": ["Americana-Bold"],
				"text-size": 10,
				"text-variable-anchor": ["bottom", "right", "left"],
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
				"text-variable-anchor": ["left", "right", "bottom"],
				"text-radial-offset": 1.2,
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

// The sprite that the demo adds.
FONT_SPRITE ::
	`{"id":"` + SPRITE_COLLECTION + `","org.maplibre.mlnrs:type":"font","org.maplibre.mlnrs:font":"` + FONT_NAME + `"}`

@(test)
app__demos__highway_shields__tests__patches_americana_shields_and_pois_with_font_sprite_collection :: proc(
	t: ^testing.T,
) {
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
	expect_json(
		t,
		serde_json.value_index(parsed, "sprite"),
		`[{"id":"default","url":"https://americanamap.org/sprites/sprite"},` + FONT_SPRITE + `]`,
	)

	shield := layout_of(parsed, 1)
	testing.expect_value(t, property_text(shield, "text-font"), `["Americana-Regular"]`)
	testing.expect_value(t, property_text(shield, "text-letter-spacing"), "0.7")
	testing.expect_value(t, property_text(shield, "text-rotation-alignment"), `"viewport-glyph"`)
	testing.expect_value(
		t,
		property_text(shield, "text-field"),
		`["format",["case",["has","route_1_network"],` +
		`["image",["concat","shields:shield|",["coalesce",["get","route_1_network"],""],"|",` +
		`["coalesce",["get","route_1_ref"],""],"|"]],["literal",""]]]`,
	)

	for i in 2 ..= 3 {
		airport := layout_of(parsed, i)
		testing.expect_value(t, property_text(airport, "text-variable-anchor"), `["bottom","right","left"]`)
		testing.expect_value(
			t,
			property_text(airport, "icon-image"),
			`["concat","shields:",["match",["get","class"],"military",` +
			`"poi|sprite=poi_military_plane|color=hsl(273, 100%, 28%)",` +
			`"poi|sprite=poi_plane|color=hsl(273, 100%, 28%)"],"|"]`,
		)
	}

	poi := layout_of(parsed, 4)
	testing.expect_value(t, property_text(poi, "icon-optional"), "false")
	testing.expect_value(t, property_text(poi, "text-variable-anchor"), `["left","right","bottom"]`)
	testing.expect_value(t, property_text(poi, "text-radial-offset"), "1.2")
	testing.expect_value(t, property_text(poi, "text-field"), `["step",["zoom"],"",16,["coalesce",["get","name"],""]]`)
	testing.expect_value(
		t,
		property_text(poi, "icon-image"),
		`["concat","shields:",["concat","poi|",["match",["get","class"],"cafe",` +
		`"sprite=poi_coffee_cup|color=#bf5700","poi"]],"|"]`,
	)

	// Must parse cleanly against the app registry, with both sprites.
	reg := registry()
	defer support.arc_release(reg)
	style, err := mln_style.style_from_json(reg.style, style_json)
	defer mln_style.style_destroy(&style)
	testing.expect(t, err == nil, "patched Americana style parses")
	sprites := mln_style.style_sprites(&style)
	if testing.expect_value(t, len(sprites), 2) {
		font_sprite, is_font := sprites[1].source.(^mln_style.Sprite_Font)
		testing.expect(t, is_font && font_sprite.family == FONT_NAME && len(font_sprite.assets) == 0)
	}

	// Disabling the toggle restores raw Americana without the font or its sprites.
	raw := app_edit(app, {panel = Panel_Demo(app.visit), id = "shields", value = false}, map_)
	defer host_requests_destroy(&raw)
	off := parse_json(t, find_demo_style(t, raw[:]))
	_, has_faces := serde_json.value_get(off, "font-faces")
	testing.expect(t, !has_faces)
	expect_json(t, serde_json.value_index(off, "sprite"), `"https://americanamap.org/sprites/sprite"`)
	testing.expect(t, strings.contains(property_text(layout_of(off, 1), "text-field"), `"image"`))
	testing.expect(t, !strings.contains(property_text(layout_of(off, 1), "text-field"), SPRITE_COLLECTION + ":"))
	testing.expect(t, !strings.contains(property_text(layout_of(off, 2), "icon-image"), SPRITE_COLLECTION + ":"))
}

@(test)
app__demos__highway_shields__tests__patch_style_appends_to_existing_sprite_array :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := parse_json(
		t,
		`{"version":8,"sprite":[{"id":"default","url":"https://example.org/sheet"}],"sources":{},"layers":[]}`,
	)
	patched, ok := highway_shields_patch_style(input, "asset://shields.woff2")
	testing.expect(t, ok)
	expect_json(
		t,
		serde_json.value_index(patched, "sprite"),
		`[{"id":"default","url":"https://example.org/sheet"},` + FONT_SPRITE + `]`,
	)
}
