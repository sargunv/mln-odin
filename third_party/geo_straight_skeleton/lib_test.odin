#+test
#+private file
package mln_third_party_geo_straight_skeleton

import "core:fmt"
import "core:log"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"

// At most this many mismatching cases are reported per test.
MAX_REPORTED :: 20

// The cases that have other faces, or a vertex further away than a rounding, with the
// sines of another C library, where the crate has the port's bit for bit.
ROUNDED_CASES := []string {
	"properties/constant_width_strips/9",
	"properties/constant_width_strips/14",
	"properties/constant_width_strips/18",
	"properties/constant_width_strips/22",
	"properties/constant_width_strips/28",
	"shape/2515",
	"shape/10730",
	"shape/47820",
}

// The f64 of a field of 16 hex digits of its bits.
parse_bits :: proc(field: string) -> (value: f64, ok: bool) {
	if len(field) != 16 {
		return
	}
	bits := strconv.parse_u64_of_base(field, 16) or_return
	return transmute(f64)bits, true
}

parse_int :: proc(field: string) -> (value: int, ok: bool) {
	return strconv.parse_int(field, 10)
}

same_bits :: proc(a, b: f64) -> bool {
	return testkit.golden_float(a, b)
}

// The error an `error` row names: the variant's name, then its fields.
expected_error :: proc(fields: []string) -> (err: Skeleton_Error, ok: bool) {
	if len(fields) == 0 {
		return
	}
	v: [4]int
	n := len(fields) - 1
	if n > len(v) {
		return
	}
	for i in 0 ..< n {
		v[i] = parse_int(fields[i + 1]) or_return
	}
	switch fields[0] {
	case "EmptyInput":
		return Skeleton_Error_Empty_Input{}, n == 0
	case "TooFewVertices":
		return Skeleton_Error_Too_Few_Vertices{ring = v[0]}, n == 1
	case "NonFinite":
		return Skeleton_Error_Non_Finite{ring = v[0], index = v[1]}, n == 2
	case "ZeroArea":
		return Skeleton_Error_Zero_Area{ring = v[0]}, n == 1
	case "SelfIntersection":
		return Skeleton_Error_Self_Intersection{ring_a = v[0], edge_a = v[1], ring_b = v[2], edge_b = v[3]}, n == 4
	case "HoleOutside":
		return Skeleton_Error_Hole_Outside{ring = v[0]}, n == 1
	case "NestedHole":
		return Skeleton_Error_Nested_Hole{ring = v[0], outer = v[1]}, n == 2
	case "Numerical":
		return Skeleton_Error_Numerical{}, n == 0
	}
	return
}

// One case of a golden file while it is read.
Golden_Case :: struct {
	name:     string,
	line:     int,
	rings:    [dynamic][dynamic][2]f64,
	built:    bool,
	skeleton: Skeleton,
	err:      Skeleton_Error,
	arcs:     []Skeleton_Arcs_Result,
	vertex:   int, // vertex rows seen
	face:     int, // face rows seen
	arc:      int, // arc rows seen
	same:     int, // same rows seen
	problem:  string, // the first difference, in temp memory
}

golden_case_reset :: proc(gc: ^Golden_Case) {
	for r in gc.rings {
		delete(r)
	}
	delete(gc.rings)
	skeleton_destroy(&gc.skeleton)
	delete(gc.arcs, context.allocator)
	gc^ = {}
}

golden_case_fail :: proc(gc: ^Golden_Case, format: string, args: ..any) {
	if gc.problem == "" {
		gc.problem = fmt.tprintf(format, ..args)
	}
}

