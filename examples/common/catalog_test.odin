#+test
#+private file
package mln_examples_common

import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

lat_lng :: proc(t: ^testing.T, lat, lon: f64, loc := #caller_location) -> mln_style.Lat_Lng {
	result, err := mln_style.lat_lng_make(lat, lon)
	if err != nil {
		testing.fail_now(t, err.message, loc = loc)
	}
	return result
}

expect_key :: proc(t: ^testing.T, spec: string, loc := #caller_location) {
	style := style_for(spec)
	defer style_entry_destroy(&style)
	testing.expect_value(t, style.key, spec, loc = loc)
}

@(test)
catalog__tests__shared_catalog_is_valid :: proc(t: ^testing.T) {
	testkit.begin(t)
	catalog := styles()
	testing.expect(t, len(catalog) != 0, "examples/styles.json must list at least one style")

	keys := make(map[string]struct{})
	defer delete(keys)
	for &style in catalog {
		key, has_key := style.key.?
		if !has_key {
			testing.fail_now(t, "catalog styles have keys")
		}
		testing.expect(t, key != "")
		testing.expectf(t, key not_in keys, "duplicate style key: %s", key)
		keys[key] = {}
		testing.expectf(t, style.name != "", "style %s missing name", key)
		testing.expectf(t, style.provider != "", "style %s missing provider", key)
		switch source in style.source {
		case Style_Source_Url:
			url := string(source)
			testing.expectf(t, strings.has_prefix(url, "https://"), "style %s url: %s", key, url)
		case Style_Source_Json:
			parsed, err := serde_json.from_str(string(source))
			defer serde_json.value_destroy(&parsed)
			if err != nil {
				b := strings.builder_make(context.temp_allocator)
				strings.write_string(&b, "style ")
				strings.write_string(&b, key)
				strings.write_string(&b, " has invalid JSON: ")
				serde_json.error_format(&b, err)
				testing.fail_now(t, strings.to_string(b))
			}
			version, is_integer := serde_json.value_as_i64(serde_json.value_index(parsed, "version"))
			testing.expectf(t, is_integer && version == 8, "style %s must be style spec v8", key)
		}
	}

	default := default_style()
	testing.expect_value(t, default.key, "liberty")
	expect_key(t, "americana")
	expect_key(t, "osm-carto")
	osm_carto := style_for("osm-carto")
	defer style_entry_destroy(&osm_carto)
	_, is_json := osm_carto.source.(Style_Source_Json)
	testing.expect(t, is_json)
	liberty := style_for("https://tiles.openfreemap.org/styles/liberty")
	defer style_entry_destroy(&liberty)
	testing.expectf(t, style_entry_equal(&liberty, default), "%v, not %v", liberty, default^)
	custom := style_for("/tmp/custom.json")
	defer style_entry_destroy(&custom)
	custom_source := Style_Source(Style_Source_Url("file:///tmp/custom.json"))
	testing.expectf(t, style_source_equal(&custom.source, &custom_source), "%v, not %v", custom.source, custom_source)

	satellite_3d := style_for("satellite-3d")
	defer style_entry_destroy(&satellite_3d)
	testing.expect(t, satellite_3d.terrain != nil)
	satellite := style_for("satellite")
	defer style_entry_destroy(&satellite)
	testing.expectf(
		t,
		style_source_equal(&satellite_3d.source, &satellite.source),
		"%v, not %v",
		satellite_3d.source,
		satellite.source,
	)

	liberty_3d := style_for("liberty-3d")
	defer style_entry_destroy(&liberty_3d)
	liberty_3d_terrain, has_terrain := liberty_3d.terrain.?
	if !has_terrain {
		testing.fail_now(t, "Liberty 3D's terrain")
	}
	liberty_3d_hillshade, has_hillshade := liberty_3d_terrain.hillshade.?
	if !has_hillshade {
		testing.fail_now(t, "Liberty 3D's hillshade")
	}
	testing.expect_value(t, liberty_3d_hillshade.before, "building")
	testing.expect(t, liberty_3d_terrain.sky != nil)

	// Mapterhorn has tiles past zoom 12 only where it has finer data: a
	// lower zoom's tiles stand in for the ones it leaves out.
	for key in ([?]string{"satellite-3d", "liberty-3d"}) {
		style := style_for(key)
		defer style_entry_destroy(&style)
		terrain, ok := style.terrain.?
		if !ok {
			testing.fail_now(t, "a 3D style's terrain")
		}
		source, err := serde_json.from_str(terrain.source)
		defer serde_json.value_destroy(&source)
		if err != nil {
			b := strings.builder_make(context.temp_allocator)
			serde_json.error_format(&b, err)
			testing.fail_now(t, strings.to_string(b))
		}
		sparse, is_bool := serde_json.value_index(source, "sparse").(bool)
		testing.expectf(t, is_bool && sparse, "style %s terrain source: %s", key, terrain.source)
	}

	arctic := Style_Camera {
		center = lat_lng(t, 78.0, -40.0),
		zoom   = 1.2,
	}
	arctic_style := style_for("arctic")
	defer style_entry_destroy(&arctic_style)
	testing.expect_value(t, arctic_style.camera, arctic)
	testing.expect(t, default.camera == nil)
}

// The camera of the JSON text `json_`.
parse :: proc(t: ^testing.T, json_: string, loc := #caller_location) -> (camera: Style_Camera, ok: bool) {
	value, err := serde_json.from_str(json_)
	defer serde_json.value_destroy(&value)
	if err != nil {
		b := strings.builder_make(context.temp_allocator)
		serde_json.error_format(&b, err)
		testing.fail_now(t, strings.to_string(b), loc = loc)
	}
	return style_camera_parse(value)
}

