package mln_plugins_clip

// Tile-space geometry clipping of polygons, line strings and points.

import "base:runtime"
import "core:math/linalg"
import "core:slice"
import "mln:support"
import i_float "mln:third_party/i_float"
import i_overlay "mln:third_party/i_overlay"
import i_shape "mln:third_party/i_shape"

// Axis-aligned tile-space bounding box `[min_x, min_y, max_x, max_y]`.
@(private)
B_Box :: [4]i32

@(private)
bbox_from_i16 :: proc(b: [4]i16) -> B_Box {
	return ([4]i32)(b)
}

@(private)
bboxes_overlap :: proc(a, b: B_Box) -> bool {
	return a[0] <= b[2] && a[2] >= b[0] && a[1] <= b[3] && a[3] >= b[1]
}

@(private = "file")
bbox_union :: proc(a: Maybe(B_Box), b: B_Box) -> B_Box {
	a_, ok := a.?
	if !ok {
		return b
	}
	return {min(a_[0], b[0]), min(a_[1], b[1]), max(a_[2], b[2]), max(a_[3], b[3])}
}

@(private = "file")
contour_bbox :: proc(contour: []i_float.Int_Point) -> (bbox: B_Box, ok: bool) {
	if len(contour) == 0 {
		return {}, false
	}
	first := contour[0]
	min_x, min_y, max_x, max_y := first.x, first.y, first.x, first.y
	for p in contour[1:] {
		min_x = min(min_x, p.x)
		min_y = min(min_y, p.y)
		max_x = max(max_x, p.x)
		max_y = max(max_y, p.y)
	}
	return B_Box{min_x, min_y, max_x, max_y}, true
}

@(private = "file")
ring_bbox :: proc(ring: [][2]i16) -> (bbox: B_Box, ok: bool) {
	if len(ring) == 0 {
		return {}, false
	}
	min_ := ([2]i32)(ring[0])
	max_ := min_
	for p in ring[1:] {
		min_ = linalg.min(min_, ([2]i32)(p))
		max_ = linalg.max(max_, ([2]i32)(p))
	}
	return B_Box{min_.x, min_.y, max_.x, max_.y}, true
}

// Twice the signed area of a closed or open ring in tile space (y-down).
// Positive for clockwise outer rings in MVT v2 / GeoJSON tile coordinates,
// negative for counter-clockwise holes.
@(private)
signed_area_2x :: proc(ring: [][2]i16) -> i64 {
	if len(ring) < 3 {
		return 0
	}
	sum: i64
	prev := ring[len(ring) - 1]
	for curr in ring {
		sum += i64(prev.x) * i64(curr.y) - i64(curr.x) * i64(prev.y)
		prev = curr
	}
	return sum
}

@(private = "file")
clamp_point :: proc(p: i_float.Int_Point) -> [2]i16 {
	return {i16(clamp(p.x, i32(min(i16)), i32(max(i16)))), i16(clamp(p.y, i32(min(i16)), i32(max(i16))))}
}

// Result of clipping one target feature against a `Clip_Mask`.
//
// Free with `clip_outcome_destroy`.
@(private)
Clip_Outcome :: union #no_nil {
	// Feature was not modified and can pass through untouched.
	Clip_Outcome_Unchanged,
	// Feature was completely clipped away and should be dropped.
	Clip_Outcome_Dropped,
	// Feature geometry was replaced with these rings. Owned, rings too, by
	// the array's allocator.
	[dynamic][dynamic][2]i16,
}
@(private)
Clip_Outcome_Unchanged :: struct {}
@(private)
Clip_Outcome_Dropped :: struct {}

@(private)
rings_destroy :: proc(rings: ^[dynamic][dynamic][2]i16) {
	for ring in rings {
		delete(ring)
	}
	delete(rings^)
	rings^ = nil
}

@(private, require_results)
rings_equal :: proc(a, b: [][dynamic][2]i16) -> bool {
	if len(a) != len(b) {
		return false
	}
	for ring, i in a {
		if !slice.equal(ring[:], b[i][:]) {
			return false
		}
	}
	return true
}