// Replays every case of the golden file `file` whose name starts with `prefix`
// through `skeleton_build` and compares the result with the oracle's: the same
// error, or the same vertices bit for bit, the same faces, the same arcs and
// the same `same`.
check_goldens :: proc(t: ^testing.T, prefix: string, file := "testdata/cases.tsv") {
	path := testkit.package_file(file)
	data, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(read_err))
		return
	}
	defer delete(data)
	text := string(data)
	gc: Golden_Case
	defer golden_case_reset(&gc)
	active := false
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
		case "case":
			golden_case_reset(&gc)
			active = len(fields) == 2 && strings.has_prefix(fields[1], prefix)
			gc.name = fields[1] if len(fields) == 2 else ""
			if active && !testkit.GOLDEN_BITS && slice.contains(ROUNDED_CASES, gc.name) {
				log.infof("skipping %s: the last bits of macOS's sines decide its faces", gc.name)
				active = false
			}
			gc.line = line_no
			if len(fields) != 2 {
				bad = true
			}
		case "ring":
			if !active {
				continue
			}
			if len(fields) % 2 != 1 {
				bad = true
				break
			}
			r := make([dynamic][2]f64, (len(fields) - 1) / 2)
			append(&gc.rings, r)
			for &p, i in r {
				x, ok_x := parse_bits(fields[1 + 2 * i])
				y, ok_y := parse_bits(fields[2 + 2 * i])
				if !ok_x || !ok_y {
					bad = true
					break
				}
				p = {x, y}
			}
		case "ok":
			if !active {
				continue
			}
			if len(fields) != 4 {
				bad = true
				break
			}
			nv, ok_v := parse_int(fields[1])
			nf, ok_f := parse_int(fields[2])
			na, ok_a := parse_int(fields[3])
			if !ok_v || !ok_f || !ok_a {
				bad = true
				break
			}
			gc.skeleton, gc.err = skeleton_build(gc.rings[:])
			gc.built = true
			if gc.err != nil {
				golden_case_fail(&gc, "error %v, want a skeleton", gc.err)
				break
			}
			gc.arcs = skeleton_arcs(&gc.skeleton)
			if len(gc.skeleton.vertices) != nv || len(gc.skeleton.faces) != nf || len(gc.arcs) != na {
				golden_case_fail(
					&gc,
					"%d vertices, %d faces, %d arcs, want %d, %d, %d",
					len(gc.skeleton.vertices),
					len(gc.skeleton.faces),
					len(gc.arcs),
					nv,
					nf,
					na,
				)
			}
		case "error":
			if !active {
				continue
			}
			want, ok := expected_error(fields[1:])
			if !ok {
				bad = true
				break
			}
			gc.skeleton, gc.err = skeleton_build(gc.rings[:])
			gc.built = true
			if gc.err != want {
				golden_case_fail(&gc, "error %v, want %v", gc.err, want)
			}
		case "vertex":
			if !active {
				continue
			}
			if len(fields) != 4 {
				bad = true
				break
			}
			want: [3]f64
			for i in 0 ..< 3 {
				ok: bool
				want[i], ok = parse_bits(fields[1 + i])
				if !ok {
					bad = true
				}
			}
			k := gc.vertex
			gc.vertex += 1
			if gc.err != nil || k >= len(gc.skeleton.vertices) {
				break
			}
			got := gc.skeleton.vertices[k]
			if !same_bits(got[0], want[0]) || !same_bits(got[1], want[1]) || !same_bits(got[2], want[2]) {
				golden_case_fail(
					&gc,
					"vertex %d = %x %x %x, want %x %x %x",
					k,
					transmute(u64)got[0],
					transmute(u64)got[1],
					transmute(u64)got[2],
					transmute(u64)want[0],
					transmute(u64)want[1],
					transmute(u64)want[2],
				)
			}
		case "face":
			if !active {
				continue
			}
			if len(fields) != 4 {
				bad = true
				break
			}
			e0, ok0 := parse_int(fields[1])
			e1, ok1 := parse_int(fields[2])
			if !ok0 || !ok1 {
				bad = true
				break
			}
			vs := strings.split(fields[3], " ", context.temp_allocator)
			k := gc.face
			gc.face += 1
			if gc.err != nil || k >= len(gc.skeleton.faces) {
				break
			}
			f := gc.skeleton.faces[k]
			same := f.edge == Face_Edge{e0, e1} && len(f.vertices) == len(vs)
			for v, i in vs {
				want, ok := parse_int(v)
				if !ok {
					bad = true
					break
				}
				if same && f.vertices[i] != want {
					same = false
				}
			}
			if !same {
				golden_case_fail(&gc, "face %d = %v %v, want %d %d %s", k, f.edge, f.vertices[:], e0, e1, fields[3])
			}
		case "arc":
			if !active {
				continue
			}
			if len(fields) != 3 {
				bad = true
				break
			}
			a, ok_a := parse_int(fields[1])
			b, ok_b := parse_int(fields[2])
			if !ok_a || !ok_b {
				bad = true
				break
			}
			k := gc.arc
			gc.arc += 1
			if gc.err != nil || k >= len(gc.arcs) {
				break
			}
			if gc.arcs[k] != (Skeleton_Arcs_Result{a, b}) {
				golden_case_fail(&gc, "arc %d = %v, want %d %d", k, gc.arcs[k], a, b)
			}
		case "same":
			if !active {
				continue
			}
			if len(fields) != 2 {
				bad = true
				break
			}
			gc.same += 1
			if gc.err != nil {
				break
			}
			want := strings.split(fields[1], " ", context.temp_allocator)
			equal := len(want) == len(gc.skeleton.same)
			for v, i in want {
				w, ok := parse_int(v)
				if !ok {
					bad = true
					break
				}
				if equal && gc.skeleton.same[i] != w {
					equal = false
				}
			}
			if !equal {
				golden_case_fail(&gc, "same = %v, want %s", gc.skeleton.same[:], fields[1])
			}
		case "end":
			if !active {
				continue
			}
			if !gc.built {
				bad = true
				break
			}
			checked += 1
			if gc.err == nil &&
			   (gc.vertex != len(gc.skeleton.vertices) ||
					   gc.face != len(gc.skeleton.faces) ||
					   gc.arc != len(gc.arcs) ||
					   gc.same != 1) {
				golden_case_fail(
					&gc,
					"%d vertex, %d face, %d arc, %d same rows for %d vertices, %d faces, %d arcs",
					gc.vertex,
					gc.face,
					gc.arc,
					gc.same,
					len(gc.skeleton.vertices),
					len(gc.skeleton.faces),
					len(gc.arcs),
				)
			}
			if gc.problem != "" {
				mismatches += 1
				if mismatches <= MAX_REPORTED {
					testing.expectf(t, false, "%s:%d %s: %s", path, gc.line, gc.name, gc.problem)
				}
			}
			golden_case_reset(&gc)
			active = false
		case:
			bad = true
		}
		if bad {
			testing.expectf(t, false, "%s:%d: malformed row", path, line_no)
			return
		}
	}
	testing.expectf(t, !active, "%s:%d %s: no end row", path, gc.line, gc.name)
	testing.expectf(t, checked > 0, "no case of %s starts with %q", file, prefix)
	testing.expectf(t, mismatches == 0, "%d of %d cases differ from geo-straight-skeleton", mismatches, checked)
}

