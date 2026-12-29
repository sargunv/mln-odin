#+test
#+private file
package mln_facade_tests_integration

// GeoJSON sources on a map whose style's projection changes between registered
// projections and Mercator. A source tiles its GeoJSON again in the new
// projection, from its URL or the style. It keeps no GeoJSON set on it, in any
// projection: data tiled for another projection draws nothing, and the source
// warns once that its data must be set again. Each test names its sources apart
// from the other tests' (`warnings_about`).

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_rs "mln:facade"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import mln_wire "mln:wire"

SIDE :: u32(256)

POINT :: `{"type": "Point", "coordinates": [45, 45]}`

EMPTY :: `{"type": "FeatureCollection", "features": []}`

// The data of a source that loads `POINT` from its URL.
URL :: `"http://example.com/point.geojson"`

// Where every test's point is, at 45 E, 45 N.
@(require_results)
place :: proc() -> mln_style.Lat_Lng {
	return ll(45.0, 45.0)
}

// The identity's coordinates over a square twice as wide as the world. Free it
// with `mln_style.crs_destroy`, or give it to a registry.
@(require_results)
wide_identity :: proc(name: string) -> mln_style.Crs {
	identity := mln_style.crs_identity()
	defer mln_style.crs_destroy(&identity)
	converter := identity.converter
	identity.converter = nil
	tile_matrix_set := mln_style.Tile_Matrix_Set{mln_style.Crs_Point{-360.0, 360.0}, 720.0}
	return mln_style.crs_make(name, converter, tile_matrix_set, {-90.0, 90.0})
}

// The built-ins and the wide identity, as `test:wide-identity`: a strong
// reference.
@(require_results)
registry :: proc() -> ^mln_engine.Registry {
	builder := mln_engine.registry_builder_make()
	expect_ok(mln_builtins.register_builtins(&builder))
	expect_ok(mln_engine.registry_builder_add_projection(&builder, wide_identity("test:wide-identity")))
	return mln_engine.registry_builder_build(builder)
}

// A still map of `style` over `registry`, whose URLs give `POINT`. Free it with
// `still_map_destroy`.
@(require_results)
still :: proc(style: string) -> Still_Map {
	warnings()
	options := still_options_default()
	options.size = {SIDE, SIDE}
	options.registry = registry()
	map_ := still_map_make(options)
	point := POINT
	data := mln_wire.shared_bytes_create(slice.clone_to_dynamic(transmute([]u8)point))
	requests := serve(&map_.context_, serving(data))
	defer support.arc_release(requests)
	still_map_load_json(&map_, style)
	return map_
}

// Sets the style's projection to the one of type `kind`.
set_projection :: proc(map_: ^Still_Map, kind: string) {
	json_ := fmt.tprintf(`{{"type": "%s"}}`, kind)
	expect_ok(mln_engine.map_set_style_root_property(&map_.map_, "projection", json_))
}

// Sets the data of the GeoJSON source `id` to `geojson_`, tiled in the world
// square of the source's style.
set_geojson :: proc(map_: ^Still_Map, id: string, geojson_: string) {
	data, err := mln_rs.parse_geojson(geojson_)
	expect_ok(err)
	expect_ok(mln_builtins.map_set_geojson_source_data(&map_.map_, id, data))
}

// Draws the map centered on `place` at zoom 0, and returns how many
// points it draws, checking that each is there to within a unit of the
// zoom 0 tile, where a query takes it from.
@(require_results)
points_drawn :: proc(t: ^testing.T, map_: ^Still_Map, loc := #caller_location) -> int {
	tile_unit_in_degrees := 360.0 / f64(mln_style.EXTENT)
	still_map_jump(map_, {center = place(), zoom = 0.0})
	image_destroy(still_map_render(map_))
	view := mln_rs.Rendered_Query_Geometry(
		mln_engine.Rendered_Query_Geometry_Box{min = {0.0, 0.0}, max = {f64(SIDE), f64(SIDE)}},
	)
	options: mln_rs.Rendered_Query_Options
	features := still_map_query(map_, &view, &options)
	defer tile_features_destroy(&features)
	for feature in features {
		geometry, _ := feature.geometry.?
		point, ok := geometry.(geo_types.Point(f64))
		if !testing.expectf(t, feature.geometry != nil && ok, "a point: %v", feature, loc = loc) {
			continue
		}
		longitude, latitude := place().lon, place().lat
		testkit.expect_abs_diff_eq(t, point.coord.x, longitude, epsilon = tile_unit_in_degrees, loc = loc)
		testkit.expect_abs_diff_eq(t, point.coord.y, latitude, epsilon = tile_unit_in_degrees, loc = loc)
	}
	return len(features)
}

