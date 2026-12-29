#+test
#+private file
package mln_plugins_projections

// The `port__*` tests also cover the package's other files: golden tests
// (testdata/README.md), and tests of `register` and of who owns a planar
// plugin's name.

import "core:c/libc"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import "mln:support/testkit"

// One `(LatLng, CrsPoint)` pair of `PROJ`.
Proj_Entry :: struct {
	lat_lng: mln_plugin.Lat_Lng,
	point:   mln_plugin.Crs_Point,
}

// (latitude, longitude) in degrees and (x, y) in meters, as PROJ 9.9.0
// converts them between EPSG:4326 and EPSG:3413 with `cs2cs`.
PROJ :: [17]Proj_Entry {
	{{90.0, 0.0}, {0.0, 0.0}},
	{{70.0, -45.0}, {0.0, -2_187_927.649_279_021}},
	{{78.0, -40.0}, {113_695.402_766_497, -1_299_544.400_204_582}},
	{{64.18, -51.72}, {-332_729.077_184_709, -2_823_880.458_853_276}},
	{{78.22, 15.63}, {1_115_855.845_659_671, -627_982.919_287_297}},
	{{60.0, 135.0}, {0.0, 3_323_160.270_641_002}},
	{{45.0, 45.0}, {5_131_675.567_848_917, 0.0}},
	{{30.0, -120.0}, {-6_899_449.069_545_792, -1_848_701.806_404_458}},
	{{0.0, -90.0}, {-8_718_901.806_961_387, -8_718_901.806_961_39}},
	{{-45.0, 100.0}, {16_993_611.228_176_09, 24_269_392.002_870_087}},
	{{38.807_151_293_313, -180.0}, {-4_194_304.0, 4_194_304.0}},
	{{38.807_151_293_313, 90.0}, {4_194_304.0, 4_194_304.0}},
	{{38.807_151_293_313, -90.0}, {-4_194_304.0, -4_194_304.0}},
	{{38.807_151_293_313, 0.0}, {4_194_304.0, -4_194_304.0}},
	{{52.613_210_675_815, -45.0}, {0.0, -4_194_304.0}},
	{{69.568_765_756_559, 108.434_948_822_922}, {1_000_000.0, 2_000_000.0}},
	{{63.547_536_372_521, -104.036_243_467_926}, {-2_500_000.0, -1_500_000.0}},
}

METERS :: f64(1e-4)
DEGREES :: f64(1e-9)

meters_apart :: proc(a, b: mln_plugin.Crs_Point) -> f64 {
	return libc.hypot(a.x - b.x, a.y - b.y)
}

degrees_apart :: proc(a, b: mln_plugin.Lat_Lng) -> f64 {
	longitude := support.rem_euclid(a.longitude - b.longitude + 180.0, 360.0) - 180.0
	return libc.hypot(longitude * math.cos(math.to_radians(a.latitude)), a.latitude - b.latitude)
}

@(test)
epsg3413__tests__converts_as_proj_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	plugin := epsg3413_plugin_make()
	for entry in PROJ {
		coord, position := entry.lat_lng, entry.point
		forward, forward_ok := epsg3413_plugin_forward(&plugin, coord)
		if !testing.expect(t, forward_ok, "in domain") do return
		testing.expectf(t, meters_apart(forward, position) < METERS, "%v -> %v, PROJ %v", coord, forward, position)
		inverse, inverse_ok := epsg3413_plugin_inverse(&plugin, position)
		if !testing.expect(t, inverse_ok, "in domain") do return
		testing.expectf(t, degrees_apart(inverse, coord) < DEGREES, "%v -> %v, PROJ %v", position, inverse, coord)
	}
}