// The outcome of a clip that kept `out_rings`, `changed` or not. Takes
// ownership of `out_rings`.
@(private = "file", require_results)
outcome_from_rings :: proc(out_rings: [dynamic][dynamic][2]i16, changed: bool) -> Clip_Outcome {
	out_rings := out_rings
	if !changed {
		rings_destroy(&out_rings)
		return Clip_Outcome_Unchanged{}
	} else if len(out_rings) == 0 {
		rings_destroy(&out_rings)
		return Clip_Outcome_Dropped{}
	}
	return out_rings
}

// Adds the rings of 3 points or more to `overlay` as subject paths. Its
// scratch comes from `allocator`.
@(private = "file")
overlay_add_rings :: proc(overlay: ^i_overlay.Overlay, rings: [][dynamic][2]i16, allocator: runtime.Allocator) {
	path := make(i_shape.Int_Path, allocator)
	defer delete(path)
	for ring in rings {
		if len(ring) < 3 {
			continue
		}
		clear(&path)
		for p in ring {
			append(&path, i_float.Int_Point{i32(p.x), i32(p.y)})
		}
		i_overlay.overlay_add_path_iter(overlay, path[:], .Subject)
	}
}

// Returns memory from `allocator`; free with `clip_outcome_destroy`.
@(private, require_results)
clip_outcome_clone :: proc(outcome: ^Clip_Outcome, allocator := context.allocator) -> Clip_Outcome {
	rings, ok := outcome.([dynamic][dynamic][2]i16)
	if !ok {
		return outcome^
	}
	cloned := make([dynamic][dynamic][2]i16, 0, len(rings), allocator)
	for ring in rings {
		append(&cloned, slice.clone_to_dynamic(ring[:], allocator))
	}
	return cloned
}

// Frees a replaced geometry's rings.
@(private)
clip_outcome_destroy :: proc(outcome: ^Clip_Outcome) {
	if rings, ok := &outcome.([dynamic][dynamic][2]i16); ok {
		rings_destroy(rings)
	}
	outcome^ = {}
}

// Normalized union of all polygon shapes from a tile's auxiliary clip layer.
// Free with `clip_mask_destroy`.
@(private)
Clip_Mask :: struct {
	shapes:     [dynamic]i_shape.Int_Shape, // Owned, contours too.
	bboxes:     [dynamic]B_Box, // Owned.
	union_bbox: Maybe(B_Box),
	allocator:  runtime.Allocator,
}

// Builds a normalized clip mask from raw polygon rings collected from the
// auxiliary tile. Overlapping clip polygons are unioned into disjoint
// canonical shapes (outer CW y-down, holes CCW y-down).
//
// Returns memory from `allocator`; free with `clip_mask_destroy`.
@(private)
clip_mask_from_rings :: proc(rings: [][dynamic][2]i16, allocator := context.allocator) -> Clip_Mask {
	mask := Clip_Mask {
		shapes    = make([dynamic]i_shape.Int_Shape, allocator),
		bboxes    = make([dynamic]B_Box, allocator),
		allocator = allocator,
	}
	total_pts := 0
	for ring in rings {
		total_pts += len(ring)
	}
	if total_pts < 3 {
		return mask
	}
	overlay := i_overlay.overlay_make(total_pts, allocator)
	defer i_overlay.overlay_destroy(&overlay)
	overlay_add_rings(&overlay, rings, allocator)
	raw_shapes := i_overlay.overlay_overlay(&overlay, .Subject, .Non_Zero, allocator)
	defer delete(raw_shapes)
	reserve(&mask.shapes, len(raw_shapes))
	reserve(&mask.bboxes, len(raw_shapes))
	for &shape in raw_shapes {
		bbox: B_Box
		has_bbox: bool
		if len(shape) > 0 {
			bbox, has_bbox = contour_bbox(shape[0][:])
		}
		if !has_bbox {
			i_shape.int_shape_destroy(&shape)
			continue
		}
		mask.union_bbox = bbox_union(mask.union_bbox, bbox)
		append(&mask.shapes, shape)
		append(&mask.bboxes, bbox)
	}
	return mask
}

