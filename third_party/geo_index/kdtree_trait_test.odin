#+test
#+private file
package mln_third_party_geo_index

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

test_points := [100][2]f64 {
	{54, 1},
	{97, 21},
	{65, 35},
	{33, 54},
	{95, 39},
	{54, 3},
	{53, 54},
	{84, 72},
	{33, 34},
	{43, 15},
	{52, 83},
	{81, 23},
	{1, 61},
	{38, 74},
	{11, 91},
	{24, 56},
	{90, 31},
	{25, 57},
	{46, 61},
	{29, 69},
	{49, 60},
	{4, 98},
	{71, 15},
	{60, 25},
	{38, 84},
	{52, 38},
	{94, 51},
	{13, 25},
	{77, 73},
	{88, 87},
	{6, 27},
	{58, 22},
	{53, 28},
	{27, 91},
	{96, 98},
	{93, 14},
	{22, 93},
	{45, 94},
	{18, 28},
	{35, 15},
	{19, 81},
	{20, 81},
	{67, 53},
	{43, 3},
	{47, 66},
	{48, 34},
	{46, 12},
	{32, 38},
	{43, 12},
	{39, 94},
	{88, 62},
	{66, 14},
	{84, 30},
	{72, 81},
	{41, 92},
	{26, 4},
	{6, 76},
	{47, 21},
	{57, 70},
	{71, 82},
	{50, 68},
	{96, 18},
	{40, 31},
	{78, 53},
	{71, 90},
	{32, 14},
	{55, 6},
	{32, 88},
	{62, 32},
	{21, 67},
	{73, 81},
	{44, 64},
	{29, 50},
	{70, 5},
	{6, 22},
	{68, 3},
	{11, 23},
	{20, 42},
	{21, 73},
	{63, 86},
	{9, 40},
	{99, 2},
	{99, 76},
	{56, 77},
	{83, 6},
	{21, 72},
	{78, 30},
	{75, 53},
	{41, 11},
	{95, 20},
	{30, 38},
	{96, 82},
	{65, 48},
	{33, 18},
	{87, 28},
	{10, 10},
	{40, 34},
	{10, 20},
	{47, 29},
	{46, 78},
}

// `test_points`' indices in the tree's order.
sorted_ids := [100]u16 {
	97,
	74,
	95,
	30,
	77,
	38,
	76,
	27,
	80,
	55,
	72,
	90,
	88,
	48,
	43,
	46,
	65,
	39,
	62,
	93,
	9,
	96,
	47,
	8,
	3,
	12,
	15,
	14,
	21,
	41,
	36,
	40,
	69,
	56,
	85,
	78,
	17,
	71,
	44,
	19,
	18,
	13,
	99,
	24,
	67,
	33,
	37,
	49,
	54,
	57,
	98,
	45,
	23,
	31,
	66,
	68,
	0,
	32,
	5,
	51,
	75,
	73,
	84,
	35,
	81,
	22,
	61,
	89,
	1,
	11,
	86,
	52,
	94,
	16,
	2,
	6,
	25,
	92,
	42,
	20,
	60,
	58,
	83,
	79,
	64,
	10,
	59,
	53,
	26,
	87,
	4,
	63,
	50,
	7,
	28,
	82,
	70,
	29,
	34,
	91,
}

// `test_points`' coordinates in the tree's order.
sorted_coords := [200]f64 {
	10,
	20,
	6,
	22,
	10,
	10,
	6,
	27,
	20,
	42,
	18,
	28,
	11,
	23,
	13,
	25,
	9,
	40,
	26,
	4,
	29,
	50,
	30,
	38,
	41,
	11,
	43,
	12,
	43,
	3,
	46,
	12,
	32,
	14,
	35,
	15,
	40,
	31,
	33,
	18,
	43,
	15,
	40,
	34,
	32,
	38,
	33,
	34,
	33,
	54,
	1,
	61,
	24,
	56,
	11,
	91,
	4,
	98,
	20,
	81,
	22,
	93,
	19,
	81,
	21,
	67,
	6,
	76,
	21,
	72,
	21,
	73,
	25,
	57,
	44,
	64,
	47,
	66,
	29,
	69,
	46,
	61,
	38,
	74,
	46,
	78,
	38,
	84,
	32,
	88,
	27,
	91,
	45,
	94,
	39,
	94,
	41,
	92,
	47,
	21,
	47,
	29,
	48,
	34,
	60,
	25,
	58,
	22,
	55,
	6,
	62,
	32,
	54,
	1,
	53,
	28,
	54,
	3,
	66,
	14,
	68,
	3,
	70,
	5,
	83,
	6,
	93,
	14,
	99,
	2,
	71,
	15,
	96,
	18,
	95,
	20,
	97,
	21,
	81,
	23,
	78,
	30,
	84,
	30,
	87,
	28,
	90,
	31,
	65,
	35,
	53,
	54,
	52,
	38,
	65,
	48,
	67,
	53,
	49,
	60,
	50,
	68,
	57,
	70,
	56,
	77,
	63,
	86,
	71,
	90,
	52,
	83,
	71,
	82,
	72,
	81,
	94,
	51,
	75,
	53,
	95,
	39,
	78,
	53,
	88,
	62,
	84,
	72,
	77,
	73,
	99,
	76,
	73,
	81,
	88,
	87,
	96,
	98,
	96,
	82,
}

