#+test
#+private file
package mln_builtins

@(require) import "core:slice" // feature: fill-extrusion-roof
@(require) import "core:testing" // feature: fill-extrusion-roof
@(require) import "mln:support/testkit" // feature: fill-extrusion-roof

// Outside the `when`: the video source's Apple player has a `frame` for the
// whole package, which a declaration in a `when` may not shadow
// (`-vet-when-shadowing`), though a file's own may.
frame :: proc(points_: [][2]f64, facing: Maybe([2]f64)) -> (found: Frame, ok: bool) {
	when FEATURE_FILL_EXTRUSION_ROOF {
		direction: Direction = Direction_Along{}
		if v, faces := facing.?; faces {
			direction = Direction_Facing(v)
		}
		hull: [dynamic][2]f64
		defer delete(hull)
		sorted: [dynamic][2]f64
		defer delete(sorted)
		return frame_of(points_, direction, &hull, &sorted)
	} else {
		return {}, false
	}
}

when FEATURE_FILL_EXTRUSION_ROOF {
	// In temp memory.
	points :: proc(points_: [][2]f64) -> [][2]f64 {
		list := make([][2]f64, len(points_), context.temp_allocator)
		for p, i in points_ {
			list[i] = p
		}
		return list
	}

	@(test)
	layers__fill_extrusion__roof__frame__tests__a_frame_has_the_same_axes_whichever_vertex_its_ring_starts_at :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		ring := points({{0.0, 0.0}, {30.0, 0.0}, {30.0, 10.0}, {0.0, 10.0}})
		frames := make([]Frame, len(ring), context.temp_allocator)
		for start in 0 ..< len(ring) {
			turned := slice.clone(ring, context.temp_allocator)
			slice.rotate_left(turned, start)
			found, ok := frame(turned, nil)
			if !testing.expect(t, ok, "a frame") {
				return
			}
			frames[start] = found
		}
		testing.expect_value(t, frames[0].u, {1, 0})
		testing.expect_value(t, frames[0].v, {0, 1})
		for f in frames {
			testing.expect(t, f == frames[0])
		}
	}
}