@(test)
port__lib__spec_cases_match_the_crate :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_goldens(t, "spec/")
}

@(test)
port__lib__regression_cases_match_the_crate :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_goldens(t, "regressions/")
}

@(test)
port__lib__edge_cases_match_the_crate :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_goldens(t, "edge/")
}

@(test)
port__lib__generated_cases_match_the_crate :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_goldens(t, "properties/")
}

@(test)
port__lib__roof_fixture_cases_match_the_crate :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_goldens(t, "fixture/")
}

@(test)
port__lib__roof_cases_match_the_crate :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_goldens(t, "roof/")
}

// Random near-degenerate polygons that reach engine.odin's rare branches, which the cases above
// mostly miss (testdata/geo-straight-skeleton-engine-02/README.md).
@(test)
port__engine__rare_branch_cases_match_the_crate :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_goldens(t, "engine/", "testdata/geo-straight-skeleton-engine-02/cases.tsv")
}

// Small hostile rings on a grid, holes whose tips lie a rounding error apart,
// slivers, and random polygons that caught mistakes the other cases missed.
@(test)
port__lib__kept_cases_match_the_crate :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_goldens(t, "", "testdata/kept.tsv")
}

// Shapes with a known skeleton

// `rings` as `skeleton_build` takes them, in temp memory.
dynamic_rings :: proc(rings: [][][2]f64) -> [][dynamic][2]f64 {
	out := make([][dynamic][2]f64, len(rings), context.temp_allocator)
	for r, i in rings {
		out[i] = slice.clone_to_dynamic(r, context.temp_allocator)
	}
	return out
}

// The skeleton of `rings`, or a failed test.
build :: proc(t: ^testing.T, rings: ..[][2]f64, loc := #caller_location) -> (sk: Skeleton, ok: bool) {
	err: Skeleton_Error
	sk, err = skeleton_build(dynamic_rings(rings))
	if err != nil {
		testing.expectf(t, false, "unexpected error %v", err, loc = loc)
		return {}, false
	}
	return sk, true
}

