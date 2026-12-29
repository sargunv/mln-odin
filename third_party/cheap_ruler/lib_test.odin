#+test
#+private file
package mln_third_party_cheap_ruler

import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

// The names of the units, as the oracle writes them.
@(rodata)
unit_names := [Distance_Unit]string {
	.Kilometers     = "Kilometers",
	.Miles          = "Miles",
	.Nautical_Miles = "NauticalMiles",
	.Meters         = "Meters",
	.Yards          = "Yards",
	.Feet           = "Feet",
	.Inches         = "Inches",
}

// The kind of testdata/cases.tsv row a test checks.
Row_Kind :: enum {
	Ruler,
	Distance,
	Segment,
}

// At most this many mismatches are reported per test.
MAX_REPORTED :: 20

// The f64s of `fields`, parsed from 16 hex digits of their bits; false on a
// malformed field.
parse_bits :: proc(fields: []string, out: []f64) -> bool {
	if len(fields) != len(out) {
		return false
	}
	for field, i in fields {
		if len(field) != 16 {
			return false
		}
		bits := strconv.parse_u64_of_base(field, 16) or_return
		out[i] = transmute(f64)bits
	}
	return true
}

same_bits :: proc(a, b: f64) -> bool {
	return transmute(u64)a == transmute(u64)b
}

// Replays every row of testdata/cases.tsv through this package and compares the
// rows of kind `kind` with the oracle's results bit for bit. `ruler` rows
// always run, as the rows after them measure with their ruler.
check_cases :: proc(t: ^testing.T, kind: Row_Kind) {
	path := testkit.package_file("testdata/cases.tsv")
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return
	}
	text := string(data)
	ruler: Cheap_Ruler
	ruler_name := ""
	have_ruler := false
	checked := 0
	mismatches := 0
	line_no := 0
	for row in strings.split_lines_iterator(&text) {
		line_no += 1
		if row == "" || row[0] == '#' {
			continue
		}
		fields := strings.split(row, "\t", context.temp_allocator)
		bad := false
		switch fields[0] {
		case "ruler":
			if len(fields) != 6 {
				bad = true
				break
			}
			unit: Distance_Unit
			found := false
			for name, u in unit_names {
				if name == fields[2] {
					unit = u
					found = true
				}
			}
			v: [3]f64
			if !found || !parse_bits(fields[3:], v[:]) {
				bad = true
				break
			}
			ruler = cheap_ruler_make(v[0], unit)
			ruler_name = fields[1]
			have_ruler = true
			if kind == .Ruler {
				checked += 1
				if !same_bits(ruler.kx, v[1]) || !same_bits(ruler.ky, v[2]) {
					mismatches += 1
					if mismatches <= MAX_REPORTED {
						testing.expectf(
							t,
							false,
							"%s:%d (%s): kx, ky = %x, %x, want %x, %x",
							path,
							line_no,
							ruler_name,
							transmute(u64)ruler.kx,
							transmute(u64)ruler.ky,
							transmute(u64)v[1],
							transmute(u64)v[2],
						)
					}
				}
			}
		case "distance":
			v: [6]f64
			if !have_ruler || !parse_bits(fields[1:], v[:]) {
				bad = true
				break
			}
			if kind != .Distance {
				continue
			}
			checked += 1
			a := [2]f64{v[0], v[1]}
			b := [2]f64{v[2], v[3]}
			square := cheap_ruler_square_distance(&ruler, a, b)
			distance := cheap_ruler_distance(&ruler, a, b)
			if !same_bits(square, v[4]) || !same_bits(distance, v[5]) {
				mismatches += 1
				if mismatches <= MAX_REPORTED {
					testing.expectf(
						t,
						false,
						"%s:%d (%s): square_distance, distance of %v, %v = %x, %x, want %x, %x",
						path,
						line_no,
						ruler_name,
						a,
						b,
						transmute(u64)square,
						transmute(u64)distance,
						transmute(u64)v[4],
						transmute(u64)v[5],
					)
				}
			}
		case "segment":
			v: [7]f64
			if !have_ruler || !parse_bits(fields[1:], v[:]) {
				bad = true
				break
			}
			if kind != .Segment {
				continue
			}
			checked += 1
			p := [2]f64{v[0], v[1]}
			start := [2]f64{v[2], v[3]}
			end := [2]f64{v[4], v[5]}
			distance := cheap_ruler_point_to_segment_distance(&ruler, p, start, end)
			if !same_bits(distance, v[6]) {
				mismatches += 1
				if mismatches <= MAX_REPORTED {
					testing.expectf(
						t,
						false,
						"%s:%d (%s): point_to_segment_distance of %v, %v, %v = %x, want %x",
						path,
						line_no,
						ruler_name,
						p,
						start,
						end,
						transmute(u64)distance,
						transmute(u64)v[6],
					)
				}
			}
		case:
			bad = true
		}
		if bad {
			testing.expectf(t, false, "%s:%d: malformed row", path, line_no)
			return
		}
	}
	testing.expectf(t, mismatches == 0, "%d of %d rows differ from cheap-ruler", mismatches, checked)
	testing.expectf(t, checked > 0, "no %v rows in %s", kind, path)
}