@(test)
epsg3413__tests__round_trips :: proc(t: ^testing.T) {
	testkit.begin(t)
	plugin := epsg3413_plugin_make()
	for lat_step in -17 ..= 18 {
		latitude := f64(lat_step) * 5.0
		for lng_step in -12 ..< 12 {
			longitude := f64(lng_step) * 15.0
			coord := mln_plugin.Lat_Lng{latitude, longitude}
			forward, forward_ok := epsg3413_plugin_forward(&plugin, coord)
			if !testing.expect(t, forward_ok, "forward") do return
			back, back_ok := epsg3413_plugin_inverse(&plugin, forward)
			if !testing.expect(t, back_ok, "inverse") do return
			testing.expectf(t, degrees_apart(back, coord) < DEGREES, "%v -> %v", coord, back)
		}
	}
	for x_step in -16 ..= 16 {
		x := f64(x_step) * 500_000.0
		for y_step in -16 ..= 16 {
			y := f64(y_step) * 500_000.0
			pt := mln_plugin.Crs_Point{x, y}
			inverse, inverse_ok := epsg3413_plugin_inverse(&plugin, pt)
			if !testing.expect(t, inverse_ok, "inverse") do return
			back, back_ok := epsg3413_plugin_forward(&plugin, inverse)
			if !testing.expect(t, back_ok, "forward") do return
			testing.expectf(t, meters_apart(back, pt) < METERS, "%v -> %v", pt, back)
		}
	}
}

@(test)
epsg3413__tests__rejects_south_pole_and_non_finite :: proc(t: ^testing.T) {
	testkit.begin(t)
	plugin := epsg3413_plugin_make()
	testing.expect(t, testkit.maybe(epsg3413_plugin_forward(&plugin, mln_plugin.Lat_Lng{-90.0, 0.0})) == nil)
	testing.expect(t, testkit.maybe(epsg3413_plugin_forward(&plugin, mln_plugin.Lat_Lng{-90.5, 0.0})) == nil)
	testing.expect(t, testkit.maybe(epsg3413_plugin_forward(&plugin, mln_plugin.Lat_Lng{90.5, 0.0})) == nil)
	testing.expect(t, testkit.maybe(epsg3413_plugin_forward(&plugin, mln_plugin.Lat_Lng{math.nan_f64(), 10.0})) == nil)
	testing.expect(t, testkit.maybe(epsg3413_plugin_forward(&plugin, mln_plugin.Lat_Lng{45.0, math.nan_f64()})) == nil)
	testing.expect(
		t,
		testkit.maybe(epsg3413_plugin_inverse(&plugin, mln_plugin.Crs_Point{math.nan_f64(), 0.0})) == nil,
	)
}

// At most this many mismatches are reported per test.
MAX_REPORTED :: 10

// Reads the float a golden field writes as its bits.
golden_f64 :: proc(field: string) -> f64 {
	bits, ok := strconv.parse_u64_of_base(field, 16)
	assert(ok, "a golden field is not a float's bits")
	return transmute(f64)bits
}

// Whether `value` is the float `field` writes, by its bits, every NaN equal to
// every NaN.
golden_equal :: proc(value: f64, field: string) -> bool {
	expected := golden_f64(field)
	return transmute(u64)value == transmute(u64)expected || value != value && expected != expected
}

// The lines of testdata/projections.txt, in temp memory. Fails the test, and
// returns none, when it can't be read.
golden_lines :: proc(t: ^testing.T) -> []string {
	path := testkit.package_file("testdata/projections.txt")
	data, err := os.read_entire_file(path, context.temp_allocator)
	if !testing.expectf(t, err == nil, "%s: %v", path, err) do return nil
	return strings.split(string(data), "\n", context.temp_allocator)
}