// The skeleton nodes (vertices with `time > 0`), in temp memory.
nodes :: proc(sk: ^Skeleton) -> [][3]f64 {
	out := make([dynamic][3]f64, context.temp_allocator)
	for v in sk.vertices {
		if v[2] > 0.0 {
			append(&out, v)
		}
	}
	return out[:]
}

has_node :: proc(sk: ^Skeleton, x, y, t_: f64) -> bool {
	for v in nodes(sk) {
		if abs(v[0] - x) < 1e-9 && abs(v[1] - y) < 1e-9 && abs(v[2] - t_) < 1e-9 {
			return true
		}
	}
	return false
}

// V, F, number of interior arcs.
counts :: proc(sk: ^Skeleton) -> [3]int {
	arcs := skeleton_arcs(sk, context.temp_allocator)
	return {len(sk.vertices), len(sk.faces), len(arcs)}
}

@(test)
port__spec__rectangle :: proc(t: ^testing.T) {
	testkit.begin(t)
	sk, sk_ok := build(t, {{0, 0}, {4, 0}, {4, 2}, {0, 2}})
	if !sk_ok {
		return
	}
	defer skeleton_destroy(&sk)
	testing.expect_value(t, counts(&sk), [3]int{6, 4, 5})
	testing.expect(t, has_node(&sk, 1, 1, 1))
	testing.expect(t, has_node(&sk, 3, 1, 1))
	// faces follow the input edges and start at the edge's end point
	testing.expect_value(t, sk.faces[0].edge, Face_Edge{0, 1})
	testing.expect_value(t, sk.faces[0].vertices[0], 1)
	testing.expect_value(t, sk.faces[0].vertices[len(sk.faces[0].vertices) - 1], 0)
}

@(test)
port__spec__square_meets_in_one_point :: proc(t: ^testing.T) {
	testkit.begin(t)
	sk, sk_ok := build(t, {{0, 0}, {2, 0}, {2, 2}, {0, 2}})
	if !sk_ok {
		return
	}
	defer skeleton_destroy(&sk)
	testing.expect_value(t, counts(&sk), [3]int{5, 4, 4})
	testing.expect(t, has_node(&sk, 1, 1, 1))
}

@(test)
port__spec__square_100m_has_no_ridge :: proc(t: ^testing.T) {
	testkit.begin(t)
	sk, sk_ok := build(t, {{0, 0}, {100, 0}, {100, 100}, {0, 100}})
	if !sk_ok {
		return
	}
	defer skeleton_destroy(&sk)
	testing.expect_value(t, len(nodes(&sk)), 1)
	testing.expect(t, has_node(&sk, 50, 50, 50))
}

@(test)
port__spec__l_shape :: proc(t: ^testing.T) {
	testkit.begin(t)
	sk, sk_ok := build(t, {{0, 0}, {4, 0}, {4, 2}, {2, 2}, {2, 4}, {0, 4}})
	if !sk_ok {
		return
	}
	defer skeleton_destroy(&sk)
	testing.expect_value(t, counts(&sk), [3]int{9, 6, 8})
	for p in ([][2]f64{{1, 1}, {3, 1}, {1, 3}}) {
		testing.expectf(t, has_node(&sk, p[0], p[1], 1), "node (%v, %v)", p[0], p[1])
	}
}

@(test)
port__spec__t_shape :: proc(t: ^testing.T) {
	testkit.begin(t)
	sk, sk_ok := build(t, {{0, 0}, {6, 0}, {6, 2}, {4, 2}, {4, 6}, {2, 6}, {2, 2}, {0, 2}})
	if !sk_ok {
		return
	}
	defer skeleton_destroy(&sk)
	testing.expect_value(t, counts(&sk), [3]int{12, 8, 11})
	for p in ([][2]f64{{1, 1}, {5, 1}, {3, 1}, {3, 5}}) {
		testing.expectf(t, has_node(&sk, p[0], p[1], 1), "node (%v, %v)", p[0], p[1])
	}
}

@(test)
port__spec__u_shape :: proc(t: ^testing.T) {
	testkit.begin(t)
	sk, sk_ok := build(t, {{0, 0}, {6, 0}, {6, 5}, {4, 5}, {4, 2}, {2, 2}, {2, 5}, {0, 5}})
	if !sk_ok {
		return
	}
	defer skeleton_destroy(&sk)
	testing.expect_value(t, counts(&sk), [3]int{12, 8, 11})
	for p in ([][2]f64{{1, 1}, {5, 1}, {1, 4}, {5, 4}}) {
		testing.expectf(t, has_node(&sk, p[0], p[1], 1), "node (%v, %v)", p[0], p[1])
	}
}