// The tree of `test_points`.
make_index :: proc(t: ^testing.T) -> KD_Tree(f64) {
	builder, err := kd_tree_builder_make_with_node_size(f64, u32(len(test_points)), 10)
	testing.expect_value(t, err, nil)
	for p in test_points {
		kd_tree_builder_add(&builder, p[0], p[1])
	}
	tree, finish_err := kd_tree_builder_finish(builder)
	testing.expect_value(t, finish_err, nil)
	return tree
}

@(test)
port__kdtree__test__creates_an_index :: proc(t: ^testing.T) {
	testkit.begin(t)
	kdbush := make_index(t)
	defer kd_tree_destroy(&kdbush)
	tree_ids, ok := kd_tree_indices(&kdbush).([]u16)
	testing.expect(t, ok)
	tree_coords := kd_tree_coords(&kdbush)

	expected_ids := sorted_ids
	expected_coords := sorted_coords

	testing.expectf(t, slice.equal(tree_ids, expected_ids[:]), "ids are kd-sorted")
	testing.expectf(t, slice.equal(tree_coords, expected_coords[:]), "coords are kd-sorted")
}

@(test)
port__kdtree__test__range_search :: proc(t: ^testing.T) {
	testkit.begin(t)
	kdbush := make_index(t)
	defer kd_tree_destroy(&kdbush)

	min_x := 20.0
	min_y := 30.0
	max_x := 50.0
	max_y := 70.0

	result := kd_tree_range(&kdbush, min_x, min_y, max_x, max_y)
	defer delete(result, context.allocator)
	expected_ids := []u32{60, 20, 45, 3, 17, 71, 44, 19, 18, 15, 69, 90, 62, 96, 47, 8, 77, 72}

	testing.expectf(t, slice.equal(result, expected_ids), "returns ids")

	for id in result {
		p := test_points[id]
		x, y := p[0], p[1]
		if x < min_x || x > max_x || y < min_y || y > max_y {
			testing.fail_now(t, "result point in range")
		}
	}
	// result points in range

	for id in sorted_ids {
		id := int(id)
		p := test_points[id]
		x, y := p[0], p[1]
		if !slice.contains(result, u32(id)) && x >= min_x && x <= max_x && y >= min_y && y <= max_y {
			testing.fail_now(t, "outside point not in range")
		}
	}
	// outside points not in range
}

@(test)
port__kdtree__test__radius_search :: proc(t: ^testing.T) {
	testkit.begin(t)
	kdbush := make_index(t)
	defer kd_tree_destroy(&kdbush)

	qx, qy := 50.0, 50.0
	r := 20.0
	r2 := r * r

	result := kd_tree_within(&kdbush, qx, qy, r)
	defer delete(result, context.allocator)
	expected_ids := []u32{60, 6, 25, 92, 42, 20, 45, 3, 71, 44, 18, 96}

	testing.expectf(t, slice.equal(result, expected_ids), "returns ids")

	for id in result {
		p := test_points[id]
		if sq_dist(p[0], p[1], qx, qy) > r2 {
			testing.fail_now(t, "result point in range")
		}
	}
	// result points in range

	for id in sorted_ids {
		id := int(id)
		p := test_points[id]
		if !slice.contains(result, u32(id)) && sq_dist(p[0], p[1], qx, qy) <= r2 {
			testing.fail_now(t, "outside point not in range")
		}
	}
	// outside points not in range
}

@(test)
port__kdtree__doc_example :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Create a KDTree
	builder := kd_tree_builder_make(f64, 3)
	kd_tree_builder_add(&builder, 0, 0)
	kd_tree_builder_add(&builder, 1, 1)
	kd_tree_builder_add(&builder, 2, 2)
	tree, err := kd_tree_builder_finish(builder)
	defer kd_tree_destroy(&tree)
	testing.expect_value(t, err, nil)

	// Perform a search
	result := kd_tree_range(&tree, 0.5, 0.5, 1.5, 1.5)
	defer delete(result, context.allocator)
	testing.expect(t, slice.equal(result, []u32{1}))
}

@(test)
port__kdtree__index__kd_tree_metadata__data_buffer_length :: proc(t: ^testing.T) {
	testkit.begin(t)
	metadata, err := kd_tree_metadata_make(f64, 25000, 16)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, kd_tree_metadata_data_buffer_length(&metadata), 450_008)
}

