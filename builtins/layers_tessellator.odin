package mln_builtins

import "base:intrinsics"
@(require) import "core:slice" // feature: layer-fill, layer-fill-extrusion, layer-heatmap
import "mln:support"
// Used only with a layer type that triangulates polygons.
@(require) import earcut "mln:third_party/earcut" // feature: layer-fill, layer-fill-extrusion, layer-heatmap

// The scratch of tessellating a bucket's features.

when FEATURE_LAYER_FILL || FEATURE_LAYER_FILL_EXTRUSION || FEATURE_LAYER_HEATMAP {
	@(private = "file")
	Tessellator_Earcut :: earcut.Earcut
	@(private = "file")
	Tessellator_Indices :: [dynamic]u32
} else {
	@(private = "file")
	Tessellator_Earcut :: struct {}
	@(private = "file")
	Tessellator_Indices :: struct {}
}

when FEATURE_LAYER_LINE {
	@(private = "file")
	Tessellator_Line :: Line_Scratch
} else {
	@(private = "file")
	Tessellator_Line :: struct {}
}

when FEATURE_LAYER_FILL_EXTRUSION {
	@(private = "file")
	Tessellator_Roof :: Roof_Scratch
} else {
	@(private = "file")
	Tessellator_Roof :: struct {}
}

// Triangulates polygons with earcut and holds the line mesher's scratch and
// the roofs', keeping their buffers from one feature to the next.
//
// Make it with `tessellator_default`, or take the thread's with
// `shared_tessellator_take`; free it with `tessellator_destroy`.
@(private)
Tessellator :: struct {
	earcut:  Tessellator_Earcut, // Owned. cfg(layer-fill, layer-fill-extrusion or layer-heatmap)
	holes:   Tessellator_Indices, // Owned. cfg(layer-fill, layer-fill-extrusion or layer-heatmap)
	indices: Tessellator_Indices, // Owned. cfg(layer-fill, layer-fill-extrusion or layer-heatmap)
	line:    Tessellator_Line, // Owned. cfg(layer-line)
	// The scratch of the fill extrusions' roofs.
	roof:    Tessellator_Roof, // Owned. cfg(layer-fill-extrusion)
}

// Empty buffers, which grow in `allocator`. Free them with
// `tessellator_destroy`.
@(private, require_results)
tessellator_default :: proc(allocator := context.allocator) -> Tessellator {
	self: Tessellator
	when FEATURE_LAYER_FILL || FEATURE_LAYER_FILL_EXTRUSION || FEATURE_LAYER_HEATMAP {
		self.earcut = earcut.earcut_make(allocator)
		self.holes = make([dynamic]u32, allocator)
		self.indices = make([dynamic]u32, allocator)
	}
	when FEATURE_LAYER_LINE {
		self.line = line_scratch_default(allocator)
	}
	when FEATURE_LAYER_FILL_EXTRUSION {
		self.roof = roof_scratch_default(allocator)
	}
	return self
}

@(private)
tessellator_destroy :: proc(self: ^Tessellator) {
	when FEATURE_LAYER_FILL || FEATURE_LAYER_FILL_EXTRUSION || FEATURE_LAYER_HEATMAP {
		earcut.earcut_destroy(&self.earcut)
		delete(self.holes)
		delete(self.indices)
	}
	when FEATURE_LAYER_LINE {
		line_scratch_destroy(&self.line)
	}
	when FEATURE_LAYER_FILL_EXTRUSION {
		roof_scratch_destroy(&self.roof)
	}
	self^ = {}
}

// The tessellator that the buckets built on this thread share, while none of
// them holds it.
@(private = "file", thread_local)
shared: struct {
	tessellator: Maybe(Tessellator), // Owned.
	// Whether this thread has registered the tessellator's destructor.
	registered:  bool,
}

// `shared.tessellator`, which lives on `support.process_allocator()`. The first
// call on a thread registers its destructor
// (`support.thread_destructor_register`).
// Cell: single-thread.
@(private = "file")
shared_slot :: proc() -> ^Maybe(Tessellator) {
	if !shared.registered {
		shared.registered = true
		support.thread_destructor_register({run = shared_destroy})
	}
	return &shared.tessellator
}

