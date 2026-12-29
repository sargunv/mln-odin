#+test
#+private file
package mln_builtins

@(require) import "core:fmt" // feature: layer-fill-extrusion
@(require) import "core:os" // feature: layer-fill-extrusion
@(require) import "core:strconv" // feature: layer-fill-extrusion
@(require) import "core:strings" // feature: layer-fill-extrusion
@(require) import "core:testing" // feature: layer-fill-extrusion
@(require) import "mln:support/testkit" // feature: layer-fill-extrusion

when FEATURE_LAYER_FILL_EXTRUSION {
	// Writes what the solver makes of a polygon as the golden file has it.
	write_skeleton :: proc(b: ^strings.Builder, built: bool, skeleton: ^Skeleton_Out) {
		if !built {
			strings.write_string(b, "none\n")
			return
		}
		fmt.sbprintf(b, "ok\t%d\t%d\n", len(skeleton.vertices), len(skeleton.face_edges))
		for vertex in skeleton.vertices {
			bits := transmute([3]u64)vertex
			fmt.sbprintf(b, "vertex\t%016x\t%016x\t%016x\n", bits[0], bits[1], bits[2])
		}
		for edge, k in skeleton.face_edges {
			fmt.sbprintf(b, "face\t%d\t%d\t", edge.start, edge.end)
			for vertex, i in skeleton_out_face_vertices(skeleton, k) {
				fmt.sbprintf(b, " %d" if i > 0 else "%d", vertex)
			}
			strings.write_string(b, "\n")
		}
	}

	// The skeletons of polygons that reach the solver's rare branches
	// (testdata/straight_skeleton/README.md), one after another with one solver.
	@(test)
	port__layers_fill_extrusion_roof_straight_skeleton__skeletons_equal_the_golden :: proc(t: ^testing.T) {
		testkit.begin(t)
		path := testkit.package_file("testdata/straight_skeleton/cases.tsv")
		file, read_err := os.read_entire_file(path, context.allocator)
		if read_err != nil {
			testing.expectf(t, false, "could not read %s: %v", path, os.error_string(read_err))
			return
		}
		defer delete(file)
		solver := wavefront_solver_default()
		defer wavefront_solver_destroy(&solver)
		skeleton := skeleton_out_default()
		defer skeleton_out_destroy(&skeleton)

		differing, count := 0, 0
		blocks := string(file)
		for block in strings.split_iterator(&blocks, "end\n") {
			if block == "" {
				break
			}
			expected := block
			first_line, _ := strings.split_lines_iterator(&expected)
			name := strings.trim_prefix(first_line, "case\t")
			points := make([dynamic][2]f64, context.temp_allocator)
			ring_ends := make([dynamic]int, context.temp_allocator)
			for strings.has_prefix(expected, "ring") {
				line, _ := strings.split_lines_iterator(&expected)
				fields := strings.split(line, "\t", context.temp_allocator)[1:]
				for i := 0; i + 1 < len(fields); i += 2 {
					x, has_x := strconv.parse_u64_of_base(fields[i], 16)
					y, has_y := strconv.parse_u64_of_base(fields[i + 1], 16)
					testing.expectf(t, has_x && has_y, "%s: a malformed point", name)
					append(&points, [2]f64{transmute(f64)x, transmute(f64)y})
				}
				append(&ring_ends, len(points))
			}
			built := wavefront_solver_build(&solver, points[:], ring_ends[:], &skeleton)
			b := strings.builder_make(context.temp_allocator)
			write_skeleton(&b, built, &skeleton)
			if got := strings.to_string(b); !testkit.golden_text(got, expected) {
				differing += 1
				if differing <= 5 {
					testing.expectf(t, false, "%s:\n%s\nnot\n%s", name, got, expected)
				}
			}
			count += 1
			free_all(context.temp_allocator)
		}
		testing.expectf(t, differing == 0, "%d of %d skeletons differ", differing, count)
		testing.expect_value(t, count, 1249)
	}
}