@(private)
clip_mask_destroy :: proc(mask: ^Clip_Mask) {
	i_shape.int_shapes_destroy(&mask.shapes)
	delete(mask.bboxes)
	mask^ = {}
}

// Returns whether `point` lies inside (or on the boundary of, when
// `include_boundary` is true) this clip mask.
@(private = "file")
clip_mask_contains_point :: proc(mask: ^Clip_Mask, point: [2]i16, include_boundary: bool) -> bool {
	px := i32(point.x)
	py := i32(point.y)
	for shape, i in mask.shapes {
		bbox := mask.bboxes[i]
		if px < bbox[0] || px > bbox[2] || py < bbox[1] || py > bbox[3] {
			continue
		}
		if point_in_shape(px, py, shape[:], include_boundary) {
			return true
		}
	}
	return false
}

// Clips a point or multipoint feature.
//
// The outcome's rings come from `allocator`; free with `clip_outcome_destroy`.
@(private)
clip_mask_clip_points :: proc(
	mask: ^Clip_Mask,
	rings: [][dynamic][2]i16,
	mode: Clip_Mode,
	allocator := context.allocator,
) -> Clip_Outcome {
	out_rings := make([dynamic][dynamic][2]i16, 0, len(rings), allocator)
	changed := false
	include_boundary := mode == .Include
	for ring in rings {
		kept := make([dynamic][2]i16, 0, len(ring), allocator)
		for pt in ring {
			inside := clip_mask_contains_point(mask, pt, include_boundary)
			keep := inside if mode == .Include else !inside
			if keep {
				append(&kept, pt)
			} else {
				changed = true
			}
		}
		if len(kept) > 0 {
			append(&out_rings, kept)
		} else {
			delete(kept)
		}
	}
	return outcome_from_rings(out_rings, changed)
}

// Clips a line string or multi-line-string feature.
//
// The outcome's rings come from `allocator`; free with `clip_outcome_destroy`.
@(private)
clip_mask_clip_lines :: proc(
	mask: ^Clip_Mask,
	rings: [][dynamic][2]i16,
	mode: Clip_Mode,
	allocator := context.allocator,
) -> Clip_Outcome {
	rule := i_overlay.Clip_Rule {
		invert            = mode == .Exclude,
		boundary_included = mode == .Include,
	}
	out_rings := make([dynamic][dynamic][2]i16, 0, len(rings), allocator)
	changed := false
	// The shapes a ring may cross, whose contours stay the mask's.
	overlapping := make([dynamic]i_shape.Int_Shape, allocator)
	defer delete(overlapping)
	path := make(i_shape.Int_Path, allocator)
	defer delete(path)
	for ring in rings {
		bbox, has_bbox := ring_bbox(ring[:])
		if !has_bbox || len(ring) < 2 {
			changed = true
			continue
		}
		clear(&overlapping)
		for shape, i in mask.shapes {
			if bboxes_overlap(bbox, mask.bboxes[i]) {
				append(&overlapping, shape)
			}
		}
		if len(overlapping) == 0 {
			switch mode {
			case .Exclude:
				append(&out_rings, slice.clone_to_dynamic(ring[:], allocator))
			case .Include:
				changed = true
			}
			continue
		}
		clear(&path)
		for p in ring {
			append(&path, i_float.Int_Point{i32(p.x), i32(p.y)})
		}
		clipped := i_overlay.int_clip_clip_path(overlapping[:], path[:], .Non_Zero, rule, allocator)
		defer {
			for piece in clipped {
				delete(piece)
			}
			delete(clipped)
		}
		if len(clipped) == 1 && slice.equal(clipped[0][:], path[:]) {
			append(&out_rings, slice.clone_to_dynamic(ring[:], allocator))
		} else {
			changed = true
			for piece in clipped {
				if len(piece) >= 2 {
					out_ring := make([dynamic][2]i16, 0, len(piece), allocator)
					for p in piece {
						append(&out_ring, clamp_point(p))
					}
					append(&out_rings, out_ring)
				}
			}
		}
	}
	return outcome_from_rings(out_rings, changed)
}