@(test)
port__spec__square_with_hole :: proc(t: ^testing.T) {
	testkit.begin(t)
	outer := [][2]f64{{0, 0}, {10, 0}, {10, 10}, {0, 10}}
	hole := [][2]f64{{3, 3}, {3, 7}, {7, 7}, {7, 3}}
	sk, sk_ok := build(t, outer, hole)
	if !sk_ok {
		return
	}
	defer skeleton_destroy(&sk)
	testing.expect_value(t, counts(&sk), [3]int{12, 8, 12})
	for p in ([][2]f64{{1.5, 1.5}, {1.5, 8.5}, {8.5, 8.5}, {8.5, 1.5}}) {
		testing.expectf(t, has_node(&sk, p[0], p[1], 1.5), "node (%v, %v)", p[0], p[1])
	}
	// a counter-clockwise hole is flipped, not rejected
	ccw := [][2]f64{{7, 3}, {7, 7}, {3, 7}, {3, 3}}
	sk2, sk2_ok := build(t, outer, ccw)
	if !sk2_ok {
		return
	}
	defer skeleton_destroy(&sk2)
	testing.expect_value(t, counts(&sk2), [3]int{12, 8, 12})
}

@(test)
port__spec__thin_channel :: proc(t: ^testing.T) {
	testkit.begin(t)
	sk, sk_ok := build(t, {{0, 0}, {200, 0}, {200, 3}, {0, 3}})
	if !sk_ok {
		return
	}
	defer skeleton_destroy(&sk)
	testing.expect_value(t, counts(&sk), [3]int{6, 4, 5})
	testing.expect(t, has_node(&sk, 1.5, 1.5, 1.5))
	testing.expect(t, has_node(&sk, 198.5, 1.5, 1.5))
}

// In temp memory.
regular :: proc(n: int, r: f64) -> [][2]f64 {
	out := make([][2]f64, n, context.temp_allocator)
	for i in 0 ..< n {
		a := TAU * f64(i) / f64(n)
		out[i] = {r * math.cos(a), r * math.sin(a)}
	}
	return out
}

@(test)
port__spec__regular_polygons_collapse_to_one_node :: proc(t: ^testing.T) {
	testkit.begin(t)
	for n in ([]int{3, 4, 5, 6, 8, 12, 16, 17, 32, 64, 128, 256}) {
		sk, sk_ok := build(t, regular(n, 10.0))
		if !sk_ok {
			return
		}
		defer skeleton_destroy(&sk)
		nd := nodes(&sk)
		testing.expectf(t, len(nd) == 1, "regular %d-gon: %d nodes", n, len(nd))
		if len(nd) == 0 {
			continue
		}
		t_ := 10.0 * math.cos(PI / f64(n))
		testing.expectf(
			t,
			abs(nd[0][2] - t_) < 1e-9 && abs(nd[0][0]) < 1e-9 && abs(nd[0][1]) < 1e-9,
			"%d: %v",
			n,
			nd[0],
		)
		testing.expectf(t, counts(&sk)[2] == n, "regular %d-gon arcs", n)
	}
}

@(test)
port__spec__triangle_incenter :: proc(t: ^testing.T) {
	testkit.begin(t)
	sk, sk_ok := build(t, {{0, 0}, {4, 0}, {2, 3}})
	if !sk_ok {
		return
	}
	defer skeleton_destroy(&sk)
	testing.expect_value(t, counts(&sk), [3]int{4, 3, 3})
	r := 12.0 / (2.0 * math.sqrt(f64(13)) + 4.0)
	testing.expect(t, has_node(&sk, 2.0, r, r))
}

face_area :: proc(sk: ^Skeleton, vs: []int) -> f64 {
	n := len(vs)
	sum := -0.0
	for i in 0 ..< n {
		p := sk.vertices[vs[i]]
		q := sk.vertices[vs[(i + 1) % n]]
		sum += p[0] * q[1] - q[0] * p[1]
	}
	return sum * 0.5
}

