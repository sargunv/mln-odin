#+test
#+private file
package mln_builtins

// feature: bench
@(require) import "base:runtime"
@(require) import "core:math/linalg"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
// feature: bench
@(require) import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
// feature: bench

// The helpers are outside the `when` below, where Odin rejects a file's
// declaration of a name that another file declares for the package.

// The tile that the cut ones are cut from.
ANCESTOR :: mln_style.Canonical_Tile_ID {
	z = 14,
	x = 100,
	y = 200,
}

// An error ends the test with its text.
expect_ok :: proc(t: ^testing.T, err: mln_style.Error, what: string, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, strings.concatenate({what, ": ", err.message}, context.temp_allocator), loc)
	}
}

// Free it with `mln_style.style_destroy`.
style :: proc(t: ^testing.T, registry_: ^mln_engine.Registry) -> mln_style.Style {
	icon :: proc(placement: string) -> string {
		return strings.concatenate(
			{
				`{"icon-image": "marker", "icon-allow-overlap": true, "icon-ignore-placement": true,`,
				` "text-field": ["get", "name"], "text-font": ["Test"], "text-allow-overlap": true,`,
				` "text-ignore-placement": true, "symbol-placement": "`,
				placement,
				`", "symbol-spacing": 120}`,
			},
			context.temp_allocator,
		)
	}
	layer :: proc(id, placement, kind: string) -> string {
		return strings.concatenate(
			{
				`{"id": "`,
				id,
				`", "type": "symbol", "source": "source", "layout": `,
				icon(placement),
				`, "filter": ["==", ["geometry-type"], "`,
				kind,
				`"]}`,
			},
			context.temp_allocator,
		)
	}
	json_ := strings.concatenate(
		{
			`{"version": 8, "glyphs": "local://glyphs/{fontstack}/{range}.pbf",`,
			` "sources": {"source": {"type": "vector", "tiles": ["tiles"], "maxzoom": 14}}, "layers": [`,
			layer("line", "line", "LineString"),
			`, `,
			layer("line-center", "line-center", "LineString"),
			`, `,
			layer("polygon", "point", "Polygon"),
			`, {"id": "primary", "type": "symbol", "source": "source", "layout": `,
			icon("line"),
			`, "filter": ["==", ["get", "class"], "primary"]}]}`,
		},
		context.temp_allocator,
	)
	style, err := mln_style.style_from_json(registry_.style, json_)
	expect_ok(t, err, "the style")
	pixels := mln_style.bitmap_image_make(mln_style.Premultiplied, {16, 16})
	marker, marker_err := mln_style.style_image_make(
		strings.clone("marker"),
		pixels,
		1.0,
		false,
		{},
		{},
		nil,
		nil,
		nil,
	)
	expect_ok(t, marker_err, "the marker")
	expect_ok(
		t,
		mln_style.style_apply(&style, support.arc_create(marker, mln_style.style_image_destroy)),
		"the marker in the style",
	)
	return style
}

// A z14 tile's features, all named alike: a winding line across the
// tile, two short lines side by side, a polygon over a few of the
// tiles cut from it at z16, and a road in pieces. Free it with
// `mln_engine.tile_tile_data_destroy`.
ancestor :: proc() -> mln_engine.Tile_Tile_Data {
	insert :: proc(properties: ^mln_style.Property_Map, key, value: string) {
		mln_style.sorted_map_insert(
			properties,
			strings.clone(key, properties.allocator),
			mln_style.Feature_Value(strings.clone(value, properties.allocator)),
		)
	}
	// `class` "" is none. Takes ownership of `geometry`.
	feature :: proc(geometry: geo_types.Geometry(i16), class := "") -> mln_engine.Geo_Json_Feature {
		properties := mln_style.value_object_make(context.allocator)
		insert(&properties, "name", "ab")
		if class != "" {
			insert(&properties, "class", class)
		}
		return {
			geometry = geometry,
			properties = mln_style.shared_property_map_create(properties),
			id = mln_style.Identifier_Null{},
			destroy_p = mln_style.shared_property_map_release,
		}
	}
	line := geo_types.line_string_from_iter(
		[][2]i16{{-100, 700}, {2500, 1500}, {3100, 4100}, {5900, 3900}, {8300, 7600}},
	)
	polygon := geo_types.polygon_make(
		geo_types.line_string_from_iter([][2]i16{{1000, 5000}, {3500, 4600}, {3900, 7700}, {900, 7400}, {1000, 5000}}),
		nil,
	)
	short :: proc(y: i16) -> geo_types.Geometry(i16) {
		return geo_types.line_string_from_iter([][2]i16{{6000, y}, {7000, y}})
	}
	piece :: proc(points: [][2]i16) -> mln_engine.Geo_Json_Feature {
		return feature(geo_types.line_string_from_iter(points))
	}
	classed :: proc(class: string, points: [][2]i16) -> mln_engine.Geo_Json_Feature {
		return feature(geo_types.line_string_from_iter(points), class)
	}
	return mln_engine.shared_geo_json_features_create(
		slice.clone_to_dynamic(
			[]mln_engine.Geo_Json_Feature {
				feature(line),
				feature(short(1000)),
				feature(short(1100)),
				feature(polygon),
				// A road in three pieces, the last joining the first two: a cut
				// tile that only the first reaches merges the others into the
				// second.
				piece({{5000, 6000}, {3000, 6000}}),
				piece({{6000, 6000}, {5500, 6000}}),
				piece({{5500, 6000}, {5000, 6000}}),
				// A primary road that a road of another class leads into.
				classed("secondary", {{1000, 7000}, {3000, 7000}}),
				classed("primary", {{3000, 7000}, {5000, 7000}}),
			},
		),
	)
}

