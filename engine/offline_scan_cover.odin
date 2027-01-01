package mln_engine

// The tiles that a geometry in a world square covers. Built only with the
// cache database (`HAS_CACHE_DATABASE`).
//
// Tile coordinates outside the `i64` range (or NaN) saturate
// (`support.saturating_cast`).

@(require) import "base:intrinsics" // feature: sqlite-cache
@(require) import "base:runtime" // feature: sqlite-cache
@(require) import "core:container/queue" // feature: sqlite-cache
@(require) import "core:math" // feature: sqlite-cache
@(require) import "core:slice" // feature: sqlite-cache
@(require) import mln_style "mln:style" // feature: sqlite-cache
@(require) import "mln:support" // feature: sqlite-cache
@(require) import geo_types "mln:third_party/geo_types" // feature: sqlite-cache
@(require) import i_float "mln:third_party/i_float" // feature: sqlite-cache
@(require) import i_overlay "mln:third_party/i_overlay" // feature: sqlite-cache

when HAS_CACHE_DATABASE {
	@(private = "file")
	Bounds :: [dynamic]Bound

	// The bounds that start in each tile row, in the rows' order.
	@(private = "file")
	Bounds_Map :: mln_style.Sorted_Map(u64, Bounds)

	// A chain of points from a local minimum to a local maximum. `winding`
	// indicates the direction of the original geometry.
	//
	// Free it with `bound_destroy`.
	@(private = "file")
	Bound :: struct {
		points:        [dynamic][2]f64, // Owned.
		current_point: int,
		winding:       i8,
	}

	@(private = "file")
	bound_destroy :: proc(self: ^Bound) {
		delete(self.points)
		self^ = {}
	}

	// Also the edge table's `destroy_v`.
	@(private = "file")
	bounds_destroy :: proc(self: ^Bounds) {
		support.destroy_all(self[:], bound_destroy)
		delete(self^)
		self^ = nil
	}

	// The bounds that start in row `y`, an empty list from the table's
	// allocator where it had none. Borrowed: valid until the table gains a row.
	@(private = "file")
	bounds_map_at :: proc(et: ^Bounds_Map, y: u64) -> ^Bounds {
		return mln_style.sorted_map_get_or_insert_with(
			et,
			y,
			proc(et: ^Bounds_Map) -> Bounds {return make(Bounds, et.allocator)},
			et,
		)
	}

	// Compute the interpolated x coordinate at y for the current edge.
	@(private = "file", require_results)
	bound_interpolate :: proc(self: ^Bound, y: u64) -> f64 {
		p0 := self.points[self.current_point]
		p1 := self.points[self.current_point + 1]

		d := p1 - p0
		x := p0.x
		yf := f64(y)
		if d.x == 0.0 {
			return x
		} else if d.y == 0.0 {
			return p0.x if yf <= p0.y else p1.x
		}
		if yf < p0.y {
			return x
		}
		if yf > p1.y {
			return p1.x
		}
		return (d.x / d.y) * (yf - p0.y) + p0.x
	}

	@(private = "file")
	Point_List :: [dynamic][2]f64

	@(private = "file")
	Tile_Span :: struct {
		xmin:    i64,
		xmax:    i64,
		winding: i8,
	}

	// Reorder a ring of points such that it starts at a point with a local
	// minimum y-coordinate.
	@(private = "file")
	start_list_on_local_minimum :: proc(points: ^Point_List) {
		// Iterators are indices; the caller guarantees `len(points) >= 2`.
		end := len(points)
		prev_pt := end - 2
		pt := 0
		next_pt := pt + 1
		for pt != end {
			if (points[pt].y <= points[prev_pt].y) && (points[pt].y < points[next_pt].y) {
				break
			}
			prev_pt = pt
			pt += 1
			next_pt += 1
			if next_pt == end {
				next_pt = 1
			}
		}
		if pt == end {
			return
		}
		// Re-close linear rings with first_pt = last_pt
		if last, first := points[end - 1], points[0]; last == first {
			pop(points)
		}
		slice.rotate_left(points[:], pt)
		if len(points) > 0 {
			append(points, points[0])
		}
	}

	// Create a bound towards a local maximum point, starting from `pt`.
	// Traverse from current `pt` until the next point changes y-direction, and
	// copy all points from start to end (inclusive) into a `Bound`. Returns
	// memory from `allocator`; free it with `bound_destroy`.
	@(private = "file", require_results)
	create_bound_towards_maximum :: proc(points: [][2]f64, pt: ^int, allocator := context.allocator) -> Bound {
		if len(points) - pt^ < 2 {
			return {}
		}

		begin := pt^
		next_pt := begin + 1
		for points[pt^].y <= points[next_pt].y {
			pt^ += 1
			next_pt += 1
			if next_pt == len(points) {
				pt^ += 1
				break
			}
		}

		pt_distance := next_pt - begin
		if pt_distance < 2 {
			return {}
		}

		return {
			points  = slice.clone_to_dynamic(points[begin:next_pt], allocator),
			// Purely horizontal bounds (first.y == last.y) do not cross scanlines and
			// must not alter the non-zero winding count.
			winding = i8(points[begin].y < points[next_pt - 1].y),
		}
	}

	// Create a bound towards a local minimum point, starting from `pt`.
	// Traverse from current `pt` until the next point changes y-direction, and
	// copy all points from start to end (inclusive) into a `Bound`. Returns
	// memory from `allocator`; free it with `bound_destroy`.
	@(private = "file", require_results)
	create_bound_towards_minimum :: proc(points: [][2]f64, pt: ^int, allocator := context.allocator) -> Bound {
		if len(points) - pt^ < 2 {
			return {}
		}

		begin := pt^
		next_pt := begin + 1
		for points[pt^].y > points[next_pt].y {
			pt^ += 1
			next_pt += 1
			if next_pt == len(points) {
				pt^ += 1
				break
			}
		}

		pt_distance := next_pt - begin
		if pt_distance < 2 {
			return {}
		}
		// For bounds that start at a max, reverse copy so that all bounds start at a min
		bnd := Bound {
			points = slice.clone_to_dynamic(points[begin:next_pt], allocator),
		}
		slice.reverse(bnd.points[:])
		bnd.winding = -i8(bnd.points[0].y < bnd.points[pt_distance - 1].y)
		return bnd
	}

	// The tile row of a bound's first point at `y`, clamped to `0..=max_tile`.
	// A NaN `y` gives row 0.
	@(private = "file", require_results)
	start_row :: proc(y: f64, max_tile: f64) -> u64 {
		return support.saturating_cast(u64, support.floor(mln_style.clamp_f64(y, 0.0, max_tile)))
	}

	// Given a set of points (ring or list) representing a shape, compute a set
	// of `Bound`s, where each `Bound` represents edges going from a local minima
	// to a local maxima point. The `Bounds_Map` is an edge table indexed on the
	// starting Y-tile of each `Bound`; the bounds it gains come from its
	// allocator.
	@(private = "file")
	build_bounds_map :: proc(points: ^Point_List, max_tile: u64, et: ^Bounds_Map, closed: bool) {
		if len(points) < 2 {
			return
		}
		// While traversing closed rings, start the bounds at a local minimum.
		// (For linestrings the starting point is always a local maxima/minima)
		if closed {
			start_list_on_local_minimum(points)
		}

		points_iter := 0
		for points_iter != len(points) {
			to_max := create_bound_towards_maximum(points[:], &points_iter, et.allocator)
			to_min := create_bound_towards_minimum(points[:], &points_iter, et.allocator)

			// A bound of fewer than two points is the zero value, which owns nothing.
			if len(to_max.points) >= 2 {
				// Projections may result in values beyond the bounds, clamp to max tile coordinates
				y := start_row(to_max.points[0].y, f64(max_tile))
				append(bounds_map_at(et, y), to_max)
			}
			if len(to_min.points) >= 2 {
				y := start_row(to_min.points[0].y, f64(max_tile))
				append(bounds_map_at(et, y), to_min)
			}
		}
		assert(points_iter == len(points))
	}

	@(private = "file")
	update_span :: proc(xp: ^Tile_Span, x: f64) {
		xp.xmin = min(xp.xmin, support.saturating_cast(i64, support.floor(x)))
		xp.xmax = max(xp.xmax, support.saturating_cast(i64, support.ceil(x)))
	}

	// Use the active bounds, an accumulation of all bounds that enter the y tile
	// row, or start in that row.
	// Iterate all points of a bound until it exits the row (or ends) and compute
	// the set of X tiles it spans across. The winding direction of the bound is
	// also captured for each span to later fill tiles between bounds for
	// polygons.
	//
	// Destroys the bounds that it removes from `active_bounds`. Returns memory
	// from `allocator`.
	@(private = "file", require_results)
	scan_row :: proc(y: u64, active_bounds: ^Bounds, is_closed: bool, allocator := context.allocator) -> []Tile_Span {
		tile_range := make([dynamic]Tile_Span, 0, len(active_bounds), allocator)

		// The bottom of the row.
		y1 := y + 1
		for &b in active_bounds {
			xp := Tile_Span {
				xmin    = max(i64),
				xmax    = min(i64),
				winding = b.winding,
			}
			x: f64
			num_edges := max(len(b.points) - 1, 0)
			for b.current_point < num_edges {
				x = bound_interpolate(&b, y)
				update_span(&xp, x)

				// If this edge ends beyond the current row, find the x-intercept
				// where it exits the row
				p1 := b.points[b.current_point + 1]
				if p1.y > f64(y1) {
					x = bound_interpolate(&b, y1)
					update_span(&xp, x)
					break
				} else if b.current_point == num_edges - 1 {
					// For last edge, consider x-intercept at the end of the edge.
					x = p1.x
					update_span(&xp, x)
				}
				b.current_point += 1
			}
			// An open geometry (point or vertical line) on an exact tile-column
			// boundary produces `floor(x) == ceil(x)`; assign it to column `floor(x)`.
			if !is_closed && xp.xmin == xp.xmax {
				xp.xmax = intrinsics.saturating_add(xp.xmin, 1)
			}
			append(&tile_range, xp)
		}
		// Erase bounds in the active table whose current edge ends inside this row,
		// or there are no more edges
		kept := 0
		for &bound in active_bounds {
			if bound.current_point == max(len(bound.points) - 1, 0) && bound.points[bound.current_point].y <= f64(y1) {
				bound_destroy(&bound)
				continue
			}
			active_bounds[kept] = bound
			kept += 1
		}
		resize(active_bounds, kept)
		// Sort the X-extents of each crossing bound by x_min, x_max
		slice.sort_by_cmp(tile_range[:], proc(a, b: Tile_Span) -> slice.Ordering {
			if order := slice.cmp(a.xmin, b.xmin); order != .Equal {
				return order
			}
			return slice.cmp(a.xmax, b.xmax)
		})

		return tile_range[:]
	}

	// Maps a geometry's points to tile coordinates.
	@(private)
	Scan_Projection :: struct {
		scale: f64,
		// The box whose south edge, and east edge unless `wraps`, belong to the
		// tiles inside it. nil: no edge does.
		valid: Maybe(mln_style.World_Box),
		wraps: bool,
	}

	@(private = "file", require_results)
	scan_projection_project :: proc(self: ^Scan_Projection, p: [2]f64) -> [2]f64 {
		p := p
		if valid, ok := self.valid.?; ok {
			if p.y == valid.max.y {
				p.y = support.max_num(support.next_down(p.y), valid.min.y)
			}
			if !self.wraps && p.x == valid.max.x {
				p.x = support.max_num(support.next_down(p.x), valid.min.x)
			}
		}
		return p * self.scale
	}

	// The geometry visitor that builds the edge table, mapping each point
	// through `projection`.
	@(private = "file")
	Build_Bounds_Map :: struct {
		max_tile:   u64,
		projection: Scan_Projection,
	}

	@(private = "file")
	build_bounds_map_build_table :: proc(self: ^Build_Bounds_Map, points: [][2]f64, et: ^Bounds_Map, closed: bool) {
		projected_points := make(Point_List, 0, len(points), et.allocator)
		defer delete(projected_points)
		for p in points {
			append(&projected_points, scan_projection_project(&self.projection, p))
		}
		build_bounds_map(&projected_points, self.max_tile, et, closed)
	}

	@(private = "file")
	build_bounds_map_build_polygon_table :: proc(
		self: ^Build_Bounds_Map,
		polygon: ^geo_types.Polygon(f64),
		et: ^Bounds_Map,
	) {
		build_bounds_map_build_table(self, polygon.exterior.coords[:], et, true)
		for ring in polygon.interiors {
			build_bounds_map_build_table(self, ring.coords[:], et, true)
		}
	}

	// Adds `p` as a bound of one zero-length edge.
	@(private = "file")
	build_bounds_map_point :: proc(self: ^Build_Bounds_Map, p: [2]f64, et: ^Bounds_Map) {
		point := scan_projection_project(&self.projection, p)
		bnd := Bound {
			points = slice.clone_to_dynamic([][2]f64{point, point}, et.allocator),
		}
		y := start_row(point.y, f64(self.max_tile))
		append(bounds_map_at(et, y), bnd)
	}

	@(private = "file")
	build_bounds_map_multi_point :: proc(
		self: ^Build_Bounds_Map,
		points: ^geo_types.Multi_Point(f64),
		et: ^Bounds_Map,
	) {
		for p in points.points {
			build_bounds_map_point(self, p.coord, et)
		}
	}

	// The edge table of `geom`. Returns memory from `allocator`; free it with
	// `sorted_map_destroy`, which destroys the bounds left in it.
	@(private = "file", require_results)
	build_bounds_map_apply :: proc(
		self: ^Build_Bounds_Map,
		geom: ^geo_types.Geometry(f64),
		allocator := context.allocator,
	) -> Bounds_Map {
		et := mln_style.sorted_map_make(u64, Bounds, nil, bounds_destroy, allocator = allocator)
		switch &g in geom {
		case geo_types.Geometry_Collection(f64):
			for &member in g.geometries {
				sub := build_bounds_map_apply(self, &member, allocator)
				for y, i in sub.keys {
					// Moves the bounds, not the array that held them.
					append(bounds_map_at(&et, y), ..sub.values[i][:])
					clear(&sub.values[i])
				}
				mln_style.sorted_map_destroy(&sub)
			}
		case geo_types.Point(f64):
			build_bounds_map_point(self, g.coord, &et)
		case geo_types.Multi_Point(f64):
			build_bounds_map_multi_point(self, &g, &et)
		case geo_types.Line(f64):
			build_bounds_map_build_table(self, {g.start, g.end}, &et, false)
		case geo_types.Line_String(f64):
			build_bounds_map_build_table(self, g.coords[:], &et, false)
		case geo_types.Multi_Line_String(f64):
			for ls in g.lines {
				build_bounds_map_build_table(self, ls.coords[:], &et, false)
			}
		case geo_types.Rect(f64):
			polygon := geo_types.rect_to_polygon(g, allocator)
			defer geo_types.polygon_destroy(&polygon)
			build_bounds_map_build_polygon_table(self, &polygon, &et)
		case geo_types.Triangle(f64):
			polygon := geo_types.triangle_to_polygon(g, allocator)
			defer geo_types.polygon_destroy(&polygon)
			build_bounds_map_build_polygon_table(self, &polygon, &et)
		case geo_types.Polygon(f64):
			build_bounds_map_build_polygon_table(self, &g, &et)
		case geo_types.Multi_Polygon(f64):
			for &polygon in g.polygons {
				build_bounds_map_build_polygon_table(self, &polygon, &et)
			}
		}
		return et
	}

	// Clips a world-square geometry to `valid` (always on `y`, and on `x` when
	// `!wraps`), dropping out-of-bounds parts and preserving disconnected pieces
	// of clipped concave polygons via `i_overlay`. When `wraps` is true, each
	// point or connected component is also shifted by an integer world copy so
	// its start lies in `[0, 1)`.
	//
	// `ok` is false when nothing of `geom` is left. Returns memory from
	// `allocator`; free it with `geo_types.geometry_destroy`.
	@(private = "file", require_results)
	clip_world_geometry :: proc(
		geom: ^geo_types.Geometry(f64),
		valid: mln_style.World_Box,
		wraps: bool,
		allocator := context.allocator,
	) -> (
		clipped: geo_types.Geometry(f64),
		ok: bool,
	) {
		in_box :: proc(p: [2]f64, valid: mln_style.World_Box, wraps: bool) -> bool {
			in_y := support.is_finite(p.y) && valid.min.y <= p.y && p.y <= valid.max.y
			in_x := support.is_finite(p.x) && (wraps || (valid.min.x <= p.x && p.x <= valid.max.x))
			return in_x && in_y
		}
		all_finite :: proc(coords: [][2]f64) -> bool {
			for c in coords {
				if !support.is_finite(c.x) || !support.is_finite(c.y) {
					return false
				}
			}
			return true
		}
		shift_x :: proc(x: f64, shift: f64, wraps: bool) -> f64 {
			return x - shift if wraps else x
		}
		// The whole world copy that the first of `coords` lies in; 0 without one.
		shift_of :: proc(coords: [][2]f64) -> f64 {
			return support.floor(coords[0].x) if len(coords) > 0 else 0.0
		}

		parts_destroy :: proc(parts: ^[dynamic][dynamic][2]f64) {
			for part in parts {
				delete(part)
			}
			delete(parts^)
			parts^ = nil
		}

		// The parts of `coords` within `valid`, whose ends are in `ring_ends`, in
		// temp memory.
		clip_open_chain :: proc(
			coords: [][2]f64,
			shift: f64,
			valid: mln_style.World_Box,
			wraps: bool,
		) -> Clip_Plane(2) {
			line, y, x: Clip_Plane(2)
			line.points = make([dynamic][2]f64, 0, len(coords), context.temp_allocator)
			for plane in ([3]^Clip_Plane(2){&line, &y, &x}) {
				plane.points.allocator = context.temp_allocator
				plane.ring_ends.allocator = context.temp_allocator
			}
			if len(coords) < 2 || !all_finite(coords) {
				return line
			}
			for c in coords {
				append(&line.points, [2]f64{shift_x(c.x, shift, wraps), c.y})
			}
			append(&line.ring_ends, len(line.points))
			clip_on_axis(&line, &y, .Line_String, valid.min.y, valid.max.y, 1)
			if wraps {
				return y
			}
			clip_on_axis(&y, &x, .Line_String, valid.min.x, valid.max.x, 0)
			return x
		}

		to_closed_ls :: proc(pts: [][2]f64, allocator: runtime.Allocator) -> geo_types.Line_String(f64) {
			ls := geo_types.line_string_from_iter(pts, allocator)
			if len(pts) > 0 && pts[0] != pts[len(pts) - 1] {
				append(&ls.coords, ls.coords[0])
			}
			return ls
		}

		// Appends the parts of the open chain `coords` that are left.
		append_chain :: proc(
			lines: ^[dynamic]geo_types.Line_String(f64),
			coords: [][2]f64,
			valid: mln_style.World_Box,
			wraps: bool,
			allocator: runtime.Allocator,
		) {
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = allocator == context.temp_allocator)
			parts := clip_open_chain(coords, shift_of(coords), valid, wraps)
			from := 0
			for to in parts.ring_ends {
				if to - from >= 2 {
					append(lines, geo_types.line_string_from_iter(parts.points[from:to], allocator))
				}
				from = to
			}
		}

		// Appends the pieces of `poly` that are left.
		append_polygon :: proc(
			polygons: ^[dynamic]geo_types.Polygon(f64),
			poly: ^geo_types.Polygon(f64),
			valid: mln_style.World_Box,
			wraps: bool,
			allocator: runtime.Allocator,
		) {
			// The polygon of closed copies of `rings`, the exterior first.
			polygon_of :: proc(rings: [][dynamic][2]f64, allocator: runtime.Allocator) -> geo_types.Polygon(f64) {
				exterior := to_closed_ls(rings[0][:], allocator)
				interiors := make([dynamic]geo_types.Line_String(f64), 0, len(rings) - 1, allocator)
				for ring in rings[1:] {
					append(&interiors, to_closed_ls(ring[:], allocator))
				}
				return geo_types.polygon_make(exterior, interiors)
			}

			exterior := &poly.exterior
			interiors := poly.interiors[:]
			shift := shift_of(exterior.coords[:])
			subj := make([dynamic][dynamic][2]f64, 0, 1 + len(interiors), allocator)
			defer parts_destroy(&subj)
			min_x, max_x := math.INF_F64, math.NEG_INF_F64
			all_inside := true
			clippable := true
			for i in 0 ..= len(interiors) {
				ring := exterior if i == 0 else &interiors[i - 1]
				if !all_finite(ring.coords[:]) {
					return
				}
				contour := make([dynamic][2]f64, 0, len(ring.coords), allocator)
				for c in ring.coords {
					append(&contour, [2]f64{shift_x(c.x, shift, wraps), c.y})
				}
				if len(contour) > 1 && contour[0] == contour[len(contour) - 1] {
					pop(&contour)
				}
				if len(contour) < 3 {
					delete(contour)
					continue
				}
				for p in contour {
					min_x = support.min_num(min_x, p.x)
					max_x = support.max_num(max_x, p.x)
					if !in_box(p, valid, wraps) {
						all_inside = false
					}
					if max(abs(p.x), abs(p.y)) > i_float.F64_MAX_COORDINATE {
						clippable = false
					}
				}
				append(&subj, contour)
			}
			if len(subj) == 0 || !support.is_finite(max_x - min_x) {
				return
			}
			// Preserve full f64 precision (avoiding i_overlay's integer grid) when
			// the polygon already lies wholly within `valid`.
			if all_inside {
				append(polygons, polygon_of(subj[:], allocator))
				return
			}
			// i_overlay takes no coordinates past its limit, 2^500, which an
			// app's region can have: such a polygon covers nothing.
			if !clippable {
				return
			}
			clip_min_x, clip_max_x := valid.min.x, valid.max.x
			if wraps {
				clip_min_x, clip_max_x = min_x - 1.0, max_x + 1.0
			}
			clip := [4][2]f64 {
				{clip_min_x, valid.min.y},
				{clip_max_x, valid.min.y},
				{clip_max_x, valid.max.y},
				{clip_min_x, valid.max.y},
			}
			shapes := i_overlay.single_float_overlay_overlay(subj[:], clip[:], .Intersect, .Non_Zero, allocator)
			defer delete(shapes)
			for &shape in shapes {
				if len(shape) > 0 {
					append(polygons, polygon_of(shape[:], allocator))
				}
				parts_destroy(&shape)
			}
		}

		// `lines` as a geometry; not ok for none. Takes ownership of `lines`.
		lines_geometry :: proc(lines: [dynamic]geo_types.Line_String(f64)) -> (geo_types.Geometry(f64), bool) {
			if len(lines) == 0 {
				delete(lines)
				return {}, false
			}
			return geo_types.Multi_Line_String(f64){lines}, true
		}
		// `polygons` as a geometry; not ok for none. Takes ownership of
		// `polygons`.
		polygons_geometry :: proc(polygons: [dynamic]geo_types.Polygon(f64)) -> (geo_types.Geometry(f64), bool) {
			if len(polygons) == 0 {
				delete(polygons)
				return {}, false
			}
			return geo_types.Multi_Polygon(f64){polygons}, true
		}

		switch &g in geom {
		case geo_types.Geometry_Collection(f64):
			kept := make([dynamic]geo_types.Geometry(f64), allocator)
			for &member in g.geometries {
				if part, is_left := clip_world_geometry(&member, valid, wraps, allocator); is_left {
					append(&kept, part)
				}
			}
			if len(kept) == 0 {
				delete(kept)
				return {}, false
			}
			return geo_types.Geometry_Collection(f64){kept}, true
		case geo_types.Point(f64):
			if in_box(g.coord, valid, wraps) {
				x := g.coord.x - support.floor(g.coord.x) if wraps else g.coord.x
				return geo_types.point_make(x, g.coord.y), true
			}
		case geo_types.Multi_Point(f64):
			kept := make([dynamic]geo_types.Point(f64), allocator)
			for p in g.points {
				if in_box(p.coord, valid, wraps) {
					x := p.coord.x - support.floor(p.coord.x) if wraps else p.coord.x
					append(&kept, geo_types.point_make(x, p.coord.y))
				}
			}
			if len(kept) == 0 {
				delete(kept)
				return {}, false
			}
			return geo_types.Multi_Point(f64){kept}, true
		case geo_types.Line(f64):
			parts := make([dynamic]geo_types.Line_String(f64), allocator)
			append_chain(&parts, {g.start, g.end}, valid, wraps, allocator)
			return lines_geometry(parts)
		case geo_types.Line_String(f64):
			parts := make([dynamic]geo_types.Line_String(f64), allocator)
			append_chain(&parts, g.coords[:], valid, wraps, allocator)
			return lines_geometry(parts)
		case geo_types.Multi_Line_String(f64):
			parts := make([dynamic]geo_types.Line_String(f64), allocator)
			for ls in g.lines {
				append_chain(&parts, ls.coords[:], valid, wraps, allocator)
			}
			return lines_geometry(parts)
		case geo_types.Rect(f64):
			polygon := geo_types.rect_to_polygon(g, allocator)
			defer geo_types.polygon_destroy(&polygon)
			polys := make([dynamic]geo_types.Polygon(f64), allocator)
			append_polygon(&polys, &polygon, valid, wraps, allocator)
			return polygons_geometry(polys)
		case geo_types.Triangle(f64):
			polygon := geo_types.triangle_to_polygon(g, allocator)
			defer geo_types.polygon_destroy(&polygon)
			polys := make([dynamic]geo_types.Polygon(f64), allocator)
			append_polygon(&polys, &polygon, valid, wraps, allocator)
			return polygons_geometry(polys)
		case geo_types.Polygon(f64):
			polys := make([dynamic]geo_types.Polygon(f64), allocator)
			append_polygon(&polys, &g, valid, wraps, allocator)
			return polygons_geometry(polys)
		case geo_types.Multi_Polygon(f64):
			polys := make([dynamic]geo_types.Polygon(f64), allocator)
			for &polygon in g.polygons {
				append_polygon(&polys, &polygon, valid, wraps, allocator)
			}
			return polygons_geometry(polys)
		}
		return {}, false
	}

	// Spans of tile columns: each one's first column, and the column after its
	// last.
	@(private = "file")
	Tile_Spans :: queue.Queue([2]i64)

	// Implements a modified scan-line algorithm to provide a streaming iterator
	// (`scan_cover_next`) over `(raw_x, y)` tile coordinates covered by an
	// arbitrary shape.
	//
	// A `Bounds_Map` edge table is built from the input geometry, indexed by the
	// starting tile row of each monotonic `Bound`. For each row, `active_bounds`
	// aggregates all bounds entering or starting in that row and scans their x
	// extents; closed polygons merge spans using the non-zero winding rule.
	//
	// Free it with `scan_cover_destroy`.
	@(private)
	Scan_Cover :: struct {
		max_tile:       u64,
		is_closed:      bool,

		// The bounds map, whose entries from `current_bound` on are those not
		// yet moved into `active_bounds`.
		current_bounds: Bounds_Map, // Owned.
		current_bound:  int,
		// List of bounds that begin at or before `tile_y`.
		active_bounds:  Bounds, // Owned.
		tile_x_spans:   Tile_Spans, // Owned.
		tile_y:         u64,
		tile_x:         i64,
	}

	@(private)
	scan_cover_destroy :: proc(self: ^Scan_Cover) {
		mln_style.sorted_map_destroy(&self.current_bounds)
		bounds_destroy(&self.active_bounds)
		queue.destroy(&self.tile_x_spans)
		self^ = {}
	}

	@(private = "file", require_results)
	scan_cover_max_tile :: proc(z: u8) -> u64 {
		return u64(1) << min(z, 32)
	}

	// An empty cover at zoom `z`. Returns memory from `allocator`; free it with
	// `scan_cover_destroy`.
	@(private = "file", require_results)
	scan_cover_empty :: proc(z: u8, allocator := context.allocator) -> Scan_Cover {
		cover := Scan_Cover {
			max_tile       = scan_cover_max_tile(z),
			current_bounds = mln_style.sorted_map_make(u64, Bounds, nil, bounds_destroy, allocator = allocator),
			active_bounds  = make(Bounds, allocator),
		}
		queue.init(&cover.tile_x_spans, 0, allocator)
		return cover
	}

	// The cover at zoom `z` of `geom` in the world square of `world`, clipped
	// to `world_mapping_valid_world_box(world)` (horizontally only when the
	// world doesn't wrap).
	// Coordinates lying on the south (or, for non-wrapping CRSs, east) edge of
	// that box are nudged into the adjacent in-bounds tile so boundary
	// geometries match `tile_range_from_world_box_for`. Returns memory from
	// `allocator`; free it with `scan_cover_destroy`.
	@(private = "file", require_results)
	scan_cover_make_in_world_square :: proc(
		z: u8,
		geom: ^geo_types.Geometry(f64),
		world: ^mln_style.World_Mapping,
		allocator := context.allocator,
	) -> Scan_Cover {
		valid := mln_style.world_mapping_valid_world_box(world)
		wraps := mln_style.world_mapping_wraps(world)
		clipped, ok := clip_world_geometry(geom, valid, wraps, allocator)
		if !ok {
			return scan_cover_empty(z, allocator)
		}
		defer geo_types.geometry_destroy(&clipped)
		projection := Scan_Projection {
			scale = support.powi(f64(2.0), i32(z)),
			valid = valid,
			wraps = wraps,
		}
		return scan_cover_build(z, &clipped, projection, allocator)
	}

	// The cover at zoom `z` of `geom`, each point of it mapped to tile
	// coordinates by `projection`. Returns memory from `allocator`; free it with
	// `scan_cover_destroy`.
	@(private, require_results)
	scan_cover_build :: proc(
		z: u8,
		geom: ^geo_types.Geometry(f64),
		projection: Scan_Projection,
		allocator := context.allocator,
	) -> Scan_Cover {
		is_closed := mln_style.to_feature_type(geom) == .Polygon

		visitor := Build_Bounds_Map {
			max_tile   = scan_cover_max_tile(z),
			projection = projection,
		}
		cover := Scan_Cover {
			max_tile       = visitor.max_tile,
			is_closed      = is_closed,
			current_bounds = build_bounds_map_apply(&visitor, geom, allocator),
			active_bounds  = make(Bounds, allocator),
		}
		queue.init(&cover.tile_x_spans, 0, allocator)
		if mln_style.sorted_map_is_empty(&cover.current_bounds) {
			return cover
		}

		// Initialize the active edge table and current row span
		scan_cover_next_row(&cover)
		if queue.len(cover.tile_x_spans) > 0 {
			cover.tile_x = queue.front(&cover.tile_x_spans)[0]
		}
		return cover
	}

	// Aggregate all bounds that start in or enter into the next `tile_y` row,
	// skipping empty rows between disjoint geometries, scan their x extents,
	// and merge spans using the non-zero winding rule for polygons.
	@(private = "file")
	scan_cover_next_row :: proc(self: ^Scan_Cover) {
		first, bounds, peeked := mln_style.sorted_map_get_index(&self.current_bounds, self.current_bound)
		if peeked && len(self.active_bounds) == 0 && first > self.tile_y {
			self.tile_y = first
		}
		if peeked && first == self.tile_y {
			// Moves the bounds, not the array that held them.
			append(&self.active_bounds, ..bounds[:])
			delete(bounds^)
			bounds^ = nil
			self.current_bound += 1
		}
		xps := scan_row(self.tile_y, &self.active_bounds, self.is_closed, self.active_bounds.allocator)
		defer delete(xps, self.active_bounds.allocator)
		if len(xps) == 0 {
			return
		}

		x_min := xps[0].xmin
		x_max := xps[0].xmax
		nz_rule := i32(xps[0].winding)
		for xp in xps[1:] {
			if (!self.is_closed || nz_rule == 0) && xp.xmin > x_max && xp.xmax >= x_max {
				queue.push_back(&self.tile_x_spans, [2]i64{x_min, x_max})
				x_min = xp.xmin
			}
			nz_rule += i32(xp.winding)
			x_max = max(x_max, xp.xmax)
		}
		queue.push_back(&self.tile_x_spans, [2]i64{x_min, x_max})
	}

	// The next covered tile; `ok` is false at the end.
	@(private)
	scan_cover_next :: proc(self: ^Scan_Cover) -> (raw_x: i64, y: u32, ok: bool) {
		if queue.len(self.tile_x_spans) == 0 {
			return 0, 0, false
		}
		end := queue.front(&self.tile_x_spans)[1]
		if self.tile_x >= end || self.tile_y >= self.max_tile {
			return 0, 0, false
		}

		raw_x = self.tile_x
		y = u32(self.tile_y)
		self.tile_x += 1
		if self.tile_x >= end {
			queue.pop_front(&self.tile_x_spans)
			if queue.len(self.tile_x_spans) == 0 {
				self.tile_y += 1
				scan_cover_next_row(self)
			}
			if queue.len(self.tile_x_spans) > 0 {
				self.tile_x = queue.front(&self.tile_x_spans)[0]
			}
		}
		return raw_x, y, true
	}

	// Walks the canonical tiles that a geometry covers at one zoom, with
	// `world_cover_next`. Free it with `world_cover_destroy`.
	@(private)
	World_Cover :: struct {
		z:      u8,
		wraps:  bool,
		grid:   i64, // the columns of the world
		scan:   Scan_Cover, // Owned.
		// The columns given so far of the last row, when the world wraps: two raw
		// columns can be one.
		row:    Maybe(u32),
		row_xs: map[u32]struct{}, // Owned.
		// The tiles of a geometry collection, sorted, instead of `scan`: its
		// members can share some. Owned.
		ids:    [dynamic]mln_style.Canonical_Tile_ID,
		next:   int, // in `ids`
	}

	// The canonical tiles of `world` at zoom `z` covered by `geom` (in
	// world-square coordinates), respecting
	// `world_mapping_valid_world_box(world)` and horizontal wrapping
	// (`world_mapping_wraps(world)`, deduplicating wrapped columns). Returns
	// memory from `context.allocator`.
	@(private, require_results)
	world_cover_make :: proc(geom: ^geo_types.Geometry(f64), world: ^mln_style.World_Mapping, z: u8) -> World_Cover {
		collection, ok := &geom.(geo_types.Geometry_Collection(f64))
		if !ok {
			return {
				z = z,
				wraps = mln_style.world_mapping_wraps(world),
				grid = i64(1) << min(z, 32),
				scan = scan_cover_make_in_world_square(z, geom, world),
			}
		}
		tiles := make(map[mln_style.Canonical_Tile_ID]struct{})
		defer delete(tiles)
		stack := make([dynamic]^geo_types.Geometry(f64), 0, len(collection.geometries))
		defer delete(stack)
		for &member in collection.geometries {
			append(&stack, &member)
		}
		for len(stack) > 0 {
			member := pop(&stack)
			if nested, is_nested := &member.(geo_types.Geometry_Collection(f64)); is_nested {
				for &inner in nested.geometries {
					append(&stack, &inner)
				}
			} else {
				cover := world_cover_make(member, world, z)
				defer world_cover_destroy(&cover)
				for id in world_cover_next(&cover) {
					tiles[id] = {}
				}
			}
		}
		ids := make([dynamic]mln_style.Canonical_Tile_ID, 0, len(tiles))
		for id in tiles {
			append(&ids, id)
		}
		slice.sort_by_cmp(ids[:], mln_style.canonical_tile_id_cmp)
		return {ids = ids}
	}

	@(private)
	world_cover_destroy :: proc(self: ^World_Cover) {
		scan_cover_destroy(&self.scan)
		delete(self.row_xs)
		delete(self.ids)
		self^ = {}
	}

	@(private)
	world_cover_next :: proc(self: ^World_Cover) -> (id: mln_style.Canonical_Tile_ID, ok: bool) {
		if self.next < len(self.ids) {
			self.next += 1
			return self.ids[self.next - 1], true
		}
		for raw_x, y in scan_cover_next(&self.scan) {
			x: u32
			if self.wraps {
				x = u32(raw_x %% self.grid)
				if self.row != y {
					self.row = y
					clear(&self.row_xs)
				}
				if x in self.row_xs {
					continue
				}
				self.row_xs[x] = {}
			} else if 0 <= raw_x && raw_x < self.grid {
				x = u32(raw_x)
			} else {
				continue
			}
			// Not `canonical_tile_id_make`, whose assert on `z` a tileset with
			// a `maxzoom` past 32 would fail.
			return {z = self.z, x = x, y = y}, true
		}
		return
	}
}