// Frees the tessellator of the thread that ends, and clears the registration.
@(private = "file")
shared_destroy :: proc(data: rawptr) {
	if tessellator, ok := &shared.tessellator.?; ok {
		tessellator_destroy(tessellator)
	}
	shared.tessellator = nil
	shared.registered = false
}

// Takes this thread's shared tessellator, so that the buckets a thread builds,
// of every tile it lays out, reuse its buffers rather than growing their own.
// It keeps buffers as large as the largest feature it has tessellated. While
// one caller has it, the next one gets a new one.
//
// Give it back when done: `t := shared_tessellator_take(); defer
// shared_tessellator_put(&t)`. The tessellator's buffers come from
// `support.process_allocator()`, so a test that takes it ends with `defer
// support.run_thread_destructors()`.
@(private, require_results)
shared_tessellator_take :: proc() -> Tessellator {
	slot := shared_slot()
	held, ok := &slot^.?
	if !ok {
		return tessellator_default(support.process_allocator())
	}
	defer slot^ = nil
	return held^
}

// Gives back what `shared_tessellator_take` returned, and leaves the zero
// value.
@(private)
shared_tessellator_put :: proc(tessellator: ^Tessellator) {
	// On a thread that is ending, `shared_destroy` runs again and frees it.
	slot := shared_slot()
	// A nested caller may have left its own.
	if held, ok := &slot^.?; ok {
		tessellator_destroy(held)
	}
	slot^ = tessellator^
	tessellator^ = {}
}

when FEATURE_LAYER_FILL || FEATURE_LAYER_FILL_EXTRUSION || FEATURE_LAYER_HEATMAP {
	// Triangulates `polygon`, an outer ring followed by its holes.
	//
	// The indices point into the polygon's rings concatenated in order. A
	// ring may repeat its first point at the end. A polygon whose outer
	// ring is empty has no triangles.
	//
	// A ring `R` is a slice or `[dynamic]` of `[2]T`, whose coordinates
	// convert to `f64`. Borrowed: the triangles are valid until the next call.
	@(private, require_results)
	tessellator_triangulate :: proc(
		self: ^Tessellator,
		polygon: []$R,
	) -> [][3]u32 where intrinsics.type_is_slice(R) ||
		intrinsics.type_is_dynamic_array(R) {
		// earcut indexes out of bounds on an empty outer ring with holes.
		if len(polygon) == 0 || len(polygon[0]) == 0 {
			return nil
		}
		n_vertices := 0
		for ring in polygon {
			n_vertices += len(ring)
		}
		clear(&self.holes)
		points := make([dynamic][2]f64, 0, n_vertices, context.temp_allocator)
		for ring, i in polygon {
			if i > 0 {
				append(&self.holes, u32(len(points)))
			}
			for p in ring {
				append(&points, ([2]f64)(p))
			}
		}
		return tessellator_earcut(self, points[:])
	}

	// `tessellator_triangulate` of rings whose points are one after the other in
	// `points`, and end at `ends`.
	@(private, require_results)
	tessellator_triangulate_flat :: proc(self: ^Tessellator, points: [][2]f64, ends: []int) -> [][3]u32 {
		if len(ends) == 0 || ends[0] == 0 {
			return nil
		}
		clear(&self.holes)
		for end in ends[:len(ends) - 1] {
			append(&self.holes, u32(end))
		}
		return tessellator_earcut(self, points)
	}

	// The triangles of `points`, whose holes start at `self.holes`.
	@(private = "file", require_results)
	tessellator_earcut :: proc(self: ^Tessellator, points: [][2]f64) -> [][3]u32 {
		earcut.earcut_earcut(&self.earcut, points, self.holes[:], &self.indices)
		return slice.from_ptr(([^][3]u32)(raw_data(self.indices)), len(self.indices) / 3)
	}
}