// Clips a polygon or multipolygon feature.
//
// Each polygon (an outer ring and its holes) of a multipolygon, such as a
// merged building layer, is first tested against the clip shapes' bounding
// boxes, so that one that overlaps none passes through without an overlay.
//
// The outcome's rings come from `allocator`; free with `clip_outcome_destroy`.
@(private)
clip_mask_clip_polygons :: proc(
	mask: ^Clip_Mask,
	rings: [][dynamic][2]i16,
	mode: Clip_Mode,
	allocator := context.allocator,
) -> Clip_Outcome {
	if len(rings) == 0 {
		return Clip_Outcome_Dropped{}
	}
	rule := i_overlay.Overlay_Rule.Intersect if mode == .Include else .Difference

	// Group rings into `(outer, holes..)` ranges when rings follow MVT v2
	// winding (outer positive area, followed by negative-area holes).
	polygons, grouped := group_polygon_rings(rings, allocator)
	if !grouped {
		// Non-standard winding: run `i_overlay` on the entire feature.
		return clip_mask_clip_polygon_slice(mask, rings, rule, allocator)
	}
	defer delete(polygons)

	out_rings := make([dynamic][dynamic][2]i16, 0, len(rings), allocator)
	any_modified := false
	overlapping := make([dynamic]int, allocator)
	defer delete(overlapping)

	for range in polygons {
		poly := rings[range.start:range.end]
		bbox, has_bbox := ring_bbox(poly[0][:])
		if !has_bbox {
			any_modified = true
			continue
		}
		clear(&overlapping)
		for clip_bbox, idx in mask.bboxes {
			if bboxes_overlap(bbox, clip_bbox) {
				append(&overlapping, idx)
			}
		}
		if len(overlapping) == 0 {
			switch mode {
			case .Exclude:
				for ring in poly {
					append(&out_rings, slice.clone_to_dynamic(ring[:], allocator))
				}
			case .Include:
				any_modified = true
			}
			continue
		}

		clipped := clip_mask_run_polygon_overlay(mask, poly, overlapping[:], rule, allocator)
		// The rings move into `out_rings`.
		defer delete(clipped)
		if !rings_equal(clipped[:], poly) {
			any_modified = true
		}
		append(&out_rings, ..clipped[:])
	}

	return outcome_from_rings(out_rings, any_modified)
}

// The outcome's rings come from `allocator`.
@(private = "file")
clip_mask_clip_polygon_slice :: proc(
	mask: ^Clip_Mask,
	rings: [][dynamic][2]i16,
	rule: i_overlay.Overlay_Rule,
	allocator := context.allocator,
) -> Clip_Outcome {
	all_clip := make([dynamic]int, 0, len(mask.shapes), allocator)
	defer delete(all_clip)
	for i in 0 ..< len(mask.shapes) {
		append(&all_clip, i)
	}
	clipped := clip_mask_run_polygon_overlay(mask, rings, all_clip[:], rule, allocator)
	if len(clipped) == 0 {
		delete(clipped)
		return Clip_Outcome_Dropped{}
	}
	return clipped
}