faces_area :: proc(sk: ^Skeleton) -> f64 {
	area := -0.0
	for f in sk.faces {
		area += face_area(sk, f.vertices[:])
	}
	return area
}

@(test)
port__spec__orientation_closing_and_duplicates :: proc(t: ^testing.T) {
	testkit.begin(t)
	base, base_ok := build(t, {{0, 0}, {4, 0}, {4, 2}, {0, 2}})
	if !base_ok {
		return
	}
	defer skeleton_destroy(&base)
	variants := [][][2]f64 {
		{{0, 2}, {4, 2}, {4, 0}, {0, 0}},
		{{0, 0}, {4, 0}, {4, 2}, {0, 2}, {0, 0}},
		{{0, 0}, {4, 0}, {4, 0}, {4, 2}, {0, 2}},
		{{0, 2}, {4, 2}, {4, 2}, {4, 0}, {0, 0}, {0, 2}},
	}
	for v in variants {
		sk, sk_ok := build(t, v)
		if !sk_ok {
			return
		}
		defer skeleton_destroy(&sk)
		first, last := v[0], v[len(v) - 1]
		closed := first[0] == last[0] && first[1] == last[1]
		n_in := len(v) - (1 if closed else 0)
		testing.expectf(t, len(sk.faces) == n_in, "%v", v)
		a := nodes(&sk)
		b := nodes(&base)
		testing.expectf(t, len(a) == len(b), "%v", v)
		for p in a {
			testing.expectf(t, has_node(&base, p[0], p[1], p[2]), "%v: %v", v, p)
		}
		area := faces_area(&sk)
		testing.expectf(t, abs(area - 8.0) < 1e-12, "%v: area %v", v, area)
	}
}

@(test)
port__spec__collinear_vertex_gets_its_own_face :: proc(t: ^testing.T) {
	testkit.begin(t)
	sk, sk_ok := build(t, {{0, 0}, {2, 0}, {4, 0}, {4, 2}, {0, 2}})
	if !sk_ok {
		return
	}
	defer skeleton_destroy(&sk)
	testing.expect_value(t, counts(&sk), [3]int{8, 5, 7})
	testing.expect(t, has_node(&sk, 2, 1, 1))
	found := false
	for arc in skeleton_arcs(&sk, context.temp_allocator) {
		if arc.a == 1 && sk.vertices[arc.b][0] == 2.0 && sk.vertices[arc.b][1] == 1.0 {
			found = true
		}
	}
	testing.expect(t, found)
}

// `skeleton_build(rings)`'s error, nil on success.
build_error :: proc(rings: ..[][2]f64) -> Skeleton_Error {
	sk, err := skeleton_build(dynamic_rings(rings))
	skeleton_destroy(&sk)
	return err
}

is_self_intersection :: proc(err: Skeleton_Error) -> bool {
	_, ok := err.(Skeleton_Error_Self_Intersection)
	return ok
}

@(test)
port__spec__invalid_inputs_are_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	bowtie := [][2]f64{{0, 0}, {4, 4}, {4, 0}, {0, 4}}
	testing.expect(t, is_self_intersection(build_error(bowtie)))
	testing.expect_value(t, build_error({{0, 0}, {1, 1}}), Skeleton_Error(Skeleton_Error_Too_Few_Vertices{ring = 0}))
	testing.expect_value(
		t,
		build_error({{0, 0}, {1, 1}, {2, 2}, {3, 3}}),
		Skeleton_Error(Skeleton_Error_Zero_Area{ring = 0}),
	)
	testing.expect_value(t, build_error(), Skeleton_Error(Skeleton_Error_Empty_Input{}))
	testing.expect_value(
		t,
		build_error({{0, 0}, {1, math.nan_f64()}, {0, 1}}),
		Skeleton_Error(Skeleton_Error_Non_Finite{ring = 0, index = 1}),
	)
	testing.expect_value(
		t,
		build_error({{0, 0}, {1, 0}, {math.inf_f64(1), 1}}),
		Skeleton_Error(Skeleton_Error_Non_Finite{ring = 0, index = 2}),
	)
	// all points equal
	testing.expect_value(
		t,
		build_error({{1, 1}, {1, 1}, {1, 1}}),
		Skeleton_Error(Skeleton_Error_Too_Few_Vertices{ring = 0}),
	)
	// a spike that folds back on its own edge
	fold := [][2]f64{{0, 0}, {4, 0}, {2, 0}, {2, 2}}
	testing.expect(t, is_self_intersection(build_error(fold)))
	// a vertex touching another edge
	touch := [][2]f64{{0, 0}, {4, 0}, {4, 4}, {2, 0}, {0, 4}}
	testing.expect(t, is_self_intersection(build_error(touch)))
	outer := [][2]f64{{0, 0}, {10, 0}, {10, 10}, {0, 10}}
	outside := [][2]f64{{20, 20}, {20, 21}, {21, 21}}
	testing.expect_value(t, build_error(outer, outside), Skeleton_Error(Skeleton_Error_Hole_Outside{ring = 1}))
	crossing := [][2]f64{{5, 5}, {5, 15}, {6, 15}, {6, 5}}
	testing.expect(t, is_self_intersection(build_error(outer, crossing)))
	big := [][2]f64{{1, 1}, {1, 9}, {9, 9}, {9, 1}}
	small := [][2]f64{{3, 3}, {3, 4}, {4, 4}, {4, 3}}
	testing.expect_value(
		t,
		build_error(outer, big, small),
		Skeleton_Error(Skeleton_Error_Nested_Hole{ring = 2, outer = 1}),
	)
}

