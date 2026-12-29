package mln_third_party_i_shape

// Removes vertices whose adjacent edges have a zero cross product.
//
// Contours are treated as cyclic paths. Cleanup includes consecutive duplicate
// points, collinear vertices, and collinear edge reversals. Here, "simple"
// means at least three vertices with no such adjacent edges; it does not mean a
// polygon without self-intersections. These operations neither check nor
// resolve self-intersections, and do not validate winding or hole placement.
// Coordinates must satisfy the arithmetic range documented by
// `i_float.Int_Point`.
//
// The in-place procs allocate from the container's own allocator.

import "core:slice"
import i_float "mln:third_party/i_float"

// Repeatedly removes vertices whose adjacent edges have a zero cross product.
//
// The contour is cleared if fewer than three vertices remain.
//
// Returns `true` if the contour required cleanup, including an already empty
// contour, or `false` if it passed `int_contour_is_simple`. Does not check or
// resolve self-intersections.
int_contour_simplify_contour :: proc(self: ^Int_Contour) -> bool {
	if int_contour_is_simple(self[:]) {
		return false
	}
	contour, _ := int_contour_simplified(self[:], self.allocator)
	defer delete(contour)
	clear(self)
	append(self, ..contour[:])
	return true
}

// Repeatedly removes vertices whose adjacent edges have a zero cross product.
//
// The first contour is treated as the outer boundary: if it collapses, the
// whole shape is cleared; collapsed later contours are removed. An already
// empty shape is left unchanged.
//
// Returns `true` if any contour required cleanup, including an already empty
// contour, or `false` if every contour passed `int_contour_is_simple`. Does
// not check or resolve self-intersections.
int_shape_simplify_contour :: proc(self: ^Int_Shape) -> bool {
	any_simplified := false
	any_empty := false

	for &contour, index in self {
		if int_contour_is_simple(contour[:]) {
			continue
		}
		any_simplified = true

		if simple_contour, ok := int_contour_simplified(contour[:], contour.allocator); ok {
			clear(&contour)
			append(&contour, ..simple_contour[:])
			delete(simple_contour)
		} else if index == 0 {
			// early out main contour is empty
			for &c in self {
				delete(c)
			}
			clear(self)
			return true
		} else {
			clear(&contour)
			any_empty = true
		}
	}

	if any_empty {
		kept := 0
		for contour in self {
			if len(contour) == 0 {
				delete(contour)
				continue
			}
			self[kept] = contour
			kept += 1
		}
		resize(self, kept)
	}

	return any_simplified
}

// Repeatedly removes vertices whose adjacent edges have a zero cross product.
//
// Shapes whose outer boundary collapses are discarded, as described for
// `int_shape_simplify_contour`. Already empty shapes and collections are left
// unchanged when no shape collapses.
//
// Returns `true` if any contour required cleanup, or `false` if every shape
// passed `int_shape_is_simple`. Does not check or resolve self-intersections.
int_shapes_simplify_contour :: proc(self: ^Int_Shapes) -> bool {
	any_simplified := false
	any_empty := false

	for &shape in self {
		if int_shape_is_simple(shape[:]) {
			continue
		}
		any_simplified = true
		if simple_shape, ok := int_shape_simplified(shape[:], shape.allocator); ok {
			int_shape_destroy(&shape)
			shape = simple_shape
		} else {
			for &contour in shape {
				delete(contour)
			}
			clear(&shape)
			any_empty = true
		}
	}

	if any_empty {
		kept := 0
		for &shape in self {
			if len(shape) == 0 {
				int_shape_destroy(&shape)
				continue
			}
			self[kept] = shape
			kept += 1
		}
		resize(self, kept)
	}

	return any_simplified
}

// Returns whether every contour passes `int_contour_is_simple`.
//
// An empty shape returns `true`. Does not validate self-intersections,
// winding, or the relationship between the outer boundary and holes.
int_shape_is_simple :: proc(self: []Int_Contour) -> bool {
	for contour in self {
		if !int_contour_is_simple(contour[:]) {
			return false
		}
	}
	return true
}

// Returns a copy with each contour cleaned using `int_contour_simplified` when
// needed.
//
// The first contour is treated as the outer boundary. `ok` is false if that
// contour collapses; collapsed later contours are omitted. An empty input
// returns an empty shape.
//
// Returns memory from `allocator`; free it with `int_shape_destroy`.
int_shape_simplified :: proc(self: []Int_Contour, allocator := context.allocator) -> (shape: Int_Shape, ok: bool) {
	shape = make(Int_Shape, 0, len(self), allocator)
	for contour, i in self {
		if int_contour_is_simple(contour[:]) {
			append(&shape, slice.clone_to_dynamic(contour[:], allocator))
		} else if simple, remains := int_contour_simplified(contour[:], allocator); remains {
			append(&shape, simple)
		} else if i == 0 {
			int_shape_destroy(&shape)
			return {}, false
		}
	}

	return shape, true
}

// Returns whether every shape passes `int_shape_is_simple`.
//
// An empty collection returns `true`. Does not check self-intersections or
// relationships between shapes.
int_shapes_is_simple :: proc(self: []Int_Shape) -> bool {
	for shape in self {
		if !int_shape_is_simple(shape[:]) {
			return false
		}
	}
	return true
}