// Returns memory from `allocator`: free each ring, then the array.
@(private = "file")
clip_mask_run_polygon_overlay :: proc(
	mask: ^Clip_Mask,
	subject_rings: [][dynamic][2]i16,
	clip_indices: []int,
	rule: i_overlay.Overlay_Rule,
	allocator := context.allocator,
) -> [dynamic][dynamic][2]i16 {
	subj_pts := 0
	for ring in subject_rings {
		subj_pts += len(ring)
	}
	clip_pts := 0
	for i in clip_indices {
		for contour in mask.shapes[i] {
			clip_pts += len(contour)
		}
	}
	overlay := i_overlay.overlay_make(subj_pts + clip_pts, allocator)
	defer i_overlay.overlay_destroy(&overlay)
	overlay_add_rings(&overlay, subject_rings, allocator)
	for clip_idx in clip_indices {
		for contour in mask.shapes[clip_idx] {
			i_overlay.overlay_add_path_iter(&overlay, contour[:], .Clip)
		}
	}
	shapes := i_overlay.overlay_overlay(&overlay, rule, .Non_Zero, allocator)
	defer i_shape.int_shapes_destroy(&shapes)
	result := make([dynamic][dynamic][2]i16, 0, len(shapes), allocator)
	for shape in shapes {
		for contour in shape {
			if len(contour) < 3 {
				continue
			}
			ring := make([dynamic][2]i16, 0, len(contour) + 1, allocator)
			for p in contour {
				append(&ring, clamp_point(p))
			}
			append(&ring, ring[0])
			append(&result, ring)
		}
	}
	return result
}

// Groups rings into contiguous `(outer, holes...)` ranges when every outer
// ring has strictly positive signed area and holes follow their outer ring.
// `ok` is false if the first ring has non-positive area
// (non-standard winding).
//
// Returns memory from `allocator`.
@(private = "file")
group_polygon_rings :: proc(
	rings: [][dynamic][2]i16,
	allocator := context.allocator,
) -> (
	polygons: [dynamic]support.Range(int),
	ok: bool,
) {
	ranges := make([dynamic]support.Range(int), allocator)
	start: Maybe(int)
	for ring, idx in rings {
		area := signed_area_2x(ring[:])
		if area > 0 {
			if prev_start, started := start.?; started {
				append(&ranges, support.Range(int){prev_start, idx})
			}
			start = idx
		} else if start == nil {
			delete(ranges)
			return {}, false
		}
	}
	if prev_start, started := start.?; started {
		append(&ranges, support.Range(int){prev_start, len(rings)})
	}
	return ranges, true
}

// Exact integer point-in-polygon test against a normalized `Int_Shape`
// (`shape[0]` is outer contour, `shape[1:]` are holes).
@(private = "file")
point_in_shape :: proc(px, py: i32, shape: []i_shape.Int_Contour, include_boundary: bool) -> bool {
	if len(shape) == 0 {
		return false
	}
	outer, holes := shape[0], shape[1:]
	switch point_in_contour(px, py, outer[:]) {
	case .Outside:
		return false
	case .On_Boundary:
		return include_boundary
	case .Inside:
	}
	for hole in holes {
		switch point_in_contour(px, py, hole[:]) {
		case .Inside:
			return false
		case .On_Boundary:
			return include_boundary
		case .Outside:
		}
	}
	return true
}

@(private = "file")
Contour_Test :: enum {
	Outside,
	On_Boundary,
	Inside,
}

@(private = "file")
point_in_contour :: proc(px, py: i32, contour: []i_float.Int_Point) -> Contour_Test {
	if len(contour) < 3 {
		return .Outside
	}
	px64 := i64(px)
	py64 := i64(py)
	inside := false
	prev := contour[len(contour) - 1]
	for curr in contour {
		x1, y1 := i64(prev.x), i64(prev.y)
		x2, y2 := i64(curr.x), i64(curr.y)
		if point_on_segment(px64, py64, x1, y1, x2, y2) {
			return .On_Boundary
		}
		if (y1 > py64) != (y2 > py64) {
			lhs := (px64 - x1) * (y2 - y1)
			rhs := (x2 - x1) * (py64 - y1)
			crosses_right := lhs < rhs if y2 > y1 else lhs > rhs
			if crosses_right {
				inside = !inside
			}
		}
		prev = curr
	}
	return .Inside if inside else .Outside
}

@(private = "file")
point_on_segment :: proc(px, py, x1, y1, x2, y2: i64) -> bool {
	if px < min(x1, x2) || px > max(x1, x2) || py < min(y1, y2) || py > max(y1, y2) {
		return false
	}
	return (x2 - x1) * (py - y1) == (y2 - y1) * (px - x1)
}