// Replays the rows of testdata/projections.txt about the plugin `id` through
// `table`.
golden_replay :: proc(t: ^testing.T, id: string, plugin: ^$P, table: ^mln_plugin.Projection_Plugin_Type(P)) {
	rows: [3]int
	reported := 0
	for line in golden_lines(t) {
		row := strings.split(line, " ", context.temp_allocator)
		if len(row) < 3 || row[1] != id do continue
		matches: bool
		switch row[0] {
		case "D":
			rows[0] += 1
			desc := table.desc(plugin)
			numbers := [10]f64 {
				desc.tile_matrix_set.origin.x,
				desc.tile_matrix_set.origin.y,
				desc.tile_matrix_set.extent_at_zoom0,
				desc.valid_bounds.min.x,
				desc.valid_bounds.min.y,
				desc.valid_bounds.max.x,
				desc.valid_bounds.max.y,
				desc.latitude_range[0],
				desc.latitude_range[1],
				desc.meters_per_unit,
			}
			matches = desc.name == row[2] && desc.wraps == (row[13] == "true")
			for number, i in numbers {
				matches &&= golden_equal(number, row[3 + i])
			}
			switch metric in desc.distance_metric {
			case mln_plugin.Distance_Metric_Spherical:
				matches &&= row[14] != "-" && golden_equal(metric.radius_m, row[14])
			case mln_plugin.Distance_Metric_Planar:
				matches &&= row[14] == "-"
			}
		case "F":
			rows[1] += 1
			coord := mln_plugin.Lat_Lng{golden_f64(row[2]), golden_f64(row[3])}
			if point, ok := table.forward(plugin, coord); ok {
				matches = row[4] != "-" && golden_equal(point.x, row[4]) && golden_equal(point.y, row[5])
			} else {
				matches = row[4] == "-"
			}
		case "I":
			rows[2] += 1
			point := mln_plugin.Crs_Point{golden_f64(row[2]), golden_f64(row[3])}
			if coord, ok := table.inverse(plugin, point); ok {
				matches =
					row[4] != "-" && golden_equal(coord.latitude, row[4]) && golden_equal(coord.longitude, row[5])
			} else {
				matches = row[4] == "-"
			}
		}
		if !matches && reported < MAX_REPORTED {
			reported += 1
			testing.expectf(t, false, "mismatch: %s", line)
		}
	}
	testing.expectf(t, rows[0] == 1 && rows[1] > 0 && rows[2] > 0, "%s: rows %v", id, rows)
	// A batch is converted pair by pair.
	testing.expect(t, table.forward_batch == nil && table.inverse_batch == nil)
}

@(test)
port__epsg3413__golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	plugin := epsg3413_plugin_make()
	testing.expect_value(t, epsg3413_plugin_default(), plugin)
	constants := 0
	for line in golden_lines(t) {
		row := strings.split(line, " ", context.temp_allocator)
		if row[0] != "C" do continue
		constants += 1
		testing.expect(t, golden_equal(plugin.eccentricity, row[1]), "eccentricity")
		testing.expect(t, golden_equal(plugin.rho_per_t, row[2]), "rho_per_t")
		for term, i in plugin.series {
			testing.expectf(t, golden_equal(term, row[3 + i]), "series[%d]", i)
		}
	}
	testing.expect_value(t, constants, 1)
	golden_replay(t, "3413", &plugin, &epsg3413_plugin_type)
}

@(test)
port__epsg4326__golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	plugin := Epsg4326_Plugin{}
	golden_replay(t, "4326", &plugin, &epsg4326_plugin_type)
}

@(test)
port__planar__golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay :: proc(t: ^testing.T, id: string, plugin: Planar_Plugin) {
		plugin := plugin
		defer planar_plugin_destroy(&plugin)
		golden_replay(t, id, &plugin, &planar_plugin_type)
	}
	replay(t, "wide", planar_plugin_make(200.0, 100.0))
	tall := planar_plugin_with_bounds({{-1000.5, 20.25}, {33.3, 4711.7}})
	replay(t, "tall", planar_plugin_meters_per_unit(planar_plugin_name(tall, "acme:floor-plan"), 0.3048))
	replay(t, "empty", planar_plugin_make(0.0, 0.0))
	replay(t, "nan", planar_plugin_make(math.nan_f64(), 10.0))
	replay(t, "nan2", planar_plugin_make(10.0, math.nan_f64()))
	replay(t, "inverted", planar_plugin_with_bounds({{10.0, 7.0}, {-3.0, 2.0}}))
	replay(t, "huge", planar_plugin_with_bounds({{1.5e308, 1.0e308}, {1.7e308, 1.75e308}}))
}