@(test)
port__kdtree__index__metadata_rejects_node_size_below_two :: proc(t: ^testing.T) {
	testkit.begin(t)
	for node_size in ([]u16{0, 1}) {
		_, err := kd_tree_metadata_make(f64, 10, node_size)
		testing.expect_value(t, err, Geo_Index_Error_General("assertion failed: (2..=65535).contains(&node_size)"))
		builder, builder_err := kd_tree_builder_make_with_node_size(f64, 10, node_size)
		testing.expect_value(
			t,
			builder_err,
			Geo_Index_Error_General("assertion failed: (2..=65535).contains(&node_size)"),
		)
		testing.expect(t, builder.data == nil)
	}
	_, err := kd_tree_metadata_make(f64, 10, 2)
	testing.expect_value(t, err, nil)
}

@(test)
port__kdtree__builder__finish_reports_a_wrong_item_count :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := kd_tree_builder_make(f64, 5)
	kd_tree_builder_add(&builder, 1, 2)
	kd_tree_builder_add(&builder, 3, 4)
	tree, err := kd_tree_builder_finish(builder)
	testing.expect_value(t, err, Geo_Index_Error_General("Added 2 items when expected 5."))
	testing.expect(t, tree.buffer == nil)

	b := strings.builder_make(context.temp_allocator)
	geo_index_error_format(&b, err)
	testing.expect_value(t, strings.to_string(b), "General error: Added 2 items when expected 5.")
}

@(test)
port__kdtree__builder__destroy_frees_an_unfinished_builder :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := kd_tree_builder_make(f64, 3)
	kd_tree_builder_add(&builder, 1, 2)
	kd_tree_builder_destroy(&builder)
	testing.expect(t, builder.data == nil)
	kd_tree_builder_destroy(&builder)
}

@(test)
port__kdtree__builder__empty_tree_finds_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	tree, err := kd_tree_builder_finish(kd_tree_builder_make(f64, 0))
	defer kd_tree_destroy(&tree)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, tree.metadata.num_items, 0)
	within := kd_tree_within(&tree, 0, 0, 1)
	defer delete(within, context.allocator)
	testing.expect_value(t, len(within), 0)
	range := kd_tree_range(&tree, -1, -1, 1, 1)
	defer delete(range, context.allocator)
	testing.expect_value(t, len(range), 0)
}

// The oracle's generator (testdata/README.md): xorshift64.
Rng :: struct {
	state: u64,
}

rng_next :: proc(r: ^Rng) -> u64 {
	x := r.state
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	r.state = x
	return x
}

rng_unit :: proc(r: ^Rng) -> f64 {
	return f64(rng_next(r) >> 11) * (1.0 / 9007199254740992.0)
}

rng_below :: proc(r: ^Rng, m: u64) -> u64 {
	return rng_next(r) % m
}

fnv1a64 :: proc(data: []u8) -> u64 {
	h: u64 = 0xcbf29ce484222325
	for b in data {
		h ~= u64(b)
		h *= 0x100000001b3
	}
	return h
}

// The points the oracle makes for `kind`, in temp memory.
gen_points :: proc(kind: string, seed: u64, n: int, param: u64) -> (points: [dynamic][2]f64, ok: bool) {
	rng := Rng{seed}
	points = make([dynamic][2]f64, 0, n, context.temp_allocator)
	for i in 0 ..< n {
		p: [2]f64
		switch kind {
		case "uniform":
			x := rng_unit(&rng)
			y := rng_unit(&rng)
			p = {x, y}
		case "grid":
			x := f64(rng_below(&rng, param))
			y := f64(rng_below(&rng, param))
			p = {x, y}
		case "same":
			p = {0.25, 0.75}
		case "line":
			p = {f64(i) / f64(n), 0.5}
		case:
			return nil, false
		}
		append(&points, p)
	}
	return points, true
}

parse_f64_hex :: proc(s: string) -> (f64, bool) {
	bits, ok := strconv.parse_u64_of_base(s, 16)
	return transmute(f64)bits, ok
}

parse_ids :: proc(s: string) -> (ids: [dynamic]u32, ok: bool) {
	ids = make([dynamic]u32, context.temp_allocator)
	if s == "-" {
		return ids, true
	}
	for field in strings.split(s, ",", context.temp_allocator) {
		v := strconv.parse_u64_of_base(field, 10) or_return
		append(&ids, u32(v))
	}
	return ids, true
}

Kd_Query :: struct {
	within: bool,
	args:   [4]f64,
	ids:    [dynamic]u32,
}

Kd_Case :: struct {
	name:      string,
	node_size: u16,
	n:         int,
	hash:      string,
	points:    [dynamic][2]f64,
	queries:   [dynamic]Kd_Query,
}

