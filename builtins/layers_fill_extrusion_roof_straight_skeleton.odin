package mln_builtins

@(require) import "core:math" // feature: layer-fill-extrusion
@(require) import "core:math/linalg" // feature: layer-fill-extrusion
@(require) import "core:slice" // feature: layer-fill-extrusion
@(require) import "mln:support" // feature: layer-fill-extrusion
@(require) import glam "mln:third_party/glam" // feature: layer-fill-extrusion

// Straight skeletons of simple 2D polygons, which may have holes. Adapted from
// geo-straight-skeleton (MIT, Copyright (c) 2026 Arinko Inc.; THIRD_PARTY.md
// has its license).
//
// Coordinates are normalized to [0, 1], and the outer ring is taken
// counter-clockwise and the holes clockwise, so that the inward normal of each
// edge is its direction's `glam.d_vec2_perp`. The wavefront, the polygon's edges
// as they move inward at the same speed, advances by the events of a queue:
// an edge collapses, or a reflex vertex splits an edge. Each event is resolved
// by `wavefront_solver_surgery` where it happens, and edges that come to lie on
// top of each other are zipped. The arcs that the vertices drew then make up
// the faces.
//
// The working lists live on `Wavefront_Solver` and serve one polygon after
// another.

when FEATURE_LAYER_FILL_EXTRUSION {
	// The tolerance of positions, normalized as all lengths here are.
	@(private = "file")
	EPS_P :: f64(1e-12)
	// How far apart vertices may be that are one corner which rings touch at.
	@(private = "file")
	DUP_EPS :: f64(1e-12)
	// The least distance between edges that share no corner. A polygon with a
	// narrower gap isn't simple.
	@(private = "file")
	TOUCH_EPS :: f64(1e-9)
	// The largest radius that an inconsistent surgery may widen to.
	@(private = "file")
	EPS_P_MAX :: f64(1e-7)
	// The tolerance of times, for nodes at one instant.
	@(private = "file")
	EPS_T :: f64(1e-12)
	// Interior sectors narrower than this have no width, and are zipped.
	@(private = "file")
	EPS_ANG :: f64(1e-10)
	// The least determinant of the system of three lines that is solved.
	@(private = "file")
	EPS_DET :: f64(1e-6)
	// How far above π the sector of a reflex vertex is.
	@(private = "file")
	EPS_REFLEX :: f64(1e-12)
	// An inconsistent new vertex whose rays are closer than this, in radians,
	// is closed as a sliver.
	@(private = "file")
	SLIVER :: f64(1e-3)
	// The shortest edge that is accepted.
	@(private = "file")
	MIN_EDGE_LEN :: f64(1e-9)
	// The capacity that the working lists shrink back to after a polygon that
	// needed more, so that one huge polygon doesn't keep megabytes.
	@(private = "file")
	SCRATCH_CAP_LIMIT :: 4096

	@(private = "file")
	PI :: f64(math.PI)
	@(private = "file")
	TAU :: f64(math.TAU)

	// The index of no vertex, piece, line or node.
	@(private = "file")
	NONE :: max(u32)

	// How far the time that a vertex's motion gives may be from the exact time of
	// the lines' meeting, `dt` ahead.
	@(private = "file", require_results)
	time_slack :: #force_inline proc(dt: f64) -> f64 {
		return 1e-7 + 1e-3 * abs(dt)
	}

	// The counter-clockwise angle from `a` to `b`, in [0, 2π).
	@(private = "file", require_results)
	ccw_angle :: #force_inline proc(a, b: [2]f64) -> f64 {
		angle := support.atan2(linalg.cross(a, b), linalg.dot(a, b))
		return angle + TAU if angle < 0.0 else angle
	}

	// The angle of `v`, in [0, 2π).
	@(private = "file", require_results)
	vector_angle :: #force_inline proc(v: [2]f64) -> f64 {
		angle := support.atan2(v.y, v.x)
		return angle + TAU if angle < 0.0 else angle
	}

	@(private = "file")
	trim_list :: proc(list: ^[dynamic]$T, limit: int) {
		if cap(list) > limit {
			clear(list)
			shrink(list, limit)
		}
	}

	// An event's time and its slot.
	@(private = "file")
	Event :: struct {
		time: f64,
		slot: u32,
	}

	// A binary min-heap with at most one entry per slot, which it finds by the
	// slot.
	//
	// Even slots are the collapses of pieces and odd ones the splits by vertices,
	// `event_slot_collapse` and `event_slot_split`. Of events at one time the
	// collapses come first.
	@(private = "file")
	Event_Queue :: struct {
		heap:      [dynamic]Event, // Owned.
		// Where each slot is in the heap, plus one, or 0 if it isn't queued.
		positions: [dynamic]u32, // Owned.
	}

	@(private = "file", require_results)
	event_slot_collapse :: #force_inline proc(piece: u32) -> u32 {
		return 2 * piece
	}

	@(private = "file", require_results)
	event_slot_split :: #force_inline proc(vertex: u32) -> u32 {
		return 2 * vertex + 1
	}

	@(private = "file", require_results)
	event_less :: #force_inline proc(a, b: Event) -> bool {
		if a.time != b.time {
			return a.time < b.time
		}
		if a.slot & 1 != b.slot & 1 {
			return a.slot & 1 < b.slot & 1
		}
		return a.slot < b.slot
	}

	@(private = "file")
	event_queue_destroy :: proc(self: ^Event_Queue) {
		delete(self.heap)
		delete(self.positions)
		self^ = {}
	}

	@(private = "file")
	event_queue_clear :: proc(self: ^Event_Queue) {
		for event in self.heap {
			self.positions[event.slot] = 0
		}
		clear(&self.heap)
	}

	@(private = "file")
	event_queue_trim :: proc(self: ^Event_Queue, limit: int) {
		event_queue_clear(self)
		trim_list(&self.heap, limit)
		trim_list(&self.positions, limit * 2)
	}

	// Queues `slot` at `time_`, or moves it there if it is queued.
	@(private = "file")
	event_queue_set :: proc(self: ^Event_Queue, slot: u32, time_: f64) {
		if int(slot) >= len(self.positions) {
			resize(&self.positions, int(slot) + 1)
		}
		position := self.positions[slot]
		if position == 0 {
			i := len(self.heap)
			append(&self.heap, Event{time_, slot})
			self.positions[slot] = u32(i) + 1
			event_queue_sift_up(self, i)
			return
		}
		i := int(position) - 1
		old := self.heap[i].time
		self.heap[i].time = time_
		if time_ < old {
			event_queue_sift_up(self, i)
		} else {
			event_queue_sift_down(self, i)
		}
	}

	@(private = "file")
	event_queue_remove :: proc(self: ^Event_Queue, slot: u32) {
		if int(slot) >= len(self.positions) || self.positions[slot] == 0 {
			return
		}
		i := int(self.positions[slot]) - 1
		self.positions[slot] = 0
		last := pop(&self.heap)
		if i < len(self.heap) {
			self.heap[i] = last
			self.positions[last.slot] = u32(i) + 1
			event_queue_sift_up(self, i)
			event_queue_sift_down(self, int(self.positions[last.slot]) - 1)
		}
	}

	@(private = "file", require_results)
	event_queue_pop :: proc(self: ^Event_Queue) -> (first: Event, ok: bool) {
		if len(self.heap) == 0 {
			return {}, false
		}
		first = self.heap[0]
		event_queue_remove(self, first.slot)
		return first, true
	}

	@(private = "file")
	event_queue_sift_up :: proc(self: ^Event_Queue, i: int) {
		i := i
		for i > 0 {
			parent := (i - 1) / 2
			if !event_less(self.heap[i], self.heap[parent]) {
				break
			}
			event_queue_swap(self, i, parent)
			i = parent
		}
	}

	@(private = "file")
	event_queue_sift_down :: proc(self: ^Event_Queue, i: int) {
		i := i
		count := len(self.heap)
		for {
			left := 2 * i + 1
			right := left + 1
			smallest := i
			if left < count && event_less(self.heap[left], self.heap[smallest]) {
				smallest = left
			}
			if right < count && event_less(self.heap[right], self.heap[smallest]) {
				smallest = right
			}
			if smallest == i {
				break
			}
			event_queue_swap(self, i, smallest)
			i = smallest
		}
	}

	@(private = "file")
	event_queue_swap :: #force_inline proc(self: ^Event_Queue, i, j: int) {
		self.heap[i], self.heap[j] = self.heap[j], self.heap[i]
		self.positions[self.heap[i].slot] = u32(i) + 1
		self.positions[self.heap[j].slot] = u32(j) + 1
	}

	// The line of an input edge, which is `n · p = c + t` at time t.
	@(private = "file")
	Edge_Line :: struct {
		// The edge's direction.
		d: [2]f64,
		// Its normal, into the polygon.
		n: [2]f64,
		c: f64,
	}

	// A vertex of the wavefront.
	@(private = "file")
	Wave_Vertex :: struct {
		// Where it was at time `t0`, and its velocity.
		pos:        [2]f64,
		t0:         f64,
		vel:        [2]f64,
		// The pieces that end and start at it.
		in_p:       u32,
		out_p:      u32,
		// The node that it came from.
		node:       u32,
		// Its interior angle.
		sigma:      f64,
		alive:      bool,
		// Whether its sector has no width.
		zip:        bool,
		alive_idx:  u32,
		// Its index in `reflex`, or `NONE` if it is convex.
		reflex_idx: u32,
		// The line whose piece it splits next, or `NONE`.
		split_line: u32,
		// The stamps of the last plan that collected it, and of the last that
		// walked past it.
		mark:       u32,
		visit:      u32,
	}

	// The part of an edge's line between two vertices of the wavefront.
	@(private = "file")
	Piece_Of_Line :: struct {
		line:      u32,
		start:     u32,
		end:       u32,
		alive:     bool,
		alive_idx: u32,
		// The next live piece of its line, or `NONE`.
		line_next: u32,
		// The stamps of the last plan that split it, and of the last that gave it
		// another end.
		mark:      u32,
		modified:  u32,
	}

	// A vertex of the skeleton.
	@(private = "file")
	Skeleton_Node :: struct {
		pos: [2]f64,
		t:   f64,
	}

	// What a vertex drew from node `a` to node `b`, between the faces of two lines.
	@(private = "file")
	Skeleton_Arc :: struct {
		a:     u32,
		b:     u32,
		left:  u32,
		right: u32,
	}

	// A chain of the wavefront through the point of an event: vertices that meet
	// there, or a piece that it lies on.
	@(private = "file")
	Pass :: struct {
		in_p:   u32,
		out_p:  u32,
		// The chain's interior angle before the event.
		sigma:  f64,
		// Whether it is one vertex.
		single: bool,
		// Whether it is a piece, to be split.
		split:  bool,
	}

	// The pass whose incoming piece a new vertex ends, the pass whose outgoing
	// one it starts, and whether the two leave the point the same way.
	@(private = "file")
	Pass_Pair :: struct {
		in_pass:  int,
		out_pass: int,
		tied:     bool,
	}

	// A piece at the point of an event, as it leaves the point.
	@(private = "file")
	Ray :: struct {
		angle:   f64,
		is_in:   bool,
		pass:    int,
		// Which group of rays with nearly one angle it is in.
		cluster: u32,
		// Its place in the turn around the point, which orders its cluster.
		order:   u32,
	}

	// By angle, then the outgoing first, then by pass.
	@(private = "file")
	ray_less_angle :: proc(a, b: Ray) -> bool {
		if order := support.total_cmp(a.angle, b.angle); order != .Equal {
			return order == .Less
		}
		if a.is_in != b.is_in {
			return b.is_in
		}
		return a.pass < b.pass
	}

	// By cluster, then the outgoing first, then by place.
	@(private = "file")
	ray_less_cluster :: proc(a, b: Ray) -> bool {
		if a.cluster != b.cluster {
			return a.cluster < b.cluster
		}
		if a.is_in != b.is_in {
			return b.is_in
		}
		return a.order < b.order
	}

	// What `wavefront_solver_surgery` finds at the point of an event.
	@(private = "file")
	Plan :: struct {
		stamp:        u32,
		vertices:     [dynamic]u32, // Owned.
		passes:       [dynamic]Pass, // Owned.
		pairs:        [dynamic]Pass_Pair, // Owned.
		dead_verts:   [dynamic]u32, // Owned.
		dead_pieces:  [dynamic]u32, // Owned.
		// Whether whole cycles of the wavefront vanish.
		whole_cycles: bool,
		// Whether the passes fit together.
		consistent:   bool,
	}

	@(private = "file", require_results)
	plan_default :: proc(allocator := context.allocator) -> Plan {
		return {
			vertices = make([dynamic]u32, allocator),
			passes = make([dynamic]Pass, allocator),
			pairs = make([dynamic]Pass_Pair, allocator),
			dead_verts = make([dynamic]u32, allocator),
			dead_pieces = make([dynamic]u32, allocator),
		}
	}

	@(private = "file")
	plan_destroy :: proc(self: ^Plan) {
		delete(self.vertices)
		delete(self.passes)
		delete(self.pairs)
		delete(self.dead_verts)
		delete(self.dead_pieces)
		self^ = {}
	}

	@(private = "file")
	plan_clear :: proc(self: ^Plan) {
		clear(&self.vertices)
		clear(&self.passes)
		clear(&self.pairs)
		clear(&self.dead_verts)
		clear(&self.dead_pieces)
		self.whole_cycles = false
		self.consistent = true
	}

	@(private = "file")
	plan_trim :: proc(self: ^Plan, limit: int) {
		trim_list(&self.vertices, limit)
		trim_list(&self.passes, limit)
		trim_list(&self.pairs, limit)
		trim_list(&self.dead_verts, limit)
		trim_list(&self.dead_pieces, limit)
	}

	// Whether each pair joins the one vertex of a pass to itself.
	@(private = "file", require_results)
	plan_separates :: proc(self: ^Plan) -> bool {
		for pair in self.pairs {
			if pair.in_pass != pair.out_pass || !self.passes[pair.in_pass].single {
				return false
			}
		}
		return true
	}

	// Whether the plan leaves the wavefront as it is.
	@(private = "file", require_results)
	plan_is_noop :: proc(self: ^Plan) -> bool {
		return !self.whole_cycles && plan_separates(self)
	}

	// A part of a list, from `start` to before `end`.
	@(private = "file")
	List_Range :: struct {
		start: int,
		end:   int,
	}

	// The corners at the ends of a face's edge, with the polygon's inside on the
	// same side from every `start`.
	@(private)
	Skeleton_Edge :: struct {
		start: int,
		end:   int,
	}

	// A straight skeleton.
	//
	// Make one with `skeleton_out_default`, never with the zero value, and free
	// it with `skeleton_out_destroy`.
	@(private)
	Skeleton_Out :: struct {
		// The x and y of each vertex and how far in it is. The polygon's corners
		// come first, 0 in.
		vertices:    [dynamic][3]f64, // Owned.
		// The edge of each face: as many as the polygon has, in its order.
		face_edges:  [dynamic]Skeleton_Edge, // Owned.
		// The vertices of the faces, one face after another, each from its edge's
		// end around to its start.
		face_verts:  [dynamic]int, // Owned.
		face_ranges: [dynamic]List_Range, // Owned.
	}

	@(private, require_results)
	skeleton_out_default :: proc(allocator := context.allocator) -> Skeleton_Out {
		return {
			vertices = make([dynamic][3]f64, allocator),
			face_edges = make([dynamic]Skeleton_Edge, allocator),
			face_verts = make([dynamic]int, allocator),
			face_ranges = make([dynamic]List_Range, allocator),
		}
	}

	@(private)
	skeleton_out_destroy :: proc(self: ^Skeleton_Out) {
		delete(self.vertices)
		delete(self.face_edges)
		delete(self.face_verts)
		delete(self.face_ranges)
		self^ = {}
	}

	// The vertices of face `k` of a skeleton that was built. Borrowed: valid
	// until the next is.
	@(private, require_results)
	skeleton_out_face_vertices :: proc(self: ^Skeleton_Out, k: int) -> []int {
		range := self.face_ranges[k]
		return self.face_verts[range.start:range.end]
	}

	// An edge of the polygon, for the sweep that finds edges that touch.
	@(private = "file")
	Sweep_Segment :: struct {
		min:      [2]f64,
		max:      [2]f64,
		a:        [2]f64,
		b:        [2]f64,
		// The points that `a` and `b` are.
		ia:       u32,
		ib:       u32,
		ring:     u32,
		edge:     u32,
		ring_len: u32,
	}

	@(private = "file", require_results)
	point_in_ring :: proc(p: [2]f64, ring: [][2]f64) -> bool {
		inside := false
		for a, i in ring {
			b := ring[(i + 1) % len(ring)]
			if (a.y > p.y) != (b.y > p.y) {
				x := a.x + (p.y - a.y) * (b.x - a.x) / (b.y - a.y)
				if p.x < x {
					inside = !inside
				}
			}
		}
		return inside
	}

	// The squared distance from `p` to the segment from `u` to `v`.
	@(private = "file", require_results)
	point_segment_distance2 :: #force_inline proc(p, u, v: [2]f64) -> f64 {
		along := v - u
		len2 := linalg.length2(along)
		t := 0.0
		if len2 > 0.0 {
			t = support.clamp_nan(linalg.dot(p - u, along) / len2, 0.0, 1.0)
		}
		return linalg.length2(p - (u + along * t))
	}

	// Whether the segments from `a` to `b` and from `c_` to `d` cross, or are no
	// further apart than `TOUCH_EPS`. A crossing is told by the sides that the
	// ends are on, however short the segments are.
	@(private = "file", require_results)
	segments_touch :: #force_inline proc(a, b, c_, d: [2]f64) -> bool {
		o1 := linalg.cross(b - a, c_ - a)
		o2 := linalg.cross(b - a, d - a)
		o3 := linalg.cross(d - c_, a - c_)
		o4 := linalg.cross(d - c_, b - c_)
		if ((o1 > 0.0 && o2 < 0.0) || (o1 < 0.0 && o2 > 0.0)) && ((o3 > 0.0 && o4 < 0.0) || (o3 < 0.0 && o4 > 0.0)) {
			return true
		}
		e2 := TOUCH_EPS * TOUCH_EPS
		return(
			point_segment_distance2(c_, a, b) <= e2 ||
			point_segment_distance2(d, a, b) <= e2 ||
			point_segment_distance2(a, c_, d) <= e2 ||
			point_segment_distance2(b, c_, d) <= e2 \
		)
	}

	// The root of `x` in the forest `parents`, whose paths it shortens.
	@(private = "file", require_results)
	find_root :: proc(parents: []u32, x: u32) -> u32 {
		x := x
		for parents[x] != x {
			parent := parents[x]
			parents[x] = parents[parent]
			x = parent
		}
		return x
	}

	// The middle of the exterior gap of a pass, and the pass.
	@(private = "file")
	Pass_Gap :: struct {
		middle: f64,
		pass:   int,
	}

	// Builds straight skeletons, one after another in the same lists.
	//
	// Make one with `wavefront_solver_default`, never with the zero value, and
	// free it with `wavefront_solver_destroy`.
	@(private)
	Wavefront_Solver :: struct {
		// The normalized points, one ring after another.
		norm_pts:       [dynamic][2]f64, // Owned.
		ring_ranges:    [dynamic]List_Range, // Owned.
		// Whether each ring already goes around the way it should.
		ring_forward:   [dynamic]bool, // Owned.
		sweep_segments: [dynamic]Sweep_Segment, // Owned.
		// The first of the points that are one corner with each point.
		canon:          [dynamic]u32, // Owned.
		// The points in an order, and those of the corners that rings touch at,
		// one corner after another.
		touch_order:    [dynamic]u32, // Owned.
		touch_members:  [dynamic]u32, // Owned.
		touch_ranges:   [dynamic]List_Range, // Owned.
		lines:          [dynamic]Edge_Line, // Owned.
		// The first live piece of each line, or `NONE`.
		line_head:      [dynamic]u32, // Owned.
		verts:          [dynamic]Wave_Vertex, // Owned.
		pieces:         [dynamic]Piece_Of_Line, // Owned.
		// The live vertices, and beside them the position, velocity and time of
		// each, which the scans read.
		alive_verts:    [dynamic]u32, // Owned.
		alive_kin:      [dynamic][5]f64, // Owned.
		// The live pieces, and beside them the normal and `c` of each one's line.
		alive_pieces:   [dynamic]u32, // Owned.
		alive_piece_nc: [dynamic][3]f64, // Owned.
		// The live reflex vertices, and beside them what `alive_kin` has of each
		// and the time of its split.
		reflex:         [dynamic]u32, // Owned.
		reflex_kin:     [dynamic][5]f64, // Owned.
		reflex_best:    [dynamic]f64, // Owned.
		queue:          Event_Queue, // Owned.
		// The corners, and after those `input_count` the nodes of the events.
		nodes:          [dynamic]Skeleton_Node, // Owned.
		input_count:    int,
		arcs:           [dynamic]Skeleton_Arc, // Owned.
		now:            f64,
		stamp:          u32,
		// The vertices to zip.
		zips:           [dynamic]u32, // Owned.
		modified:       [dynamic]u32, // Owned.
		new_verts:      [dynamic]u32, // Owned.
		plan:           Plan, // Owned.
		prev_plan:      Plan, // Owned.
		rays:           [dynamic]Ray, // Owned.
		stack:          [dynamic]int, // Owned.
		lone_in:        [dynamic]int, // Owned.
		gaps:           [dynamic]Pass_Gap, // Owned.
		// Both sides of each arc, by face: the face, and the nodes from and to.
		half_arcs:      [dynamic][3]u32, // Owned.
		// Where each face's half arcs start, and which of them are used.
		half_first:     [dynamic]int, // Owned.
		half_used:      [dynamic]bool, // Owned.
	}

	@(private, require_results)
	wavefront_solver_default :: proc(allocator := context.allocator) -> Wavefront_Solver {
		return {
			norm_pts = make([dynamic][2]f64, allocator),
			ring_ranges = make([dynamic]List_Range, allocator),
			ring_forward = make([dynamic]bool, allocator),
			sweep_segments = make([dynamic]Sweep_Segment, allocator),
			canon = make([dynamic]u32, allocator),
			touch_order = make([dynamic]u32, allocator),
			touch_members = make([dynamic]u32, allocator),
			touch_ranges = make([dynamic]List_Range, allocator),
			lines = make([dynamic]Edge_Line, allocator),
			line_head = make([dynamic]u32, allocator),
			verts = make([dynamic]Wave_Vertex, allocator),
			pieces = make([dynamic]Piece_Of_Line, allocator),
			alive_verts = make([dynamic]u32, allocator),
			alive_kin = make([dynamic][5]f64, allocator),
			alive_pieces = make([dynamic]u32, allocator),
			alive_piece_nc = make([dynamic][3]f64, allocator),
			reflex = make([dynamic]u32, allocator),
			reflex_kin = make([dynamic][5]f64, allocator),
			reflex_best = make([dynamic]f64, allocator),
			queue = {heap = make([dynamic]Event, allocator), positions = make([dynamic]u32, allocator)},
			nodes = make([dynamic]Skeleton_Node, allocator),
			arcs = make([dynamic]Skeleton_Arc, allocator),
			zips = make([dynamic]u32, allocator),
			modified = make([dynamic]u32, allocator),
			new_verts = make([dynamic]u32, allocator),
			plan = plan_default(allocator),
			prev_plan = plan_default(allocator),
			rays = make([dynamic]Ray, allocator),
			stack = make([dynamic]int, allocator),
			lone_in = make([dynamic]int, allocator),
			gaps = make([dynamic]Pass_Gap, allocator),
			half_arcs = make([dynamic][3]u32, allocator),
			half_first = make([dynamic]int, allocator),
			half_used = make([dynamic]bool, allocator),
		}
	}

	@(private)
	wavefront_solver_destroy :: proc(self: ^Wavefront_Solver) {
		delete(self.norm_pts)
		delete(self.ring_ranges)
		delete(self.ring_forward)
		delete(self.sweep_segments)
		delete(self.canon)
		delete(self.touch_order)
		delete(self.touch_members)
		delete(self.touch_ranges)
		delete(self.lines)
		delete(self.line_head)
		delete(self.verts)
		delete(self.pieces)
		delete(self.alive_verts)
		delete(self.alive_kin)
		delete(self.alive_pieces)
		delete(self.alive_piece_nc)
		delete(self.reflex)
		delete(self.reflex_kin)
		delete(self.reflex_best)
		event_queue_destroy(&self.queue)
		delete(self.nodes)
		delete(self.arcs)
		delete(self.zips)
		delete(self.modified)
		delete(self.new_verts)
		plan_destroy(&self.plan)
		plan_destroy(&self.prev_plan)
		delete(self.rays)
		delete(self.stack)
		delete(self.lone_in)
		delete(self.gaps)
		delete(self.half_arcs)
		delete(self.half_first)
		delete(self.half_used)
		self^ = {}
	}

	// Shrinks the lists if one of the largest has more than `SCRATCH_CAP_LIMIT`.
	@(private = "file")
	wavefront_solver_trim :: proc(self: ^Wavefront_Solver) {
		LIMIT :: SCRATCH_CAP_LIMIT
		if cap(self.verts) <= LIMIT && cap(self.arcs) <= LIMIT && cap(self.norm_pts) <= LIMIT {
			return
		}
		trim_list(&self.norm_pts, LIMIT)
		trim_list(&self.ring_ranges, 64)
		trim_list(&self.ring_forward, 64)
		trim_list(&self.sweep_segments, LIMIT)
		trim_list(&self.canon, LIMIT)
		trim_list(&self.touch_order, LIMIT)
		trim_list(&self.touch_members, LIMIT)
		trim_list(&self.touch_ranges, 64)
		trim_list(&self.lines, LIMIT)
		trim_list(&self.line_head, LIMIT)
		trim_list(&self.verts, LIMIT)
		trim_list(&self.pieces, LIMIT)
		trim_list(&self.alive_verts, LIMIT)
		trim_list(&self.alive_kin, LIMIT)
		trim_list(&self.alive_pieces, LIMIT)
		trim_list(&self.alive_piece_nc, LIMIT)
		trim_list(&self.reflex, LIMIT)
		trim_list(&self.reflex_kin, LIMIT)
		trim_list(&self.reflex_best, LIMIT)
		event_queue_trim(&self.queue, LIMIT)
		trim_list(&self.nodes, LIMIT)
		trim_list(&self.arcs, LIMIT)
		trim_list(&self.zips, LIMIT)
		trim_list(&self.modified, LIMIT)
		trim_list(&self.new_verts, LIMIT)
		plan_trim(&self.plan, LIMIT)
		plan_trim(&self.prev_plan, LIMIT)
		trim_list(&self.rays, LIMIT)
		trim_list(&self.stack, LIMIT)
		trim_list(&self.lone_in, LIMIT)
		trim_list(&self.gaps, LIMIT)
		trim_list(&self.half_arcs, LIMIT)
		trim_list(&self.half_first, LIMIT)
		trim_list(&self.half_used, LIMIT)
	}

	// Builds into `out` the straight skeleton of the polygon whose rings are one
	// after another in `points`, each ending at one of `ring_ends`: the outer
	// ring, then the holes, none with its first point again at its end. Returns
	// false for a polygon without one, such as one that crosses itself or has no
	// area.
	@(private, require_results)
	wavefront_solver_build :: proc(
		self: ^Wavefront_Solver,
		points: [][2]f64,
		ring_ends: []int,
		out: ^Skeleton_Out,
	) -> bool {
		defer wavefront_solver_trim(self)
		clear(&out.vertices)
		clear(&out.face_edges)
		clear(&out.face_verts)
		clear(&out.face_ranges)
		if len(ring_ends) == 0 {
			return false
		}
		low, high: [2]f64 = math.INF_F64, math.NEG_INF_F64
		start := 0
		for end in ring_ends {
			if end < start + 3 || end > len(points) {
				return false
			}
			for p in points[start:end] {
				if !support.is_finite(p) {
					return false
				}
				low, high = linalg.min(low, p), linalg.max(high, p)
			}
			start = end
		}
		scale := max(high.x - low.x, high.y - low.y)
		if !support.is_finite(scale) || scale <= 0.0 {
			return false
		}

		wavefront_solver_normalize(self, points, ring_ends, low, 1.0 / scale) or_return
		wavefront_solver_find_touches(self)
		wavefront_solver_is_simple(self) or_return
		wavefront_solver_start(self, out)
		wavefront_solver_run(self) or_return
		wavefront_solver_assemble_faces(self, out) or_return
		reserve(&out.vertices, len(self.nodes))
		for node in self.nodes {
			at := node.pos * scale + low
			vertex := [3]f64{at.x, at.y, node.t * scale}
			if !support.is_finite(vertex) {
				return false
			}
			append(&out.vertices, vertex)
		}
		return true
	}

	// Makes `self.norm_pts` the points from `low` on the scale of the polygon,
	// and returns whether each ring has an area and no edge without a length.
	@(private = "file", require_results)
	wavefront_solver_normalize :: proc(
		self: ^Wavefront_Solver,
		points: [][2]f64,
		ring_ends: []int,
		low: [2]f64,
		inv_scale: f64,
	) -> bool {
		clear(&self.norm_pts)
		clear(&self.ring_ranges)
		clear(&self.ring_forward)
		start := 0
		for end, ring_idx in ring_ends {
			for p in points[start:end] {
				append(&self.norm_pts, (p - low) * inv_scale)
			}
			ring := self.norm_pts[start:end]
			area2 := 0.0
			for a, j in ring {
				b := ring[(j + 1) % len(ring)]
				len2 := linalg.length2(b - a)
				if !support.is_finite(len2) || len2 <= MIN_EDGE_LEN * MIN_EDGE_LEN {
					return false
				}
				area2 += linalg.cross(a, b)
			}
			if !support.is_finite(area2) || abs(area2) <= 1e-12 {
				return false
			}
			append(&self.ring_ranges, List_Range{start, end})
			append(&self.ring_forward, area2 > 0.0 if ring_idx == 0 else area2 < 0.0)
			start = end
		}
		return true
	}

	// Makes the wavefront the polygon at time 0. The nodes, lines, pieces and
	// vertices, and the faces of `out`, are in the order of the points.
	@(private = "file")
	wavefront_solver_start :: proc(self: ^Wavefront_Solver, out: ^Skeleton_Out) {
		clear(&self.lines)
		clear(&self.line_head)
		clear(&self.verts)
		clear(&self.pieces)
		clear(&self.alive_verts)
		clear(&self.alive_kin)
		clear(&self.alive_pieces)
		clear(&self.alive_piece_nc)
		clear(&self.reflex)
		clear(&self.reflex_kin)
		clear(&self.reflex_best)
		event_queue_clear(&self.queue)
		clear(&self.nodes)
		clear(&self.arcs)
		clear(&self.zips)
		clear(&self.modified)
		clear(&self.new_verts)
		self.now = 0.0
		self.stamp = 0

		for range, ring_idx in self.ring_ranges {
			first, count := range.start, range.end - range.start
			forward := self.ring_forward[ring_idx]
			for p in self.norm_pts[range.start:range.end] {
				append(&self.nodes, Skeleton_Node{pos = p})
			}
			for j in 0 ..< count {
				edge := Skeleton_Edge{first + j, first + (j + 1) % count}
				if !forward {
					edge = {edge.end, edge.start}
				}
				a, b := self.nodes[edge.start].pos, self.nodes[edge.end].pos
				delta := b - a
				d := delta / linalg.length(delta)
				n := glam.d_vec2_perp(d)
				append(&self.lines, Edge_Line{d = d, n = n, c = linalg.dot(n, a)})
				append(&self.line_head, NONE)
				append(&out.face_edges, edge)
			}
			for line in range.start ..< range.end {
				edge := out.face_edges[line]
				wavefront_solver_new_piece(self, u32(line), u32(edge.start), u32(edge.end))
			}
			for j in 0 ..< count {
				in_p, out_p := u32(first + (j + count - 1) % count), u32(first + j)
				if !forward {
					in_p, out_p = out_p, in_p
				}
				sigma := ccw_angle(self.lines[out_p].d, -self.lines[in_p].d)
				node := u32(first + j)
				wavefront_solver_push_vertex(self, self.nodes[node].pos, 0.0, in_p, out_p, node, sigma, false)
			}
		}
		self.input_count = len(self.norm_pts)
	}

	// Finds the points that are one corner, as where courtyards touch or a ring
	// is pinched.
	@(private = "file")
	wavefront_solver_find_touches :: proc(self: ^Wavefront_Solver) {
		count := len(self.norm_pts)
		clear(&self.canon)
		clear(&self.touch_members)
		clear(&self.touch_ranges)
		clear(&self.touch_order)
		for i in 0 ..< u32(count) {
			append(&self.canon, i)
			append(&self.touch_order, i)
		}
		support.sort_unstable_by_with_data(self.touch_order[:], proc(a, b: u32, data: rawptr) -> bool {
				points := (^Wavefront_Solver)(data).norm_pts[:]
				order := support.total_cmp(points[a].x, points[b].x)
				return a < b if order == .Equal else order == .Less
			}, self)

		has_touches := false
		for a, i in self.touch_order {
			pa := self.norm_pts[a]
			for b in self.touch_order[i + 1:] {
				pb := self.norm_pts[b]
				if pb.x - pa.x > DUP_EPS {
					break
				}
				if linalg.length2(pa - pb) <= DUP_EPS * DUP_EPS {
					root_a, root_b := find_root(self.canon[:], a), find_root(self.canon[:], b)
					if root_a != root_b {
						self.canon[max(root_a, root_b)] = min(root_a, root_b)
					}
					has_touches = true
				}
			}
		}
		if !has_touches {
			return
		}
		for i in 0 ..< u32(count) {
			self.canon[i] = find_root(self.canon[:], i)
		}
		support.sort_unstable_by_with_data(self.touch_order[:], proc(a, b: u32, data: rawptr) -> bool {
				canon := (^Wavefront_Solver)(data).canon[:]
				return a < b if canon[a] == canon[b] else canon[a] < canon[b]
			}, self)
		i := 0
		for i < count {
			root := self.canon[self.touch_order[i]]
			j := i + 1
			for j < count && self.canon[self.touch_order[j]] == root {
				j += 1
			}
			if j - i >= 2 {
				first := len(self.touch_members)
				append(&self.touch_members, ..self.touch_order[i:j])
				append(&self.touch_ranges, List_Range{first, len(self.touch_members)})
			}
			i = j
		}
	}

	// Whether the rings that touch at a corner stay beside each other there:
	// between the two edges of each, on the outside, there is no edge of another.
	@(private = "file", require_results)
	wavefront_solver_touches_are_apart :: proc(self: ^Wavefront_Solver) -> bool {
		for touch in self.touch_ranges {
			clear(&self.rays)
			for point, k in self.touch_members[touch.start:touch.end] {
				at := int(point)
				ring_idx := 0
				for ring_idx < len(self.ring_ranges) && at >= self.ring_ranges[ring_idx].end {
					ring_idx += 1
				}
				if ring_idx == len(self.ring_ranges) {
					return false
				}
				range := self.ring_ranges[ring_idx]
				count := range.end - range.start
				j := at - range.start
				p := self.norm_pts[at]
				before := self.norm_pts[range.start + (j + count - 1) % count]
				after := self.norm_pts[range.start + (j + 1) % count]
				if !self.ring_forward[ring_idx] {
					before, after = after, before
				}
				append(&self.rays, Ray{angle = vector_angle(before - p), is_in = true, pass = k})
				append(&self.rays, Ray{angle = vector_angle(after - p), is_in = false, pass = k})
			}
			support.sort_unstable_by(self.rays[:], ray_less_angle)
			for ray, i in self.rays {
				if !ray.is_in {
					continue
				}
				next := self.rays[(i + 1) % len(self.rays)]
				if next.is_in || next.pass != ray.pass || next.angle == ray.angle {
					return false
				}
			}
		}
		return true
	}

	// Whether two segments whose ends are `same` corners share one corner, and
	// touch nowhere else.
	@(private = "file", require_results)
	wavefront_solver_share_a_corner :: proc(self: ^Wavefront_Solver, s, t: ^Sweep_Segment) -> bool {
		canon := self.canon[:]
		starts, start_end := canon[s.ia] == canon[t.ia], canon[s.ia] == canon[t.ib]
		end_start, ends := canon[s.ib] == canon[t.ia], canon[s.ib] == canon[t.ib]
		if int(starts) + int(start_end) + int(end_start) + int(ends) != 1 {
			return false
		}
		// The other end of each.
		u := s.b if starts || start_end else s.a
		w := t.b if starts || end_start else t.a
		return(
			point_segment_distance2(u, t.a, t.b) > TOUCH_EPS * TOUCH_EPS &&
			point_segment_distance2(w, s.a, s.b) > TOUCH_EPS * TOUCH_EPS \
		)
	}

	// Whether no ring crosses itself or another, and the holes are in the outer
	// ring and not in each other. Rings may touch at corners.
	@(private = "file", require_results)
	wavefront_solver_is_simple :: proc(self: ^Wavefront_Solver) -> bool {
		clear(&self.sweep_segments)
		for range, ring_idx in self.ring_ranges {
			count := range.end - range.start
			for j in 0 ..< count {
				ia, ib := range.start + j, range.start + (j + 1) % count
				a, b := self.norm_pts[ia], self.norm_pts[ib]
				append(
					&self.sweep_segments,
					Sweep_Segment {
						min = linalg.min(a, b),
						max = linalg.max(a, b),
						a = a,
						b = b,
						ia = u32(ia),
						ib = u32(ib),
						ring = u32(ring_idx),
						edge = u32(j),
						ring_len = u32(count),
					},
				)
			}
		}
		segments := self.sweep_segments[:]
		support.sort_unstable_by(segments, proc(s, t: Sweep_Segment) -> bool {
			return support.total_cmp(s.min.x, t.min.x) == .Less
		})
		has_touches := len(self.touch_ranges) > 0
		for &s, i in segments {
			for &t in segments[i + 1:] {
				if t.min.x > s.max.x + TOUCH_EPS {
					break
				}
				if t.max.y + TOUCH_EPS < s.min.y || t.min.y > s.max.y + TOUCH_EPS {
					continue
				}
				if s.ring == t.ring {
					s_first := (s.edge + 1) % s.ring_len == t.edge
					if s_first || (t.edge + 1) % t.ring_len == s.edge {
						// Two edges with a corner between them, which must not fold
						// back on each other.
						first, second := &s, &t
						if !s_first {
							first, second = second, first
						}
						if point_segment_distance2(second.b, first.a, first.b) <= DUP_EPS * DUP_EPS ||
						   point_segment_distance2(first.a, second.a, second.b) <= DUP_EPS * DUP_EPS {
							return false
						}
						continue
					}
				}
				if segments_touch(s.a, s.b, t.a, t.b) &&
				   !(has_touches && wavefront_solver_share_a_corner(self, &s, &t)) {
					return false
				}
			}
		}
		if has_touches && !wavefront_solver_touches_are_apart(self) {
			return false
		}
		// Rings touch only at corners, so the middle of an edge is on no other
		// ring, and tells which rings its own is in.
		for hole, h in self.ring_ranges {
			if h == 0 {
				continue
			}
			p := glam.d_vec2_midpoint(self.norm_pts[hole.start], self.norm_pts[hole.start + 1])
			for range, g in self.ring_ranges {
				if g != h && point_in_ring(p, self.norm_pts[range.start:range.end]) != (g == 0) {
					return false
				}
			}
		}
		return true
	}

	@(private = "file")
	wavefront_solver_new_piece :: proc(self: ^Wavefront_Solver, line, start, end: u32) -> u32 {
		id := u32(len(self.pieces))
		append(
			&self.pieces,
			Piece_Of_Line {
				line = line,
				start = start,
				end = end,
				alive = true,
				alive_idx = u32(len(self.alive_pieces)),
				line_next = self.line_head[line],
			},
		)
		self.line_head[line] = id
		append(&self.alive_pieces, id)
		of := self.lines[line]
		append(&self.alive_piece_nc, [3]f64{of.n.x, of.n.y, of.c})
		return id
	}

	// Adds the vertex that is at `pos` at time `t`, between two pieces with the
	// interior angle `sigma`. Only a vertex that `may_overlap`, of an event, can
	// have no width.
	@(private = "file")
	wavefront_solver_push_vertex :: proc(
		self: ^Wavefront_Solver,
		pos: [2]f64,
		t: f64,
		in_p, out_p, node: u32,
		sigma: f64,
		may_overlap: bool,
	) -> u32 {
		id := u32(len(self.verts))
		sector := support.clamp_nan(sigma, 0.0, TAU)
		zip := may_overlap && sector < EPS_ANG
		vel: [2]f64
		if !zip {
			line_in, line_out := wavefront_solver_line(self, in_p), wavefront_solver_line(self, out_p)
			det := linalg.cross(line_in.n, line_out.n)
			if abs(det) > 1e-6 && sector > 1e-4 && sector < TAU - 1e-4 {
				vel = [2]f64{line_out.n.y - line_in.n.y, line_in.n.x - line_out.n.x} / det
			} else {
				angle := support.clamp_nan(sector, math.sqrt(f64(math.F64_MIN)), TAU - EPS_ANG)
				sin, cos := support.sin_cos(0.5 * angle)
				d := line_out.d
				vel = [2]f64{d.x * cos - d.y * sin, d.x * sin + d.y * cos} / sin
			}
		}
		kin := [5]f64{pos.x, pos.y, vel.x, vel.y, t}
		reflex_idx := NONE
		if !zip && sector > PI + EPS_REFLEX {
			reflex_idx = u32(len(self.reflex))
			append(&self.reflex, id)
			append(&self.reflex_kin, kin)
			append(&self.reflex_best, math.INF_F64)
		}
		append(
			&self.verts,
			Wave_Vertex {
				pos = pos,
				t0 = t,
				vel = vel,
				in_p = in_p,
				out_p = out_p,
				node = node,
				sigma = sector,
				alive = true,
				zip = zip,
				alive_idx = u32(len(self.alive_verts)),
				reflex_idx = reflex_idx,
				split_line = NONE,
			},
		)
		append(&self.alive_verts, id)
		append(&self.alive_kin, kin)
		self.pieces[in_p].end = id
		self.pieces[out_p].start = id
		return id
	}

	// Where vertex `v` is at time `t`.
	@(private = "file", require_results)
	wavefront_solver_position :: #force_inline proc(self: ^Wavefront_Solver, v: u32, t: f64) -> [2]f64 {
		vertex := &self.verts[v]
		return vertex.pos + vertex.vel * (t - vertex.t0)
	}

	// The line of a piece.
	@(private = "file", require_results)
	wavefront_solver_line :: #force_inline proc(self: ^Wavefront_Solver, piece: u32) -> Edge_Line {
		return self.lines[self.pieces[piece].line]
	}

	// Ends vertex `v` at `node`, which leaves an arc.
	@(private = "file")
	wavefront_solver_kill_vertex :: proc(self: ^Wavefront_Solver, v, node: u32) {
		vertex := &self.verts[v]
		if !vertex.alive {
			return
		}
		append(
			&self.arcs,
			Skeleton_Arc {
				a = vertex.node,
				b = node,
				left = self.pieces[vertex.in_p].line,
				right = self.pieces[vertex.out_p].line,
			},
		)
		at, reflex_at := vertex.alive_idx, vertex.reflex_idx
		vertex.alive = false
		vertex.reflex_idx = NONE

		unordered_remove(&self.alive_verts, int(at))
		unordered_remove(&self.alive_kin, int(at))
		if int(at) < len(self.alive_verts) {
			self.verts[self.alive_verts[at]].alive_idx = at
		}
		if reflex_at != NONE {
			unordered_remove(&self.reflex, int(reflex_at))
			unordered_remove(&self.reflex_kin, int(reflex_at))
			unordered_remove(&self.reflex_best, int(reflex_at))
			if int(reflex_at) < len(self.reflex) {
				self.verts[self.reflex[reflex_at]].reflex_idx = reflex_at
			}
		}
		event_queue_remove(&self.queue, event_slot_split(v))
	}

	@(private = "file")
	wavefront_solver_kill_piece :: proc(self: ^Wavefront_Solver, p: u32) {
		piece := &self.pieces[p]
		if !piece.alive {
			return
		}
		piece.alive = false
		at := piece.alive_idx
		unordered_remove(&self.alive_pieces, int(at))
		unordered_remove(&self.alive_piece_nc, int(at))
		if int(at) < len(self.alive_pieces) {
			self.pieces[self.alive_pieces[at]].alive_idx = at
		}

		link := &self.line_head[piece.line]
		for link^ != NONE && link^ != p {
			link = &self.pieces[link^].line_next
		}
		if link^ == p {
			link^ = piece.line_next
		}
		event_queue_remove(&self.queue, event_slot_collapse(p))
	}

	// The node of an event at `p` at time `t`: one that is there, or a new one.
	@(private = "file", require_results)
	wavefront_solver_node_at :: proc(self: ^Wavefront_Solver, p: [2]f64, t: f64) -> u32 {
		#reverse for node, i in self.nodes {
			if i < self.input_count || node.t < t - 4.0 * EPS_T {
				break
			}
			if abs(node.t - t) <= EPS_T && linalg.length2(node.pos - p) <= EPS_P * EPS_P {
				return u32(i)
			}
		}
		append(&self.nodes, Skeleton_Node{pos = p, t = t})
		return u32(len(self.nodes) - 1)
	}

	// Where and when three lines meet.
	@(private = "file", require_results)
	wavefront_solver_three_lines :: proc(self: ^Wavefront_Solver, a, b, c_: u32) -> (pos: [2]f64, t: f64, ok: bool) {
		line_a, line_b, line_c := self.lines[a], self.lines[b], self.lines[c_]
		r1, r2 := line_b.n - line_a.n, line_c.n - line_a.n
		det := linalg.cross(r1, r2)
		if abs(det) < EPS_DET {
			return {}, 0.0, false
		}
		k1, k2 := line_b.c - line_a.c, line_c.c - line_a.c
		pos = {(k1 * r2.y - k2 * r1.y) / det, (r1.x * k2 - r2.x * k1) / det}
		t = linalg.dot(line_a.n, pos) - line_a.c
		return pos, t, support.is_finite(pos) && support.is_finite(t)
	}

	// Where and when the lines `a`, `b` and `c_` of an event meet, which the
	// motion of its vertices puts at `pos` and `t`: as the lines give it, if they
	// tell and agree within `time_slack`.
	@(private = "file", require_results)
	wavefront_solver_refine :: proc(self: ^Wavefront_Solver, a, b, c_: u32, t: f64, pos: [2]f64) -> ([2]f64, f64) {
		exact, exact_t, ok := wavefront_solver_three_lines(self, a, b, c_)
		if ok && exact_t >= self.now - EPS_T && abs(exact_t - t) <= time_slack(t - self.now) {
			return exact, support.max_num(exact_t, self.now)
		}
		return pos, t
	}

	// Where and when piece `p` collapses, at about `t`.
	@(private = "file", require_results)
	wavefront_solver_collapse :: proc(self: ^Wavefront_Solver, p: u32, t: f64) -> ([2]f64, f64) {
		piece := self.pieces[p]
		before := self.pieces[self.verts[piece.start].in_p].line
		after := self.pieces[self.verts[piece.end].out_p].line
		middle := glam.d_vec2_midpoint(
			wavefront_solver_position(self, piece.start, t),
			wavefront_solver_position(self, piece.end, t),
		)
		return wavefront_solver_refine(self, before, piece.line, after, t, middle)
	}

	// Where and when the reflex vertex `r` reaches `line`, at about `t`.
	@(private = "file", require_results)
	wavefront_solver_split_point :: proc(self: ^Wavefront_Solver, r, line: u32, t: f64) -> ([2]f64, f64) {
		before, after := self.pieces[self.verts[r].in_p].line, self.pieces[self.verts[r].out_p].line
		return wavefront_solver_refine(self, before, after, line, t, wavefront_solver_position(self, r, t))
	}

	// Queues the collapse of piece `p`, if it has one.
	@(private = "file")
	wavefront_solver_update_collapse :: proc(self: ^Wavefront_Solver, p: u32) {
		piece := self.pieces[p]
		if !piece.alive {
			return
		}
		start, end := &self.verts[piece.start], &self.verts[piece.end]
		if !start.zip && !end.zip {
			d := self.lines[piece.line].d
			t := self.now
			length := linalg.dot(
				d,
				wavefront_solver_position(self, piece.end, t) - wavefront_solver_position(self, piece.start, t),
			)
			rate := linalg.dot(d, end.vel - start.vel)
			if rate < 0.0 {
				at := t + support.max_num(length, 0.0) / -rate
				if support.is_finite(at) {
					_, at = wavefront_solver_collapse(self, p, at)
					event_queue_set(&self.queue, event_slot_collapse(p), at)
					return
				}
			}
		}
		event_queue_remove(&self.queue, event_slot_collapse(p))
	}

	// When the reflex vertex `r`, now at `at`, splits piece `p`, if it does before
	// `limit`. It is `distance` from the piece's line, which it nears by `closing`
	// in a unit of time.
	@(private = "file", require_results)
	wavefront_solver_split_time :: proc(
		self: ^Wavefront_Solver,
		r, p: u32,
		at: [2]f64,
		distance, closing, limit: f64,
	) -> (
		time_: f64,
		ok: bool,
	) {
		l1 :: #force_inline proc(v: [2]f64) -> f64 {
			return abs(v.x) + abs(v.y)
		}

		piece := self.pieces[p]
		if piece.start == r || piece.end == r {
			return 0.0, false
		}
		start, end, reflex := &self.verts[piece.start], &self.verts[piece.end], &self.verts[r]
		if start.zip || end.zip {
			return 0.0, false
		}
		line := self.lines[piece.line]
		now := self.now
		ahead := support.max_num(distance, 0.0) / closing
		hit := now + ahead
		slack := time_slack(ahead)
		if math.is_nan(hit) || hit >= limit + slack {
			return 0.0, false
		}
		// Whether the vertex can be on the piece then, before the three lines are
		// solved. The velocities' L1 norms are at least their lengths.
		{
			from := linalg.dot(line.d, wavefront_solver_position(self, piece.start, hit))
			to := linalg.dot(line.d, wavefront_solver_position(self, piece.end, hit))
			on := linalg.dot(line.d, at + reflex.vel * ahead)
			margin := 1e-6 + slack * (1.0 + l1(reflex.vel) + l1(start.vel) + l1(end.vel))
			if to < from - margin || on < from - margin || on > to + margin {
				return 0.0, false
			}
		}
		q: [2]f64
		q, hit = wavefront_solver_split_point(self, r, piece.line, hit)
		if hit >= limit {
			return 0.0, false
		}
		// The surgery that made a vertex at this instant has settled it with all
		// that is there.
		if hit - now <= EPS_T && reflex.t0 >= now - EPS_T && linalg.length2(q - at) <= EPS_P * EPS_P {
			return 0.0, false
		}
		from := linalg.dot(line.d, wavefront_solver_position(self, piece.start, hit))
		to := linalg.dot(line.d, wavefront_solver_position(self, piece.end, hit))
		on := linalg.dot(line.d, q)
		TOLERANCE :: 0.5 * EPS_P
		if to < from - TOLERANCE || on < from - TOLERANCE || on > to + TOLERANCE {
			return 0.0, false
		}
		return hit, true
	}

	// Queues the split of `line` by the reflex vertex `r` at `time_`, or none if
	// `line` is `NONE`.
	@(private = "file")
	wavefront_solver_set_split :: proc(self: ^Wavefront_Solver, r: u32, time_: f64, line: u32) {
		vertex := &self.verts[r]
		vertex.split_line = line
		if vertex.reflex_idx != NONE {
			self.reflex_best[vertex.reflex_idx] = time_
		}
		if line == NONE {
			event_queue_remove(&self.queue, event_slot_split(r))
		} else {
			event_queue_set(&self.queue, event_slot_split(r), time_)
		}
	}

	// The distance from the point `at` to the line of `nc` at time `t`, if what
	// nears it by `closing` in a unit of time can reach it before `limit` and
	// `time_slack`: the same as comparing the times, without a division.
	@(private = "file", require_results)
	may_reach :: #force_inline proc(nc: [3]f64, at: [2]f64, closing, t, limit: f64) -> (distance: f64, ok: bool) {
		if closing <= 1e-12 {
			return 0.0, false
		}
		distance = nc[0] * at.x + nc[1] * at.y - nc[2] - t
		if distance < -EPS_P {
			return 0.0, false
		}
		if support.is_finite(limit) && 0.999 * support.max_num(distance, 0.0) >= (limit - t + 1e-7) * closing {
			return 0.0, false
		}
		return distance, true
	}

	// Finds the first of the live pieces that the reflex vertex `r` splits.
	@(private = "file")
	wavefront_solver_rescan :: proc(self: ^Wavefront_Solver, r: u32) {
		best, best_line := math.INF_F64, NONE
		t := self.now
		at, vel := wavefront_solver_position(self, r, t), self.verts[r].vel
		for nc, k in self.alive_piece_nc {
			closing := 1.0 - (nc[0] * vel.x + nc[1] * vel.y)
			distance := may_reach(nc, at, closing, t, best) or_continue
			p := self.alive_pieces[k]
			best = wavefront_solver_split_time(self, r, p, at, distance, closing, best) or_continue
			best_line = self.pieces[p].line
		}
		wavefront_solver_set_split(self, r, best, best_line)
	}

	// Finds the reflex vertices that split piece `p` before anything else.
	@(private = "file")
	wavefront_solver_recheck :: proc(self: ^Wavefront_Solver, p: u32) {
		line := self.pieces[p].line
		of := self.lines[line]
		nc := [3]f64{of.n.x, of.n.y, of.c}
		t := self.now
		for kin, k in self.reflex_kin {
			closing := 1.0 - (nc[0] * kin[2] + nc[1] * kin[3])
			if closing <= 1e-12 {
				continue
			}
			limit := self.reflex_best[k]
			ahead := t - kin[4]
			at := [2]f64{kin[0] + kin[2] * ahead, kin[1] + kin[3] * ahead}
			distance := may_reach(nc, at, closing, t, limit) or_continue
			r := self.reflex[k]
			hit := wavefront_solver_split_time(self, r, p, at, distance, closing, limit) or_continue
			wavefront_solver_set_split(self, r, hit, line)
		}
	}

	// What of a line `wavefront_solver_find_on_line` found.
	@(private = "file")
	Hit :: enum u8 {
		Nothing,
		// The inside of a piece.
		Piece,
		// The end of one.
		Vertex,
	}

	// What of `line` is at `q` at time `t`, which the reflex vertex `r` has
	// reached. `id` is the piece or vertex.
	@(private = "file", require_results)
	wavefront_solver_find_on_line :: proc(
		self: ^Wavefront_Solver,
		line, r: u32,
		q: [2]f64,
		t: f64,
	) -> (
		hit: Hit,
		id: u32,
	) {
		of := self.lines[line]
		along := linalg.dot(of.d, q)
		before, after := self.pieces[self.verts[r].in_p].line, self.pieces[self.verts[r].out_p].line

		// First the ends between this line and one of the vertex's own, as fast
		// acute vertices are too far from it for the close look below.
		for p := self.line_head[line]; p != NONE; p = self.pieces[p].line_next {
			piece := self.pieces[p]
			if piece.start == r || piece.end == r {
				continue
			}
			ends := [2]u32{piece.start, piece.end}
			others := [2]u32 {
				self.pieces[self.verts[piece.start].in_p].line,
				self.pieces[self.verts[piece.end].out_p].line,
			}
			for w, i in ends {
				other := others[i]
				if (other == before || other == after) &&
				   other != line &&
				   !self.verts[w].zip &&
				   abs(linalg.cross(self.lines[other].d, of.d)) > 1e-9 &&
				   linalg.length2(wavefront_solver_position(self, w, t) - q) <= 1e-6 {
					return .Vertex, w
				}
			}
		}

		best_perp := math.INF_F64
		for p := self.line_head[line]; p != NONE; p = self.pieces[p].line_next {
			piece := self.pieces[p]
			if piece.start == r || piece.end == r || self.verts[piece.start].zip || self.verts[piece.end].zip {
				continue
			}
			from := linalg.dot(of.d, wavefront_solver_position(self, piece.start, t))
			to := linalg.dot(of.d, wavefront_solver_position(self, piece.end, t))
			if to < from - EPS_P || along < from - EPS_P || along > to + EPS_P {
				continue
			}
			perp := abs(linalg.dot(of.n, q) - of.c - t)
			if perp > 4.0 * EPS_P || perp >= best_perp {
				continue
			}
			best_perp = perp
			switch {
			case along - from <= EPS_P:
				hit, id = .Vertex, piece.start
			case to - along <= EPS_P:
				hit, id = .Vertex, piece.end
			case:
				hit, id = .Piece, p
			}
		}
		return hit, id
	}

	// The interior angle of the vertex that joins the incoming piece of `a` to
	// the outgoing one of `b`.
	@(private = "file", require_results)
	wavefront_solver_pair_sector :: proc(self: ^Wavefront_Solver, a, b: Pass) -> f64 {
		out_p := b.in_p if b.split else b.out_p
		return ccw_angle(wavefront_solver_line(self, out_p).d, -wavefront_solver_line(self, a.in_p).d)
	}

	// Makes `self.plan` what passes through `p` at time `t`, give or take
	// `radius`, and how it goes on: the vertices, with those `forced`, in passes,
	// and the pieces, with `forced_piece` unless that is `NONE`. `ok` is false if
	// the wavefront isn't made of cycles, and `found` if no vertex is there.
	@(private = "file", require_results)
	wavefront_solver_make_plan :: proc(
		self: ^Wavefront_Solver,
		t: f64,
		p: [2]f64,
		forced: []u32,
		forced_piece: u32,
		radius: f64,
	) -> (
		found: bool,
		ok: bool,
	) {
		self.stamp += 1
		stamp := self.stamp
		plan := &self.plan
		plan_clear(plan)
		plan.stamp = stamp

		for v in forced {
			vertex := &self.verts[v]
			if vertex.alive && vertex.mark != stamp {
				vertex.mark = stamp
				append(&plan.vertices, v)
			}
		}
		for kin, k in self.alive_kin {
			ahead := t - kin[4]
			dx := (kin[0] + kin[2] * ahead) - p.x
			if abs(dx) > radius {
				continue
			}
			dy := (kin[1] + kin[3] * ahead) - p.y
			if dx * dx + dy * dy > radius * radius {
				continue
			}
			v := self.alive_verts[k]
			if self.verts[v].mark != stamp {
				self.verts[v].mark = stamp
				append(&plan.vertices, v)
			}
		}
		if len(plan.vertices) == 0 {
			return false, true
		}

		// The longest chains of those vertices.
		max_walk := len(self.alive_verts) + 1
		for v in plan.vertices {
			if self.verts[v].visit == stamp {
				continue
			}
			first, whole := v, false
			for steps := 1;; steps += 1 {
				if steps > max_walk {
					return true, false
				}
				before := self.pieces[self.verts[first].in_p].start
				if self.verts[before].mark != stamp {
					break
				}
				if before == v {
					whole = true
					break
				}
				first = before
			}
			if whole {
				plan.whole_cycles = true
				at := v
				for steps := 1;; steps += 1 {
					if steps > max_walk {
						return true, false
					}
					vertex := &self.verts[at]
					vertex.visit = stamp
					append(&plan.dead_verts, at)
					append(&plan.dead_pieces, vertex.out_p)
					at = self.pieces[vertex.out_p].end
					if at == v {
						break
					}
				}
				continue
			}
			in_p := self.verts[first].in_p
			last, turned, single := first, 0.0, true
			for steps := 1;; steps += 1 {
				if steps > max_walk {
					return true, false
				}
				vertex := &self.verts[last]
				vertex.visit = stamp
				turned += PI - vertex.sigma
				append(&plan.dead_verts, last)
				next := self.pieces[vertex.out_p].end
				if self.verts[next].mark != stamp {
					break
				}
				append(&plan.dead_pieces, vertex.out_p)
				single = false
				last = next
			}
			out_p := self.verts[last].out_p
			sigma := PI - turned
			// If one vertex is all that is left of the cycle, all of it vanishes
			// here, even if rounding put the tip of a sliver elsewhere. A strip
			// without a width is zipped instead.
			tip := self.pieces[in_p].start
			if tip == self.pieces[out_p].end && abs(sigma) > EPS_ANG {
				self.verts[tip].mark = stamp
				self.verts[tip].visit = stamp
				append(&plan.dead_verts, tip)
				append(&plan.dead_pieces, in_p, out_p)
				plan.whole_cycles = true
				continue
			}
			// A chain that turns by more than half a turn can't collapse alone: a
			// larger radius finds what is missing.
			if !(sigma >= -EPS_ANG && sigma <= TAU + EPS_ANG) {
				plan.consistent = false
			}
			append(
				&plan.passes,
				Pass{in_p = in_p, out_p = out_p, sigma = support.clamp_nan(sigma, 0.0, TAU), single = single},
			)
		}

		// The pieces that `p` is on.
		if forced_piece != NONE {
			piece := &self.pieces[forced_piece]
			if piece.alive && self.verts[piece.start].mark != stamp && self.verts[piece.end].mark != stamp {
				piece.mark = stamp
				append(&plan.passes, Pass{in_p = forced_piece, out_p = NONE, sigma = PI, split = true})
			}
		}
		for nc, k in self.alive_piece_nc {
			if abs(nc[0] * p.x + nc[1] * p.y - nc[2] - t) > radius {
				continue
			}
			id := self.alive_pieces[k]
			piece := &self.pieces[id]
			start, end := &self.verts[piece.start], &self.verts[piece.end]
			if piece.mark == stamp || start.mark == stamp || end.mark == stamp || start.zip || end.zip {
				continue
			}
			d := self.lines[piece.line].d
			from := linalg.dot(d, wavefront_solver_position(self, piece.start, t))
			to := linalg.dot(d, wavefront_solver_position(self, piece.end, t))
			on := linalg.dot(d, p)
			if from < on && on < to {
				piece.mark = stamp
				append(&plan.passes, Pass{in_p = id, out_p = NONE, sigma = PI, split = true})
			}
		}

		wavefront_solver_pair_passes(self)
		return true, true
	}

	// Pairs the incoming ray of each pass of the plan with the outgoing one next
	// to it, clockwise around the point.
	@(private = "file")
	wavefront_solver_pair_passes :: proc(self: ^Wavefront_Solver) {
		directions :: proc(self: ^Wavefront_Solver, pass: Pass) -> (d_in, d_out: [2]f64) {
			d_in = wavefront_solver_line(self, pass.in_p).d
			return d_in, d_in if pass.split else wavefront_solver_line(self, pass.out_p).d
		}

		plan := &self.plan
		if len(plan.passes) == 0 {
			return
		}
		if len(plan.passes) == 1 {
			d_in, d_out := directions(self, plan.passes[0])
			tied := linalg.dot(-d_in, d_out) > 0.0 && abs(linalg.cross(-d_in, d_out)) < EPS_ANG
			append(&plan.pairs, Pass_Pair{0, 0, tied})
			return
		}

		clear(&self.rays)
		for pass, k in plan.passes {
			d_in, d_out := directions(self, pass)
			append(&self.rays, Ray{angle = vector_angle(-d_in), is_in = true, pass = k})
			append(&self.rays, Ray{angle = vector_angle(d_out), is_in = false, pass = k})
		}
		support.sort_unstable_by(self.rays[:], ray_less_angle)

		// From the ray after the widest gap on, so that no cluster is on both
		// ends.
		count := len(self.rays)
		widest, first := -1.0, 0
		for ray, i in self.rays {
			next := self.rays[i + 1].angle if i + 1 < count else self.rays[0].angle + TAU
			if next - ray.angle > widest {
				widest, first = next - ray.angle, (i + 1) % count
			}
		}
		slice.rotate_left(self.rays[:], first)

		// Of rays with nearly one angle the outgoing come first, so that a sector
		// without a width pairs as inside the wavefront, not outside.
		cluster: u32
		for &ray, i in self.rays {
			if i > 0 {
				gap := ray.angle - self.rays[i - 1].angle
				if gap < 0.0 {
					gap += TAU
				}
				if gap >= EPS_ANG {
					cluster += 1
				}
			}
			ray.cluster = cluster
			ray.order = u32(i)
		}
		support.sort_unstable_by(self.rays[:], ray_less_cluster)
		for ray, i in self.rays {
			if !ray.is_in {
				slice.rotate_left(self.rays[:], i)
				break
			}
		}

		// As parentheses: each incoming ray closes the last outgoing one that is
		// open.
		clear(&self.stack)
		clear(&self.lone_in)
		for ray, i in self.rays {
			if !ray.is_in {
				append(&self.stack, i)
			} else if len(self.stack) > 0 {
				open := self.rays[pop(&self.stack)]
				append(&plan.pairs, Pass_Pair{ray.pass, open.pass, open.cluster == ray.cluster})
			} else {
				append(&self.lone_in, i)
			}
		}
		if len(self.lone_in) > 0 {
			plan.consistent = false
		}

		// Passes that would each go on alone have met within rounding: they are
		// joined in the order of the middles of their gaps.
		if !plan.whole_cycles && len(self.lone_in) == 0 && len(self.stack) == 0 && plan_separates(plan) {
			clear(&self.gaps)
			for pass, k in plan.passes {
				middle := vector_angle(-wavefront_solver_line(self, pass.in_p).d) + 0.5 * (TAU - pass.sigma)
				if middle >= TAU {
					middle -= TAU
				}
				append(&self.gaps, Pass_Gap{middle, k})
			}
			support.sort_unstable_by(self.gaps[:], proc(a, b: Pass_Gap) -> bool {
				order := support.total_cmp(a.middle, b.middle)
				return a.pass < b.pass if order == .Equal else order == .Less
			})
			clear(&plan.pairs)
			for gap, k in self.gaps {
				append(&plan.pairs, Pass_Pair{self.gaps[(k + 1) % len(self.gaps)].pass, gap.pass, false})
			}
		}

		// A new vertex between two passes fits into the sectors of both.
		for pair in plan.pairs {
			if pair.in_pass == pair.out_pass || pair.tied {
				continue
			}
			a, b := plan.passes[pair.in_pass], plan.passes[pair.out_pass]
			if wavefront_solver_pair_sector(self, a, b) > support.min_num(a.sigma, b.sigma) + 1e-9 {
				plan.consistent = false
			}
		}
		for i in 0 ..< min(len(self.lone_in), len(self.stack)) {
			in_pass, out_pass := self.rays[self.lone_in[i]].pass, self.rays[self.stack[i]].pass
			append(&plan.pairs, Pass_Pair{in_pass, out_pass, false})
		}
	}

	// Resolves all that happens at `p` at time `t`, in a larger radius up to
	// `EPS_P_MAX` while the plan isn't consistent. `forced` are vertices that are
	// there, `forced_piece` is a piece or `NONE`, and `node` the skeleton's node
	// there or `NONE`. `changed` says whether the wavefront is another, and `ok`
	// is false if it can't be told how it goes on.
	@(private = "file", require_results)
	wavefront_solver_surgery :: proc(
		self: ^Wavefront_Solver,
		t: f64,
		p: [2]f64,
		forced: []u32,
		forced_piece := NONE,
		node := NONE,
	) -> (
		changed: bool,
		ok: bool,
	) {
		radius := EPS_P
		has_prev := false
		for {
			found := wavefront_solver_make_plan(self, t, p, forced, forced_piece, radius) or_return
			if !found {
				return false, true
			}
			// A larger radius that finds nothing to do can't mend a plan: the last
			// one stays, and its inverted slivers are closed below.
			if has_prev && plan_is_noop(&self.plan) {
				self.plan, self.prev_plan = self.prev_plan, self.plan
				break
			}
			if self.plan.consistent || radius >= EPS_P_MAX {
				break
			}
			radius *= 10.0
			self.plan, self.prev_plan = self.prev_plan, self.plan
			has_prev = true
		}
		plan := &self.plan
		if plan_is_noop(plan) {
			return false, true
		}
		if len(plan.pairs) != len(plan.passes) {
			return false, false
		}

		node := node
		if node == NONE {
			node = wavefront_solver_node_at(self, p, t)
		}
		for &pass in plan.passes {
			if pass.split {
				piece := self.pieces[pass.in_p]
				pass.out_p = wavefront_solver_new_piece(self, piece.line, NONE, piece.end)
				self.verts[piece.end].in_p = pass.out_p
			}
		}
		for v in plan.dead_verts {
			wavefront_solver_kill_vertex(self, v, node)
		}
		for piece in plan.dead_pieces {
			wavefront_solver_kill_piece(self, piece)
		}

		clear(&self.new_verts)
		clear(&self.modified)
		for pair in plan.pairs {
			a, b := plan.passes[pair.in_pass], plan.passes[pair.out_pass]
			joins_two := pair.in_pass != pair.out_pass
			angle := ccw_angle(wavefront_solver_line(self, b.out_p).d, -wavefront_solver_line(self, a.in_p).d)
			sigma := angle
			switch {
			// The rays coincide: an angle of nearly a turn is one without a width.
			case pair.tied:
				if !(angle < PI) {
					sigma = 0.0
				}
			// The inverted sliver of an event that comes a little late, which is
			// closed as one without a width.
			case joins_two && angle > support.min_num(a.sigma, b.sigma) + 1e-9 && TAU - angle < SLIVER:
				sigma = 0.0
			// A pass that goes on turns by about as much as it did.
			case !joins_two:
				for candidate in ([2]f64{angle - TAU, angle + TAU}) {
					if abs(candidate - a.sigma) < abs(sigma - a.sigma) {
						sigma = candidate
					}
				}
			}
			append(&self.new_verts, wavefront_solver_push_vertex(self, p, t, a.in_p, b.out_p, node, sigma, true))
			for piece in ([2]u32{a.in_p, b.out_p}) {
				if self.pieces[piece].modified != plan.stamp {
					self.pieces[piece].modified = plan.stamp
					append(&self.modified, piece)
				}
			}
		}

		for v in self.new_verts {
			if self.verts[v].zip {
				append(&self.zips, v)
			}
		}
		for piece in self.modified {
			wavefront_solver_update_collapse(self, piece)
		}
		for v in self.new_verts {
			if self.verts[v].reflex_idx != NONE {
				wavefront_solver_rescan(self, v)
			}
		}
		for piece in self.modified {
			wavefront_solver_recheck(self, piece)
		}
		return true, true
	}

	// Moves the vertex `z`, whose sector has no width, along its two pieces to the
	// end of the shorter one, and goes on there.
	@(private = "file", require_results)
	wavefront_solver_zip :: proc(self: ^Wavefront_Solver, z: u32, t: f64) -> bool {
		vertex := &self.verts[z]
		start, end := self.pieces[vertex.in_p].start, self.pieces[vertex.out_p].end
		d := wavefront_solver_line(self, vertex.out_p).d
		at_start, at_end := wavefront_solver_position(self, start, t), wavefront_solver_position(self, end, t)
		to_start, to_end := linalg.dot(d, at_start - vertex.pos), linalg.dot(d, at_end - vertex.pos)
		q: [2]f64
		forced := [3]u32{z, start, end}
		forced_count := 2
		switch {
		case start == end:
			// A cycle of two vertices closes at the far one if that has no width
			// either, and else here, where the two lines meet.
			q = at_start if self.verts[start].zip else vertex.pos
		case abs(to_start - to_end) <= EPS_P:
			q = glam.d_vec2_midpoint(at_start, at_end)
			forced_count = 3
		case to_start > to_end:
			q = at_end
			forced[1] = end
		case:
			q = at_start
		}
		vertex.pos, vertex.t0, vertex.vel = q, t, {}
		self.alive_kin[vertex.alive_idx] = {q.x, q.y, 0.0, 0.0, t}
		_, ok := wavefront_solver_surgery(self, t, q, forced[:forced_count])
		return ok
	}

	// Zips the vertices that are left to zip, and counts them on `steps`, which
	// must stay within `budget`.
	@(private = "file", require_results)
	wavefront_solver_drain_zips :: proc(self: ^Wavefront_Solver, steps: ^int, budget: int) -> bool {
		for len(self.zips) > 0 {
			z := pop(&self.zips)
			if !self.verts[z].alive {
				continue
			}
			steps^ += 1
			if steps^ > budget {
				return false
			}
			wavefront_solver_zip(self, z, self.now) or_return
		}
		return true
	}

	// Moves the wavefront until nothing is left of it, and returns whether that
	// came about.
	@(private = "file", require_results)
	wavefront_solver_run :: proc(self: ^Wavefront_Solver) -> bool {
		// Rings that touch at a corner are joined there at time 0.
		for touch in self.touch_ranges {
			members := self.touch_members[touch.start:touch.end]
			corner := members[0]
			_ = wavefront_solver_surgery(self, 0.0, self.verts[corner].pos, members, node = corner) or_return
		}
		for piece in self.alive_pieces {
			wavefront_solver_update_collapse(self, piece)
		}
		for r in self.reflex {
			wavefront_solver_rescan(self, r)
		}

		budget := 200 * self.input_count + 10_000
		steps := 0
		wavefront_solver_drain_zips(self, &steps, budget) or_return
		for event in event_queue_pop(&self.queue) {
			steps += 1
			if steps > budget {
				return false
			}
			t := support.max_num(event.time, self.now)
			self.now = t
			if event.slot & 1 == 0 {
				p := event.slot >> 1
				piece := self.pieces[p]
				q, _ := wavefront_solver_collapse(self, p, t)
				_ = wavefront_solver_surgery(self, t, q, {piece.start, piece.end}) or_return
			} else {
				r := event.slot >> 1
				vertex := self.verts[r]
				if vertex.reflex_idx != NONE {
					self.reflex_best[vertex.reflex_idx] = math.INF_F64
				}
				q, _ := wavefront_solver_split_point(self, r, vertex.split_line, t)
				changed := false
				switch hit, id := wavefront_solver_find_on_line(self, vertex.split_line, r, q, t); hit {
				case .Piece:
					changed = wavefront_solver_surgery(self, t, q, {r}, forced_piece = id) or_return
				case .Vertex:
					changed = wavefront_solver_surgery(self, t, q, {r, id}) or_return
				case .Nothing:
				}
				if !changed && self.verts[r].alive {
					wavefront_solver_rescan(self, r)
				}
			}
			wavefront_solver_drain_zips(self, &steps, budget) or_return
		}
		return len(self.alive_verts) == 0
	}

	// Joins the arcs into the faces of `out`, and returns whether each closes.
	@(private = "file", require_results)
	wavefront_solver_assemble_faces :: proc(self: ^Wavefront_Solver, out: ^Skeleton_Out) -> bool {
		// The node of a corner that rings touch at, for each of its points.
		canon_node :: #force_inline proc(self: ^Wavefront_Solver, node: u32) -> u32 {
			return self.canon[node] if int(node) < len(self.canon) else node
		}

		clear(&self.half_arcs)
		for arc in self.arcs {
			a, b := canon_node(self, arc.a), canon_node(self, arc.b)
			if a != b {
				append(&self.half_arcs, [3]u32{arc.left, a, b}, [3]u32{arc.right, b, a})
			}
		}
		support.sort_unstable_by(self.half_arcs[:], proc(a, b: [3]u32) -> bool {
			if a[0] != b[0] {
				return a[0] < b[0]
			}
			if a[1] != b[1] {
				return a[1] < b[1]
			}
			return a[2] < b[2]
		})
		resize(&self.half_arcs, len(slice.unique(self.half_arcs[:])))

		face_count := len(out.face_edges)
		clear(&self.half_first)
		resize(&self.half_first, face_count + 1)
		for half in self.half_arcs {
			self.half_first[half[0] + 1] += 1
		}
		for f in 0 ..< face_count {
			self.half_first[f + 1] += self.half_first[f]
		}
		clear(&self.half_used)
		resize(&self.half_used, len(self.half_arcs))

		reserve(&out.face_ranges, face_count)
		for edge, f in out.face_edges {
			first, last := self.half_first[f], self.half_first[f + 1]
			face_start := len(out.face_verts)
			append(&out.face_verts, edge.end)

			start, at := canon_node(self, u32(edge.start)), canon_node(self, u32(edge.end))
			back := self.nodes[start].pos - self.nodes[at].pos
			for steps := 1; at != start; steps += 1 {
				if steps > last - first + 1 {
					return false
				}
				// The face's half arcs from here that aren't used: the only one, or
				// that which turns least from the way back, clockwise.
				from, to := first, last
				for from < to {
					middle := (from + to) / 2
					if self.half_arcs[middle][1] < at {
						from = middle + 1
					} else {
						to = middle
					}
				}
				chosen, choices := -1, 0
				for k := from; k < last && self.half_arcs[k][1] == at; k += 1 {
					if !self.half_used[k] {
						if chosen < 0 {
							chosen = k
						}
						choices += 1
					}
				}
				if chosen < 0 {
					return false
				}
				if choices > 1 {
					best := math.INF_F64
					for k := from; k < last && self.half_arcs[k][1] == at; k += 1 {
						if self.half_used[k] {
							continue
						}
						angle := ccw_angle(self.nodes[self.half_arcs[k][2]].pos - self.nodes[at].pos, back)
						if angle <= 0.0 {
							angle = TAU
						}
						if angle < best {
							chosen, best = k, angle
						}
					}
				}
				self.half_used[chosen] = true
				next := self.half_arcs[chosen][2]
				back = self.nodes[at].pos - self.nodes[next].pos
				at = next
				append(&out.face_verts, edge.start if next == start else int(next))
			}
			append(&out.face_ranges, List_Range{face_start, len(out.face_verts)})
		}
		return true
	}
}