// An ellipse with a 2% jitter, about 100 m across, in metres. In temp memory.
ellipse :: proc(n: int, seed: u64) -> [][2]f64 {
	s := seed
	out := make([][2]f64, n, context.temp_allocator)
	for i in 0 ..< n {
		a := TAU * f64(i) / f64(n)
		s ~= s << 13
		s ~= s >> 7
		s ~= s << 17
		rnd := f64(s >> 11) / f64(u64(1) << 53)
		r := 1.0 + 0.02 * (2.0 * rnd - 1.0)
		out[i] = {120.0 * r * math.cos(a) + 512_345.0, 80.0 * r * math.sin(a) + 3_840_210.0}
	}
	return out
}

@(test)
port__spec__jittered_ellipses :: proc(t: ^testing.T) {
	testkit.begin(t)
	for input in ([][2]u64{{500, 7}, {2000, 8}}) {
		n := int(input[0])
		sk, sk_ok := build(t, ellipse(n, input[1]))
		if !sk_ok {
			return
		}
		defer skeleton_destroy(&sk)
		testing.expect_value(t, len(sk.faces), n)
	}
}

@(test)
port__spec__rings_touching_at_a_vertex :: proc(t: ^testing.T) {
	testkit.begin(t)
	// a triangular hole touching the outer ring at (5, 0)
	outer := [][2]f64{{0, 0}, {5, 0}, {10, 0}, {10, 10}, {0, 10}}
	hole := [][2]f64{{5, 0}, {3, 4}, {7, 4}}
	{
		sk, sk_ok := build(t, outer, hole)
		if !sk_ok {
			return
		}
		defer skeleton_destroy(&sk)
		testing.expect_value(t, len(sk.faces), 8)
		area := faces_area(&sk)
		testing.expectf(t, abs(area - 92.0) < 1e-9, "area %v", area)
	}
	// two holes sharing a vertex, and three holes meeting in one point
	{
		sk, sk_ok := build(
			t,
			{{0, 0}, {20, 0}, {20, 10}, {0, 10}},
			{{2, 2}, {2, 8}, {10, 5}},
			{{10, 5}, {18, 8}, {18, 2}},
		)
		if !sk_ok {
			return
		}
		defer skeleton_destroy(&sk)
		testing.expect_value(t, len(sk.faces), 10)
	}
	{
		sk, sk_ok := build(
			t,
			{{0, 0}, {20, 0}, {20, 20}, {0, 20}},
			{{10, 10}, {4, 14}, {4, 6}},
			{{10, 10}, {16, 6}, {16, 14}},
			{{10, 10}, {6, 16}, {14, 16}},
		)
		if !sk_ok {
			return
		}
		defer skeleton_destroy(&sk)
		testing.expect_value(t, len(sk.faces), 13)
	}
	// overlapping wedges at a shared vertex are rejected
	testing.expect(
		t,
		is_self_intersection(
			build_error(
				{{0, 0}, {20, 0}, {20, 20}, {0, 20}},
				{{10, 10}, {4, 14}, {4, 6}},
				{{10, 10}, {5, 13}, {5, 7}},
			),
		),
	)
	// touching an edge (not a vertex) is still an error
	testing.expect(t, is_self_intersection(build_error(outer, {{4, 0}, {3, 4}, {7, 4}})))
}