// The warning of the GeoJSON source `id` about data that draws nothing. In
// temp memory.
@(require_results)
draws_nothing :: proc(id: string) -> string {
	return strings.concatenate(
		{
			"GeoJSON source has data tiled for another projection and draws nothing; set its data again after changing ",
			"the projection. source_id=",
			id,
		},
		context.temp_allocator,
	)
}

// The warnings so far that name one of the sources `ids`, which no other
// test's warnings name where tests share the process's log. In temp memory.
@(require_results)
warnings_about :: proc(ids: []string) -> []string {
	about := make([dynamic]string, context.temp_allocator)
	for warning in warnings() {
		fields := strings.split(warning, " ", context.temp_allocator)
		names: for id in ids {
			named := strings.concatenate({"source_id=", id}, context.temp_allocator)
			for field in fields {
				if field == named {
					append(&about, warning)
					break names
				}
			}
		}
	}
	return about[:]
}

// Checks that of the sources `ids` those in `silent` warned, once each, that
// they draw nothing.
expect_warnings :: proc(t: ^testing.T, silent: []string, ids: []string, loc := #caller_location) {
	about := warnings_about(ids)
	if !testing.expectf(t, len(about) == len(silent), "%v", about, loc = loc) {
		return
	}
	for id, i in silent {
		testing.expect_value(t, about[i], draws_nothing(id), loc)
	}
}

// A GeoJSON source of a style: its id and its `data`.
Style_Source :: struct {
	id:   string,
	data: string,
}

// The style in the projection of type `projection`, with a circle layer of
// each GeoJSON source `sources`, its id and its `data`. In temp memory.
@(require_results)
style :: proc(projection: string, sources: []Style_Source) -> string {
	source_list := make([]string, len(sources), context.temp_allocator)
	layer_list := make([]string, len(sources), context.temp_allocator)
	for source, i in sources {
		source_list[i] = fmt.tprintf(`"%s": {{"type": "geojson", "data": %s}}`, source.id, source.data)
		layer_list[i] = fmt.tprintf(`{{"id": "%s", "type": "circle", "source": "%s"}}`, source.id, source.id)
	}
	return fmt.tprintf(
		`{{"version": 8, "projection": {{"type": "%s"}}, "sources": {{%s}}, "layers": [%s]}}`,
		projection,
		strings.join(source_list, ",", context.temp_allocator),
		strings.join(layer_list, ",", context.temp_allocator),
	)
}

// A host's data is tiled for another projection than its style's once the
// projection changes after it was set in Mercator, which keeps no GeoJSON
// to tile again.
@(test)
registered_projection_geojson__geojson_tiled_for_another_projection_is_not_drawn :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	id := "tiled-in-mercator"
	map_ := still(style("mercator", {{id, EMPTY}}))
	defer still_map_destroy(&map_)
	set_geojson(&map_, id, POINT)
	set_projection(&map_, "identity")
	testing.expect_value(t, points_drawn(t, &map_), 0)
	testing.expect_value(t, points_drawn(t, &map_), 0)
	expect_warnings(t, {id}, {id})

	// Data built in the projection that the source reports draws.
	set_geojson(&map_, id, POINT)
	testing.expect_value(t, points_drawn(t, &map_), 1)
	expect_warnings(t, {id}, {id})
}

// The style's GeoJSON and a URL's are tiled again; the data set on a
// source isn't kept.
@(test)
registered_projection_geojson__geojson_is_tiled_again_when_the_projection_changes :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	inline_, set, url := "inline-tiled-again", "set-tiled-again", "url-tiled-again"
	map_ := still(style("identity", {{inline_, POINT}, {set, EMPTY}, {url, URL}}))
	defer still_map_destroy(&map_)
	set_geojson(&map_, set, POINT)
	testing.expect_value(t, points_drawn(t, &map_), 3)

	set_projection(&map_, "test:wide-identity")
	testing.expect_value(t, points_drawn(t, &map_), 2)
	set_projection(&map_, "mercator")
	testing.expect_value(t, points_drawn(t, &map_), 2)
	expect_warnings(t, {set}, {inline_, set, url})
}