// The plugin copies the name it is given, each copy of the plugin has its own,
// and the test's allocator reports a name that is leaked or freed twice.
@(test)
port__planar__owns_its_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	name := [?]u8{'a', ':', 'b'}
	plugin := planar_plugin_name(planar_plugin_make(2.0, 1.0), string(name[:]))
	defer planar_plugin_destroy(&plugin)
	name = {}
	testing.expect_value(t, plugin.name, "a:b")
	plugin = planar_plugin_name(plugin, plugin.name[2:]) // of the name it replaces
	testing.expect_value(t, plugin.name, "b")

	copy_ := planar_plugin_clone(&plugin)
	testing.expect(t, raw_data(copy_.name) != raw_data(plugin.name))
	testing.expect(t, copy_ == plugin)
	planar_plugin_destroy(&copy_)
	testing.expect(t, copy_ == {})
	planar_plugin_destroy(&copy_)
	testing.expect_value(t, plugin.name, "b")

	// The table's `destroy` slot is the plugin's drop.
	boxed := planar_plugin_clone(&plugin)
	planar_plugin_type.destroy(&boxed)
	testing.expect(t, boxed == {})

	// A plugin frees its name with the allocator it was made with: the test's
	// allocator reports a free of temp memory.
	temp := planar_plugin_clone(&plugin, context.temp_allocator)
	temp = planar_plugin_name(temp, "c:d")
	planar_plugin_destroy(&temp)
	temp = planar_plugin_make(2.0, 1.0, context.temp_allocator)
	planar_plugin_destroy(&temp)
}

// A registrar that records the names of the projections it is given, and
// refuses the one at index `refuse`.
Recording_Registrar :: struct {
	plugin_registrar: mln_plugin.Plugin_Registrar,
	names:            [4]string,
	count:            int,
	refuse:           int,
}

recording_registrar_vtable := mln_plugin.Plugin_Registrar_VTable {
	add_projection_plugin = proc(
		registrar: ^mln_plugin.Plugin_Registrar,
		plugin: support.Erased,
		table: ^mln_plugin.Projection_Plugin_Type(struct {}),
	) -> (
		err: mln_plugin.Error,
	) {
		self := container_of(registrar, Recording_Registrar, "plugin_registrar")
		plugin := plugin
		defer support.erased_destroy(&plugin)
		// The built-in plugins' names are constants, so they outlive the plugin.
		self.names[self.count] = table.desc((^struct{})(plugin.ptr)).name
		self.count += 1
		if self.count - 1 == self.refuse {
			return mln_plugin.error_make(.Already_Exists, "refused")
		}
		return nil
	},
}

@(test)
port__lib__registers_both_projections_and_stops_at_the_first_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	run :: proc(refuse: int) -> (self: Recording_Registrar, err: mln_plugin.Error) {
		self = {
			plugin_registrar = {vtable = &recording_registrar_vtable},
			refuse = refuse,
		}
		err = register(&self.plugin_registrar)
		return self, err
	}
	all, err := run(-1)
	testing.expect(t, err == nil)
	testing.expect_value(t, all.names, [4]string{EPSG_3413_NAME, EPSG_4326_NAME, "", ""})
	first, first_err := run(0)
	testing.expect(t, first_err != nil)
	testing.expect_value(t, first.count, 1)
	second, second_err := run(1)
	testing.expect(t, second_err != nil)
	testing.expect_value(t, second.count, 2)
}