@(test)
port__lib__rulers_match_cheap_ruler :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_cases(t, .Ruler)
}

@(test)
port__lib__distances_match_cheap_ruler :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_cases(t, .Distance)
}

@(test)
port__lib__segment_distances_match_cheap_ruler :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_cases(t, .Segment)
}

CR_LATITUDE :: 32.8351

fixtures_ruler_km :: proc() -> Cheap_Ruler {
	return cheap_ruler_make(CR_LATITUDE, .Kilometers)
}

fixtures_ruler_miles :: proc() -> Cheap_Ruler {
	return cheap_ruler_make(CR_LATITUDE, .Miles)
}

// The relative error of `actual` against `expected` is at most `max_err`.
assert_eq_err :: proc(t: ^testing.T, actual, expected, max_err: f64, note := "", loc := #caller_location) {
	// Add a negligible fraction to make sure we
	// don't divide by zero.
	error := math.abs((actual - expected) / (expected + 0.000001 if expected == 0.0 else expected))
	testing.expectf(
		t,
		error <= max_err,
		"assertion failed: `(left !== right)` (left: `%v`, right: `%v`, expected error: `%v`, real error: `%v`)%s%s",
		actual,
		expected,
		max_err,
		error,
		" - " if len(note) > 0 else "",
		note,
		loc = loc,
	)
}

// The points and distances of testdata/fixtures.tsv, in temp memory; ok false
// after failing the test.
read_fixtures :: proc(t: ^testing.T) -> (points: [][2]f64, distances: []f64, ok: bool) {
	path := testkit.package_file("testdata/fixtures.tsv")
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return
	}
	point_list := make([dynamic][2]f64, context.temp_allocator)
	distance_list := make([dynamic]f64, context.temp_allocator)
	text := string(data)
	line_no := 0
	for row in strings.split_lines_iterator(&text) {
		line_no += 1
		if row == "" || row[0] == '#' {
			continue
		}
		fields := strings.split(row, "\t", context.temp_allocator)
		bad := false
		switch fields[0] {
		case "point":
			v: [2]f64
			bad = !parse_bits(fields[1:], v[:])
			append(&point_list, v)
		case "turf_distance":
			v: [1]f64
			bad = !parse_bits(fields[1:], v[:])
			append(&distance_list, v[0])
		case:
			bad = true
		}
		if bad {
			testing.expectf(t, false, "%s:%d: malformed row", path, line_no)
			return
		}
	}
	if !testing.expectf(t, len(point_list) > 1, "no points in %s", path) {
		return
	}
	return point_list[:], distance_list[:], true
}

@(test)
port__lib__cheap_ruler__test_distance :: proc(t: ^testing.T) {
	testkit.begin(t)
	points, distances, ok := read_fixtures(t)
	if !ok {
		return
	}
	ruler := fixtures_ruler_km()

	for i in 0 ..< len(points) - 1 {
		if !testing.expectf(t, i < len(distances), "turf::DISTANCE has no entry %d", i) {
			return
		}
		expected := distances[i]
		actual := cheap_ruler_distance(&ruler, points[i], points[i + 1])

		assert_eq_err(t, expected, actual, 0.003)
	}
}

@(test)
port__lib__cheap_ruler__test_distance_over_dateline :: proc(t: ^testing.T) {
	testkit.begin(t)
	ruler := fixtures_ruler_km()

	p0 := [2]f64{179.9, 32.7}
	p1 := [2]f64{-179.9, 32.9}

	actual := cheap_ruler_distance(&ruler, p0, p1)

	assert_eq_err(t, 29.05, actual, 0.001, "Distance over dateline within 0.1%")
}

@(test)
port__lib__cheap_ruler__test_distance_miles :: proc(t: ^testing.T) {
	testkit.begin(t)
	ruler := fixtures_ruler_km()
	ruler_miles := fixtures_ruler_miles()

	p1 := [2]f64{30.5, 32.8351}
	p2 := [2]f64{30.51, 32.8451}

	d := cheap_ruler_distance(&ruler, p1, p2)
	d2 := cheap_ruler_distance(&ruler_miles, p1, p2)

	assert_eq_err(t, 1.609344, d / d2, 1e-12)
}

@(test)
port__lib__cheap_ruler__test_point_to_segment_distance :: proc(t: ^testing.T) {
	testkit.begin(t)
	ruler := fixtures_ruler_km()

	p := [2]f64{-77.034076, 38.882017}
	p0 := [2]f64{-77.031669, 38.878605}
	p1 := [2]f64{-77.029609, 38.881946}

	distance := cheap_ruler_point_to_segment_distance(&ruler, p, p0, p1)

	assert_eq_err(t, 0.37461484020420416, distance, 1e-6)
}

@(test)
port__lib__cheap_ruler__distance :: proc(t: ^testing.T) {
	testkit.begin(t)
	cr := cheap_ruler_make(44.7192003, .Meters)
	dist := cheap_ruler_distance(&cr, {14.8901816, 44.7209699}, {14.8905188, 44.7209699})
	testing.expect(t, dist < 38.0)
}