// Regressions

// A very sharp but positive input angle (1e-11 rad) must not be taken for a zero-width overlap:
// the triangle has an incentre at about (1e12 - 5, 5) with time 5. If it cannot be computed,
// the result must be `Numerical`, never a skeleton without nodes.
@(test)
port__regressions__sharp_input_angle_is_not_zero_width :: proc(t: ^testing.T) {
	testkit.begin(t)
	tri := [][2]f64{{0.0, 0.0}, {1e12, 0.0}, {1e12, 10.0}}
	sk, err := skeleton_build(dynamic_rings({tri}))
	defer skeleton_destroy(&sk)
	if err == nil {
		nd := nodes(&sk)
		testing.expectf(t, len(nd) == 1, "%v", sk.vertices[:])
		if len(nd) == 1 {
			n := nd[0]
			testing.expectf(
				t,
				abs(n[2] - 5.0) < 1e-3 && abs(n[1] - 5.0) < 1e-3 && abs(n[0] - (1e12 - 5.0)) < 1e-2,
				"%v",
				n,
			)
		}
		testing.expect_value(t, counts(&sk)[2], 3)
	} else {
		testing.expect_value(t, err, Skeleton_Error(Skeleton_Error_Numerical{}))
	}
}

// Large inputs

// The next value of a xorshift generator whose state starts at `seed | 1`.
rng_next :: proc(s: ^u64) -> f64 {
	s^ ~= s^ << 13
	s^ ~= s^ >> 7
	s^ ~= s^ << 17
	return f64(s^ >> 11) / f64(u64(1) << 53)
}

// A circle of radius 100 with a 2% radial jitter (many reflex vertices). In temp memory.
noisy_circle :: proc(n: int, seed: u64) -> [][2]f64 {
	s := seed | 1
	out := make([][2]f64, n, context.temp_allocator)
	for i in 0 ..< n {
		a := TAU * (f64(i) + 0.3 * (rng_next(&s) - 0.5)) / f64(n)
		rad := 100.0 * (1.0 + 0.02 * (2.0 * rng_next(&s) - 1.0))
		out[i] = {rad * math.cos(a), rad * math.sin(a)}
	}
	return out
}

// A road-like strip: 3 m wide, gently curving, `n` vertices. In temp memory.
road :: proc(n: int, seed: u64) -> [][2]f64 {
	s := seed | 1
	segs := n / 2 - 1
	center := make([dynamic][2]f64, context.temp_allocator)
	append(&center, [2]f64{0.0, 0.0})
	ang, dang: f64
	for _ in 0 ..< segs {
		dang = 0.7 * dang + 0.03 * (rng_next(&s) - 0.5)
		ang += dang
		p := center[len(center) - 1]
		append(&center, [2]f64{p[0] + 2.0 * math.cos(ang), p[1] + 2.0 * math.sin(ang)})
	}
	left := make([dynamic][2]f64, context.temp_allocator)
	right := make([dynamic][2]f64, context.temp_allocator)
	for i in 0 ..< len(center) {
		a := center[max(i - 1, 0)]
		b := center[min(i + 1, len(center) - 1)]
		d := b - a
		l := support.hypot(d[0], d[1])
		nrm := [2]f64{-d[1] / l * 1.5, d[0] / l * 1.5}
		append(&left, center[i] + nrm)
		append(&right, center[i] - nrm)
	}
	#reverse for p in left {
		append(&right, p)
	}
	return right[:]
}

@(test)
port__perf__large_inputs :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		name: string,
		ring: [][2]f64,
	}
	cases := []Case {
		{"noisy circle, 1,000 vertices", noisy_circle(1000, 1)},
		{"noisy circle, 5,000 vertices", noisy_circle(5000, 2)},
		{"road strip, 2,000 vertices", road(2000, 3)},
		{"road strip, 5,000 vertices", road(5000, 4)},
	}
	for input in cases {
		sk, sk_ok := build(t, input.ring)
		if !sk_ok {
			return
		}
		defer skeleton_destroy(&sk)
		testing.expectf(t, len(sk.faces) == len(input.ring), "%s: %d faces", input.name, len(sk.faces))
	}
}