@(test)
catalog__tests__camera_takes_a_center_and_a_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	camera, parsed := parse(t, `{"center":[-40,78],"zoom":1.2}`)
	if !parsed {
		testing.fail_now(t, "no camera")
	}
	testing.expect_value(t, camera, Style_Camera{center = lat_lng(t, 78.0, -40.0), zoom = 1.2})
	testing.expect_value(t, style_camera_options(camera).center, camera.center)
	testing.expect_value(t, style_camera_options(camera).zoom, 1.2)
	testing.expect(t, style_camera_options(camera).bearing == nil)
	testing.expect(t, testkit.maybe(parse(t, `{"center":[-40,78]}`)) == nil)
	testing.expect(t, testkit.maybe(parse(t, `{"center":[-40],"zoom":1}`)) == nil)
	testing.expect(t, testkit.maybe(parse(t, `{"center":[0,91],"zoom":1}`)) == nil)
}

expect_custom :: proc(t: ^testing.T, spec, url, provider: string, loc := #caller_location) {
	style := style_for(spec)
	defer style_entry_destroy(&style)
	testing.expect_value(t, style.source, Style_Source(Style_Source_Url(url)), loc = loc)
	testing.expect_value(t, style.provider, provider, loc = loc)
	testing.expect_value(t, style.key, nil, loc = loc)
	testing.expect_value(t, style.name, "", loc = loc)
}

@(test)
port__catalog__a_custom_styles_provider_is_its_host :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_custom(t, "https://example.com/style.json", "https://example.com/style.json", "example.com")
	expect_custom(t, "http://localhost:8080", "http://localhost:8080", "localhost:8080")
	expect_custom(t, "/tmp/custom.json", "file:///tmp/custom.json", "local file")
	expect_custom(t, "styles/custom.json", "file://styles/custom.json", "styles")
	expect_custom(t, "a://b://c/d", "a://b://c/d", "b")
	expect_custom(t, "", "file://", "local file")
}

@(test)
port__catalog__every_entry_keeps_its_members :: proc(t: ^testing.T) {
	testkit.begin(t)
	document, err := serde_json.from_str(#load("../../upstream/examples/styles.json", string), context.temp_allocator)
	testing.expect(t, err == nil)
	entries, _ := serde_json.value_index(document, "styles").(serde_json.Array)
	catalog := styles()
	testing.expect_value(t, len(catalog), len(entries))
	for &style, i in catalog {
		entry := entries[i]
		text :: proc(entry: serde_json.Value, key: string) -> string {
			value, _ := serde_json.value_as_str(serde_json.value_index(entry, key))
			return value
		}
		key, _ := style.key.?
		testing.expect_value(t, key, text(entry, "key"))
		testing.expect_value(t, style.name, text(entry, "name"))
		testing.expect_value(t, style.provider, text(entry, "provider"))
		dark, _ := serde_json.value_as_bool(serde_json.value_index(entry, "dark"))
		testing.expect_value(t, style.dark, dark)
		switch source in style.source {
		case Style_Source_Url:
			testing.expect_value(t, string(source), text(entry, "url"))
		case Style_Source_Json:
			json_ := serde_json.to_string(serde_json.value_index(entry, "json"), context.temp_allocator)
			testing.expect_value(t, string(source), json_)
		}
		_, has_terrain := serde_json.value_get(entry, "terrain")
		testing.expect_value(t, style.terrain != nil, has_terrain)
		_, has_camera := serde_json.value_get(entry, "camera")
		testing.expect_value(t, style.camera != nil, has_camera)
	}
}

@(test)
port__catalog__an_entrys_clone_equals_until_a_part_changes :: proc(t: ^testing.T) {
	testkit.begin(t)
	liberty := style_for("liberty-3d")
	defer style_entry_destroy(&liberty)
	liberty.camera = Style_Camera {
		center = lat_lng(t, 1, 2),
		zoom   = 3,
	}
	for part in 0 ..= 7 {
		clone := style_entry_clone(&liberty)
		defer style_entry_destroy(&clone)
		replace :: proc(text: ^string) {
			delete(text^)
			text^ = strings.clone("other")
		}
		switch part {
		case 0:
		case 1:
			delete(clone.key.? or_else "")
			clone.key = nil
		case 2:
			replace(&clone.name)
		case 3:
			replace(&clone.provider)
		case 4:
			url, _ := clone.source.(Style_Source_Url)
			clone.source = Style_Source_Json(url)
		case 5:
			clone.dark = !clone.dark
		case 6:
			terrain, _ := &clone.terrain.?
			terrain.exaggeration += 1
		case 7:
			clone.camera = nil
		}
		testing.expect_value(t, style_entry_equal(&clone, &liberty), part == 0)
		testing.expect_value(t, style_entry_equal(&liberty, &clone), part == 0)
	}
}

@(test)
port__catalog__a_projection_override_has_a_key_and_a_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, Projection_Override{}, Projection_Override.Style)
	testing.expect_value(t, projection_override_key(.Style), "style")
	testing.expect_value(t, projection_override_key(.Flat), "flat")
	testing.expect_value(t, projection_override_key(.Globe), "globe")
	testing.expect_value(t, projection_override_spec_type(.Style), nil)
	testing.expect_value(t, projection_override_spec_type(.Flat), "mercator")
	testing.expect_value(t, projection_override_spec_type(.Globe), "globe")
	testing.expect_value(t, projection_override_from_key("mercator"), Projection_Override.Flat)
	testing.expect_value(t, projection_override_from_key("EPSG:3413"), Projection_Override.Style)
	for override in PROJECTION_OVERRIDE_ALL {
		testing.expect_value(t, projection_override_from_key(projection_override_key(override)), override)
	}
}