// The cases of testdata/kdtree.tsv in file order, in temp memory; nil after failing the test.
read_kd_cases :: proc(t: ^testing.T) -> []Kd_Case {
	path := testkit.package_file("testdata/kdtree.tsv")
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return nil
	}
	cases := make([dynamic]Kd_Case, context.temp_allocator)
	text := string(data)
	line_no := 0
	for row in strings.split_lines_iterator(&text) {
		line_no += 1
		if row == "" || row[0] == '#' {
			continue
		}
		fields := strings.split(row, "\t", context.temp_allocator)
		ok := true
		current: ^Kd_Case = &cases[len(cases) - 1] if len(cases) > 0 else nil
		switch fields[0] {
		case "case":
			if len(fields) != 6 || fields[1] != "kd" {
				ok = false
				break
			}
			node_size, n: u64
			node_size, ok = strconv.parse_u64_of_base(fields[3], 10)
			n_ok: bool
			n, n_ok = strconv.parse_u64_of_base(fields[4], 10)
			ok &&= n_ok
			append(
				&cases,
				Kd_Case {
					name = fields[2],
					node_size = u16(node_size),
					n = int(n),
					hash = fields[5],
					queries = make([dynamic]Kd_Query, context.temp_allocator),
				},
			)
		case "gen":
			if current == nil || len(fields) != 4 {
				ok = false
				break
			}
			seed, seed_ok := strconv.parse_u64_of_base(fields[2], 10)
			param, param_ok := strconv.parse_u64_of_base(fields[3], 10)
			gen_ok: bool
			current.points, gen_ok = gen_points(fields[1], seed, current.n, param)
			ok = seed_ok && param_ok && gen_ok
		case "pt":
			if current == nil || len(fields) != 3 {
				ok = false
				break
			}
			if current.points == nil {
				current.points = make([dynamic][2]f64, context.temp_allocator)
			}
			x, x_ok := parse_f64_hex(fields[1])
			y, y_ok := parse_f64_hex(fields[2])
			ok = x_ok && y_ok
			append(&current.points, [2]f64{x, y})
		case "within", "range":
			within := fields[0] == "within"
			nargs := 3 if within else 4
			if current == nil || len(fields) != nargs + 2 {
				ok = false
				break
			}
			q := Kd_Query {
				within = within,
			}
			for i in 0 ..< nargs {
				v, v_ok := parse_f64_hex(fields[i + 1])
				ok &&= v_ok
				q.args[i] = v
			}
			ids_ok: bool
			q.ids, ids_ok = parse_ids(fields[nargs + 1])
			ok &&= ids_ok
			append(&current.queries, q)
		case:
			ok = false
		}
		if !ok {
			testing.expectf(t, false, "%s:%d: malformed row", path, line_no)
			return nil
		}
	}
	testing.expectf(t, len(cases) > 0, "no cases in %s", path)
	return cases[:]
}

// Builds each case's tree and compares its buffer's hash and every query's ids,
// in order, with the oracle's (testdata/kdtree.tsv). A case of no points must
// give an empty tree.
@(test)
port__kdtree__golden_cases :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := read_kd_cases(t)
	for &c in cases {
		testing.expectf(t, len(c.points) == c.n, "%s: %d points, expected %d", c.name, len(c.points), c.n)
		builder, err := kd_tree_builder_make_with_node_size(f64, u32(c.n), c.node_size)
		testing.expect_value(t, err, nil)
		for p in c.points {
			kd_tree_builder_add(&builder, p[0], p[1])
		}
		tree, finish_err := kd_tree_builder_finish(builder)
		testing.expectf(t, finish_err == nil, "%s: %v", c.name, finish_err)
		if c.hash == "panic" {
			testing.expectf(t, c.n == 0, "%s: Rust panicked on %d points", c.name, c.n)
			found := kd_tree_range(&tree, min(f64), min(f64), max(f64), max(f64))
			testing.expectf(t, len(found) == 0, "%s: the empty tree found %v", c.name, found)
			delete(found, context.allocator)
		} else {
			hash := fmt.tprintf("%016x", fnv1a64(tree.buffer))
			testing.expectf(t, hash == c.hash, "%s: buffer hash %s, expected %s", c.name, hash, c.hash)
		}
		for q in c.queries {
			ids :=
				kd_tree_within(&tree, q.args[0], q.args[1], q.args[2]) if q.within else kd_tree_range(&tree, q.args[0], q.args[1], q.args[2], q.args[3])
			same := slice.equal(ids[:], q.ids[:])
			testing.expectf(
				t,
				same,
				"%s: %s %v gave %v, expected %v",
				c.name,
				"within" if q.within else "range",
				q.args,
				ids[:],
				q.ids[:],
			)
			delete(ids, context.allocator)
			if !same {
				break
			}
		}
		kd_tree_destroy(&tree)
	}
}