// Returns cleaned copies of the shapes using `int_shape_simplified` when
// needed.
//
// Shapes whose outer boundary collapses are omitted. Already empty shapes are
// preserved; an empty collection returns an empty collection.
//
// Returns memory from `allocator`; free it with `int_shapes_destroy`.
int_shapes_simplified :: proc(self: []Int_Shape, allocator := context.allocator) -> Int_Shapes {
	shapes := make(Int_Shapes, 0, len(self), allocator)
	for shape in self {
		if int_shape_is_simple(shape[:]) {
			append(&shapes, int_shape_clone(shape[:], allocator))
		} else if simple, ok := int_shape_simplified(shape[:], allocator); ok {
			append(&shapes, simple)
		}
	}

	return shapes
}

// Returns `true` if there are at least three vertices and every pair of
// adjacent edges has a non-zero cross product, including at the closing edge.
//
// Consecutive duplicate points and collinear triples return `false`.
// Self-intersections are not checked: a self-intersecting contour can return
// `true` if all its local turns have non-zero cross products.
int_contour_is_simple :: proc(self: []i_float.Int_Point) -> bool {
	count := len(self)

	if count < 3 {
		return false
	}

	previous := self[count - 1]
	previous_edge := i_float.int_point_sub(previous, self[count - 2])
	for point in self {
		edge := i_float.int_point_sub(point, previous)
		if i_float.int_vector_cross_product(edge, previous_edge) == 0 {
			return false
		}
		previous_edge = edge
		previous = point
	}

	return true
}

// Returns a copy with collinear and consecutive duplicate vertices removed.
//
// Removal repeats until all adjacent edge pairs have non-zero cross products.
// `ok` is false if the input has fewer than three vertices or cleanup
// leaves fewer than three. Does not check or resolve
// self-intersections.
//
// Returns memory from `allocator`, which also holds the scratch; free the
// result with `delete`.
int_contour_simplified :: proc(
	self: []i_float.Int_Point,
	allocator := context.allocator,
) -> (
	simple: Int_Contour,
	ok: bool,
) {
	simplifier := contour_simplifier_default(allocator)
	defer contour_simplifier_destroy(&simplifier)
	return contour_simplifier_simplify_contour(&simplifier, self, allocator)
}

// Reusable scratch storage for removing collinear and duplicate vertices.
//
// Its arrays keep the allocator of `contour_simplifier_default`; free it with
// `contour_simplifier_destroy`.
Contour_Simplifier :: struct {
	nodes:     [dynamic]Node, // Owned.
	validated: [dynamic]bool, // Owned.
}

// Free it with `contour_simplifier_destroy`.
contour_simplifier_default :: proc(allocator := context.allocator) -> Contour_Simplifier {
	return {nodes = make([dynamic]Node, allocator), validated = make([dynamic]bool, allocator)}
}

contour_simplifier_destroy :: proc(self: ^Contour_Simplifier) {
	delete(self.nodes)
	delete(self.validated)
	self^ = {}
}

// Returns a cleaned contour copy with the same behavior as
// `int_contour_simplified`, reusing internal scratch allocations.
//
// Returns memory from `allocator`; free it with `delete`.
contour_simplifier_simplify_contour :: proc(
	self: ^Contour_Simplifier,
	contour: []i_float.Int_Point,
	allocator := context.allocator,
) -> (
	simple: Int_Contour,
	ok: bool,
) {
	n := len(contour)

	if n < 3 {
		return
	}

	clear(&self.validated)
	resize(&self.validated, n)

	clear(&self.nodes)
	reserve(&self.nodes, n)

	for index in 0 ..< n {
		append(&self.nodes, Node{next = (index + 1) % n, index = index, prev = (index + n - 1) % n})
	}

	first := 0
	node := self.nodes[first]
	i := 0
	for i < n {
		if self.validated[node.index] {
			node = self.nodes[node.next]
			continue
		}

		p0 := contour[node.prev]
		p1 := contour[node.index]
		p2 := contour[node.next]

		if i_float.int_vector_cross_product(i_float.int_point_sub(p1, p0), i_float.int_point_sub(p2, p1)) == 0 {
			n -= 1
			if n < 3 {
				return
			}

			// remove node
			self.nodes[node.prev].next = node.next
			self.nodes[node.next].prev = node.prev

			if node.index == first {
				first = node.next
			}

			node = self.nodes[node.prev]

			if self.validated[node.prev] {
				i -= 1
				self.validated[node.prev] = false
			}

			if self.validated[node.next] {
				i -= 1
				self.validated[node.next] = false
			}

			if self.validated[node.index] {
				i -= 1
				self.validated[node.index] = false
			}
		} else {
			self.validated[node.index] = true
			i += 1
			node = self.nodes[node.next]
		}
	}

	buffer := make(Int_Contour, n, allocator)
	node = self.nodes[first]
	for &item in buffer {
		item = contour[node.index]
		node = self.nodes[node.next]
	}

	return buffer, true
}

// One vertex of the cyclic list `contour_simplifier_simplify_contour` walks:
// indices into the contour.
@(private = "file")
Node :: struct {
	next:  int,
	index: int,
	prev:  int,
}