// GeoJSON from a URL that loads while the projection changes is tiled in
// the new projection.
@(test)
registered_projection_geojson__geojson_from_a_url_is_tiled_in_the_projection_set_while_it_loads :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	id := "url-while-loading"
	map_ := still(style("identity", {{id, URL}}))
	defer still_map_destroy(&map_)
	// The URL's GeoJSON loads and is tiled off the map's thread, which the
	// projection's change can overtake.
	set_projection(&map_, "mercator")
	testing.expect_value(t, points_drawn(t, &map_), 1)
	expect_warnings(t, {}, {id})
}

// GeoJSON set on a source isn't kept in any projection, and its data draws
// again in the projection it was tiled in. The style's GeoJSON is the
// style's own, kept in any projection, so it is tiled again and draws.
@(test)
registered_projection_geojson__geojson_set_on_a_source_is_kept_in_no_projection :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	inline_, set := "style-geojson", "set-on-the-source"
	map_ := still(style("mercator", {{inline_, POINT}, {set, EMPTY}}))
	defer still_map_destroy(&map_)
	set_geojson(&map_, set, POINT)
	testing.expect_value(t, points_drawn(t, &map_), 2)

	set_projection(&map_, "identity")
	testing.expect_value(t, points_drawn(t, &map_), 1)
	set_geojson(&map_, set, POINT)
	testing.expect_value(t, points_drawn(t, &map_), 2)
	set_projection(&map_, "mercator")
	testing.expect_value(t, points_drawn(t, &map_), 1)
	set_projection(&map_, "identity")
	testing.expect_value(t, points_drawn(t, &map_), 2)
	expect_warnings(t, {set, set}, {inline_, set})
}

// A source whose data can't be tiled again warns once, however many times
// the projection changes, and draws again once its data is set again.
@(test)
registered_projection_geojson__geojson_that_cannot_be_tiled_again_warns_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	given, url := "given-in-mercator", "url-in-any-projection"
	map_ := still(style("mercator", {{given, EMPTY}, {url, URL}}))
	defer still_map_destroy(&map_)
	set_geojson(&map_, given, POINT)
	testing.expect_value(t, points_drawn(t, &map_), 2)

	set_projection(&map_, "identity")
	testing.expect_value(t, points_drawn(t, &map_), 1)
	set_projection(&map_, "test:wide-identity")
	testing.expect_value(t, points_drawn(t, &map_), 1)
	expect_warnings(t, {given}, {given, url})

	set_geojson(&map_, given, POINT)
	testing.expect_value(t, points_drawn(t, &map_), 2)
	expect_warnings(t, {given}, {given, url})
}

// `within` and `distance` take a feature's tile coordinates to lng/lat
// through the map's projection, so the point is inside a square around it,
// and near itself, in a registered projection as in Mercator.
@(test)
registered_projection_geojson__geometry_filters_place_features_in_the_projection :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	WITHIN :: `["within", {"type": "Polygon", "coordinates": [[[44, 44], [46, 44], [46, 46], [44, 46], [44, 44]]]}]`
	NEAR :: `["<", ["distance", {"type": "Point", "coordinates": [45, 45]}], 10000]`
	for case_ in ([2][2]string{{"within-a-square", WITHIN}, {"near-itself", NEAR}}) {
		id, filter := case_[0], case_[1]
		map_ := still(
			fmt.tprintf(
				`{{"version": 8, "projection": {{"type": "identity"}},
                "sources": {{"%s": {{"type": "geojson", "data": %s}}}},
                "layers": [{{"id": "%s", "type": "circle", "source": "%s", "filter": %s}}]}}`,
				id,
				POINT,
				id,
				id,
				filter,
			),
		)
		defer still_map_destroy(&map_)
		in_identity := points_drawn(t, &map_)
		testing.expectf(t, in_identity == 1, "%s in the identity: %d", id, in_identity)
		set_projection(&map_, "test:wide-identity")
		in_wide_identity := points_drawn(t, &map_)
		testing.expectf(t, in_wide_identity == 1, "%s in the wide identity: %d", id, in_wide_identity)
		set_projection(&map_, "mercator")
		in_mercator := points_drawn(t, &map_)
		testing.expectf(t, in_mercator == 1, "%s in Mercator: %d", id, in_mercator)
		expect_warnings(t, {}, {id})
	}
}