when mln_engine.FEATURE_BENCH {
	// The anchors and angles of `layer`'s symbols in `data`, tile `tile`
	// shown at zoom 16. Free them with `delete`.
	anchors :: proc(
		t: ^testing.T,
		registry_: ^mln_engine.Registry,
		style: ^mln_style.Style,
		layer: string,
		tile: mln_style.Canonical_Tile_ID,
		data: ^mln_engine.Tile_Tile_Data,
	) -> []Anchor {
		glyphs, glyphs_ok := testkit.read_crate_file(
			t,
			"crates/core/builtins",
			"testdata/test/fixtures/resources/glyphs.pbf",
		)
		if !glyphs_ok {
			testing.fail_now(t, "the glyphs")
		}
		defer delete(glyphs)
		every_layer :: proc(type_name: string) -> bool {
			return true
		}
		load :: proc(url: string, allocator: runtime.Allocator, glyphs: ^[]u8) -> (pbf: [dynamic]u8, ok: bool) {
			return slice.clone_to_dynamic(glyphs^, allocator), true
		}
		layout, err := mln_engine.tile_layout_overscaled(
			registry_,
			style,
			"source",
			every_layer,
			tile.z,
			tile.x,
			tile.y,
			16,
			data,
			load,
			&glyphs,
		)
		expect_ok(t, err, "a layout")
		defer mln_engine.tile_layout_destroy(&layout)
		laid_out, run_err := mln_engine.tile_layout_run(&layout, mln_engine.tile_tile_data_clone(data))
		expect_ok(t, run_err, "the layout's buckets")
		defer mln_engine.laid_out_destroy(&laid_out)
		found := make([dynamic]Anchor)
		if bucket := mln_engine.laid_out_bucket(&laid_out, Symbol_Bucket, layer); bucket != nil {
			for symbol in bucket.symbol_instances {
				append(&found, symbol.anchor)
			}
		}
		return found[:]
	}

	@(test)
	layers__symbol__layout__instances__tests__the_tiles_cut_from_a_tile_lay_out_its_labels_that_fall_in_them :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		registry_ := registry()
		defer support.arc_release(registry_)
		style_ := style(t, registry_)
		defer mln_style.style_destroy(&style_)
		data := ancestor()
		defer mln_engine.tile_tile_data_destroy(&data)
		ancestor_ := support.arc_create(
			mln_engine.ancestor_make(mln_engine.tile_tile_data_clone(&data)),
			mln_engine.ancestor_destroy,
		)
		defer support.arc_release(ancestor_)
		z, x, y := ANCESTOR.z, ANCESTOR.x, ANCESTOR.y
		Placed :: struct {
			point: [2]f32,
			angle: f32,
		}
		order :: proc(a, b: Placed) -> slice.Ordering {
			by_x := support.total_cmp(a.point.x, b.point.x)
			return by_x if by_x != .Equal else support.total_cmp(a.point.y, b.point.y)
		}
		for layer in ([]string{"line", "line-center", "polygon", "primary"}) {
			// Where the z14 tile's labels fall in the z16 tiles cut from it.
			expected := make([dynamic]Placed)
			defer delete(expected)
			whole := anchors(t, registry_, &style_, layer, ANCESTOR, &data)
			defer delete(whole, context.allocator)
			for anchor in whole {
				append(&expected, Placed{anchor.point * 4.0, anchor.angle})
			}
			found := make([dynamic]Placed)
			defer delete(found)
			for dx in u32(0) ..< 4 {
				for dy in u32(0) ..< 4 {
					tile := mln_style.canonical_tile_id_make(z + 2, x * 4 + dx, y * 4 + dy)
					cut, cut_ok := mln_engine.cut_of(tile, z)
					if !cut_ok {
						testing.fail_now(t, "a cut")
					}
					cut_data := mln_engine.Tile_Tile_Data(
						support.arc_create(
							mln_engine.cut_data_make(support.arc_clone(ancestor_), cut),
							mln_engine.cut_data_destroy,
						),
					)
					defer mln_engine.tile_tile_data_destroy(&cut_data)
					origin := [2]f32{f32(dx), f32(dy)} * f32(mln_style.EXTENT)
					cut_anchors := anchors(t, registry_, &style_, layer, tile, &cut_data)
					defer delete(cut_anchors, context.allocator)
					for anchor in cut_anchors {
						append(&found, Placed{anchor.point + origin, anchor.angle})
					}
				}
			}
			testing.expectf(t, len(expected) != 0, "%s has labels", layer)
			slice.sort_by_cmp(expected[:], order)
			slice.sort_by_cmp(found[:], order)
			if !testing.expectf(t, len(found) == len(expected), "%s: %v for %v", layer, found, expected) {
				return
			}
			for placed, i in found {
				// The z14 layout rounds its anchors to its units, four of
				// the cut tiles'.
				testing.expectf(
					t,
					linalg.distance(placed.point, expected[i].point) <= 3.0,
					"%s: %v for %v",
					layer,
					placed.point,
					expected[i].point,
				)
				testing.expectf(
					t,
					abs(placed.angle - expected[i].angle) < 1e-3,
					"%s: %v for %v",
					layer,
					placed.angle,
					expected[i].angle,
				)
			}
		}
	}
}
