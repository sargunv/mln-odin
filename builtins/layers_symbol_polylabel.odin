package mln_builtins

import "core:math"
import "core:math/linalg"
import "core:slice"
import "mln:support"

// A polygon's pole of inaccessibility, the interior point farthest from its
// outline, by mapbox/polylabel's algorithm.
//
// A polygon is a list of closed rings: the exterior ring, then the holes.

// get squared distance from a point to a segment
@(private, require_results)
seg_dist_sq :: proc(p, a, b: [2]f64) -> f64 {
	nearest := a
	d := b - a

	if d != {} {
		t := linalg.dot(p - a, d) / linalg.length2(d)

		if t > 1.0 {
			nearest = b
		} else if t > 0.0 {
			nearest += d * t
		}
	}

	return linalg.length2(p - nearest)
}

// signed distance from point to polygon outline (negative if point is
// outside)
@(private, require_results)
point_to_polygon_dist :: proc(point: [2]f64, polygon: [][dynamic][2]f64) -> f64 {
	inside := false
	min_dist_sq := math.INF_F64

	for ring in polygon {
		j := len(ring) - 1
		for a, i in ring {
			b := ring[j]

			if (a.y > point.y) != (b.y > point.y) && (point.x < (b.x - a.x) * (point.y - a.y) / (b.y - a.y) + a.x) {
				inside = !inside
			}

			min_dist_sq = support.min_num(min_dist_sq, seg_dist_sq(point, a, b))
			j = i
		}
	}

	return (1.0 if inside else -1.0) * math.sqrt(min_dist_sq)
}

// A square of the grid that covers the polygon.
@(private)
Cell :: struct {
	// cell center
	c:   [2]f64,
	// half the cell size
	h:   f64,
	// distance from cell center to polygon
	d:   f64,
	// max distance to polygon within a cell
	max: f64,
}

@(private, require_results)
cell_make :: proc(c_: [2]f64, h: f64, polygon: [][dynamic][2]f64) -> Cell {
	d := point_to_polygon_dist(c_, polygon)
	return {c = c_, h = h, d = d, max = d + h * math.SQRT_TWO}
}

// The order of the cells in the queue: by `max`.
@(private = "file", require_results)
cell_cmp :: proc(a, b: Cell) -> slice.Ordering {
	return support.total_cmp(a.max, b.max)
}

// Adds `cell` to the heap `queue_`. The order in which cells of equal `max`
// leave it decides which pole of a symmetric polygon is found;
// `core:container/priority_queue` has another.
@(private = "file")
cell_queue_push :: proc(queue_: ^[dynamic]Cell, cell: Cell) {
	append(queue_, cell)
	cell_queue_sift_up(queue_[:], len(queue_) - 1)
}

// Takes the greatest cell out of the heap.
@(private = "file")
cell_queue_pop :: proc(queue_: ^[dynamic]Cell) -> (cell: Cell, ok: bool) {
	cell = pop_safe(queue_) or_return
	if len(queue_) == 0 {
		return cell, true
	}
	cell, queue_[0] = queue_[0], cell
	// The cell goes down to a leaf, then back up.
	end := len(queue_)
	position := 0
	sifted := queue_[0]
	child := 1
	for child <= max(end - 2, 0) {
		if cell_cmp(queue_[child], queue_[child + 1]) != .Greater {
			child += 1
		}
		queue_[position] = queue_[child]
		position = child
		child = 2 * position + 1
	}
	if child == end - 1 {
		queue_[position] = queue_[child]
		position = child
	}
	queue_[position] = sifted
	cell_queue_sift_up(queue_[:], position)
	return cell, true
}

// Moves the cell at `position` up to where no parent is less.
@(private = "file")
cell_queue_sift_up :: proc(queue_: []Cell, position: int) {
	position := position
	sifted := queue_[position]
	for position > 0 {
		parent := (position - 1) / 2
		if cell_cmp(sifted, queue_[parent]) != .Greater {
			break
		}
		queue_[position] = queue_[parent]
		position = parent
	}
	queue_[position] = sifted
}

// get polygon centroid, or none for an empty polygon or outer ring
@(private)
centroid_cell :: proc(polygon: [][dynamic][2]f64) -> (cell: Cell, ok: bool) {
	area := 0.0
	c_ := [2]f64{0.0, 0.0}
	if len(polygon) == 0 {
		return {}, false
	}
	ring := polygon[0]

	j := len(ring) - 1
	for a, i in ring {
		b := ring[j]
		f := linalg.cross(a, b)
		c_ += (a + b) * f
		area += f * 3.0
		j = i
	}

	centre: [2]f64
	if area == 0.0 {
		if len(ring) == 0 {
			return {}, false
		}
		centre = ring[0]
	} else {
		centre = c_ / area
	}
	return cell_make(centre, 0.0, polygon), true
}

// The bounding box of `ring`.
@(private = "file")
envelope :: proc(ring: [][2]f64) -> (min_, max_: [2]f64) {
	min_ = {math.INF_F64, math.INF_F64}
	max_ = {math.NEG_INF_F64, math.NEG_INF_F64}
	for point in ring {
		if min_.x > point.x {
			min_.x = point.x
		}
		if min_.y > point.y {
			min_.y = point.y
		}
		if max_.x < point.x {
			max_.x = point.x
		}
		if max_.y < point.y {
			max_.y = point.y
		}
	}
	return min_, max_
}

// The pole of inaccessibility of `polygon`, to within `precision`, or none
// for an empty polygon or outer ring.
@(private)
polylabel :: proc(polygon: [][dynamic][2]f64, precision: f64) -> (pole: [2]f64, ok: bool) {
	// find the bounding box of the outer ring
	if len(polygon) == 0 {
		return {}, false
	}
	min_, max_ := envelope(polygon[0][:])

	size := max_ - min_

	cell_size := support.min_num(size.x, size.y)
	h := cell_size / 2.0

	// a priority queue of cells in order of their "potential" (max distance
	// to polygon)
	cell_queue := make([dynamic]Cell)
	defer delete(cell_queue)

	if cell_size == 0.0 {
		return min_, true
	}

	// cover polygon with initial cells
	for x := min_.x; x < max_.x; x += cell_size {
		for y := min_.y; y < max_.y; y += cell_size {
			cell_queue_push(&cell_queue, cell_make({x + h, y + h}, h, polygon))
		}
	}

	// take centroid as the first best guess
	best_cell := centroid_cell(polygon) or_return

	// special case for rectangular polygons
	bbox_cell := cell_make(min_ + size / 2.0, 0.0, polygon)
	if bbox_cell.d > best_cell.d {
		best_cell = bbox_cell
	}

	// pick the most promising cell from the queue
	for cell in cell_queue_pop(&cell_queue) {
		// update the best cell if we found a better one
		if cell.d > best_cell.d {
			best_cell = cell
		}

		// do not drill down further if there's no chance of a better solution
		if cell.max - best_cell.d <= precision {
			continue
		}

		// split the cell into four cells
		h = cell.h / 2.0
		cell_queue_push(&cell_queue, cell_make(cell.c - h, h, polygon))
		cell_queue_push(&cell_queue, cell_make({cell.c.x + h, cell.c.y - h}, h, polygon))
		cell_queue_push(&cell_queue, cell_make({cell.c.x - h, cell.c.y + h}, h, polygon))
		cell_queue_push(&cell_queue, cell_make(cell.c + h, h, polygon))
	}

	return best_cell.c, true
}
