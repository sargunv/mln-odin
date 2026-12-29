package mln_third_party_geo_straight_skeleton

// Wavefront propagation.
//
// The wavefront is a set of cycles of moving vertices. Each wavefront edge
// ("piece") lies on the offset line of one input edge; a vertex sits where two
// pieces meet and moves along the bisector of the interior sector between them.
// Events are found with an indexed priority queue:
//
// - edge event: the two endpoints of a piece meet;
// - split event: a reflex vertex reaches a piece (or the endpoint of a piece).
//
// Every event is resolved by the same local operation, `engine_surgery`: at the
// event point it collects every live vertex and every piece that passes through
// that point at that time, groups the vertices into chains ("passes" of the
// wavefront through the point), orders the passes by the angular gap they leave
// outside the wavefront, and reconnects consecutive passes with new vertices.
// Simultaneous events at one point (four edges of a square, the centre of a
// regular polygon, two reflex vertices meeting head-on, a split that coincides
// with an edge collapse) are therefore resolved in one step, whatever order the
// queue produced them in.
//
// A new vertex whose interior sector has zero width (two anti-parallel pieces
// lying on top of each other, as in a rectangle once its short edges are gone)
// is "zipped": it slides along the overlap at the same instant until it reaches
// the end of the shorter piece, and the surgery runs again there. This is how
// ridges between parallel edges are produced.

import "core:math"
import "core:math/linalg"
import "core:mem"
import "core:slice"

import "mln:support"

// The constants are typed so that arithmetic on them rounds to f64 at each
// step.

// Position tolerance (normalised units: the larger side of the bounding box is 1).
@(private)
EPS_P :: f64(1e-12)
// An inconsistent new vertex whose rays are closer than this (radians) is closed as a sliver.
@(private = "file")
SLIVER :: f64(1e-3)
// Largest collection radius an inconsistent surgery may widen to.
@(private = "file")
EPS_P_MAX :: f64(1e-7)
// Time tolerance used when merging skeleton nodes.
@(private)
EPS_T :: f64(1e-12)
// Interior sectors narrower than this are treated as zero-width (zipped).
@(private)
EPS_ANG :: f64(1e-10)
// Minimum |det| of the three-line system for using it instead of vertex trajectories.
@(private = "file")
EPS_DET :: f64(1e-6)
// A vertex is reflex when its interior sector exceeds π by more than this.
@(private = "file")
EPS_REFLEX :: f64(1e-12)

// The index of no vertex, piece, line or node.
@(private = "file")
NONE :: max(u32)

@(private = "file")
Line :: struct {
	// unit direction of the input edge
	d: V2,
	// inward unit normal (left of `d`)
	n: V2,
	// offset line at time t: n·p = c + t
	c: f64,
}

@(private = "file")
Vert :: struct {
	pos:        V2,
	t0:         f64,
	vel:        V2,
	in_p:       u32,
	out_p:      u32,
	node:       u32,
	// interior sector angle, in [0, 2π]
	sigma:      f64,
	alive:      bool,
	reflex:     bool,
	zip:        bool,
	alive_idx:  u32,
	reflex_idx: u32,
	split_line: u32,
	split_time: f64,
	mark:       u32,
	visit:      u32,
}

@(private = "file")
Piece :: struct {
	line:      u32,
	start:     u32,
	end:       u32,
	alive:     bool,
	alive_idx: u32,
	mark:      u32,
	modified:  u32,
}

@(private)
Node :: struct {
	pos: V2,
	t:   f64,
}

// A skeleton arc traced by one wavefront vertex: from node `a` to node `b`, with the face of
// line `left` on one side (the vertex's incoming piece) and `right` on the other.
@(private)
Arc :: struct {
	a:     u32,
	b:     u32,
	left:  u32,
	right: u32,
}

@(private)
Output :: struct {
	nodes: [dynamic]Node, // Owned.
	arcs:  [dynamic]Arc, // Owned.
}

@(private)
output_destroy :: proc(self: ^Output) {
	delete(self.nodes)
	delete(self.arcs)
	self^ = {}
}

// Why the propagation failed; `.None` is success.
@(private)
Engine_Error :: enum u8 {
	None,
	// The propagation did not terminate within the iteration budget.
	Runaway,
	// Wavefront vertices were still alive when no event was left.
	Unfinished,
}

@(private = "file")
Pass :: struct {
	in_p:   u32,
	out_p:  u32,
	// interior sector of the pass before the event
	sigma:  f64,
	// a single vertex, no collapsed piece
	single: bool,
	// a piece passing through the point (to be split)
	split:  bool,
}

// The pass whose In ray is joined, the pass whose Out ray it is joined to, and
// whether the two rays are (numerically) tied.
@(private = "file")
Plan_Pair :: struct {
	in_pass:  int,
	out_pass: int,
	tied:     bool,
}

@(private = "file")
Plan :: struct {
	st:           u32,
	vs:           [dynamic]u32, // Owned.
	es:           [dynamic]u32, // Owned.
	passes:       [dynamic]Pass, // Owned.
	pairs:        [dynamic]Plan_Pair, // Owned.
	dead_verts:   [dynamic]u32, // Owned.
	dead_pieces:  [dynamic]u32, // Owned.
	whole_cycles: bool,
	consistent:   bool,
}

@(private = "file")
plan_destroy :: proc(self: ^Plan) {
	delete(self.vs)
	delete(self.es)
	delete(self.passes)
	delete(self.pairs)
	delete(self.dead_verts)
	delete(self.dead_pieces)
	self^ = {}
}

// Every pair joins a lone vertex's pass back to itself.
@(private = "file")
all_single :: proc(pairs: []Plan_Pair, passes: []Pass) -> bool {
	for pair in pairs {
		if !(pair.in_pass == pair.out_pass && passes[pair.in_pass].single) {
			return false
		}
	}
	return true
}

// Every pass is a lone vertex joined back to itself: nothing to do.
@(private = "file")
plan_is_noop :: proc(self: ^Plan) -> bool {
	return !self.whole_cycles && all_single(self.pairs[:], self.passes[:])
}

@(private = "file")
Ray :: struct {
	ang:     f64,
	is_in:   bool,
	pass:    int,
	cluster: int,
}

// By angle, then In rays after Out rays, then by pass.
@(private = "file")
ray_cmp_ang :: proc(a, b: Ray) -> slice.Ordering {
	if by_ang := support.total_cmp(a.ang, b.ang); by_ang != .Equal {
		return by_ang
	}
	if by_in := slice.cmp(int(a.is_in), int(b.is_in)); by_in != .Equal {
		return by_in
	}
	return slice.cmp(a.pass, b.pass)
}

// By cluster, then In rays after Out rays.
@(private = "file")
ray_cmp_cluster :: proc(a, b: Ray) -> slice.Ordering {
	if by_cluster := slice.cmp(a.cluster, b.cluster); by_cluster != .Equal {
		return by_cluster
	}
	return slice.cmp(int(a.is_in), int(b.is_in))
}

// The middle of a pass's exterior gap, and the pass.
@(private = "file")
Order :: struct {
	middle: f64,
	pass:   int,
}

// What `engine_find_on_line` found at a point of a line.
@(private = "file")
Hit :: union #no_nil {
	Hit_Interior,
	Hit_Vertex,
	Hit_Nothing,
}

// A piece.
@(private = "file")
Hit_Interior :: distinct u32

// A vertex.
@(private = "file")
Hit_Vertex :: distinct u32

@(private = "file")
Hit_Nothing :: struct {}

@(private)
Engine :: struct {
	lines:          [dynamic]Line, // Owned.
	verts:          [dynamic]Vert, // Owned.
	pieces:         [dynamic]Piece, // Owned.
	line_pieces:    [dynamic][dynamic]u32, // Owned.
	alive_verts:    [dynamic]u32, // Owned.
	alive_pieces:   [dynamic]u32, // Owned.
	// kinematics of each live vertex (pos.x, pos.y, vel.x, vel.y, t0), parallel to `alive_verts`
	alive_kin:      [dynamic][5]f64, // Owned.
	// line of each live piece (n.x, n.y, c), parallel to `alive_pieces`
	alive_piece_nc: [dynamic][3]f64, // Owned.
	reflex:         [dynamic]u32, // Owned.
	// kinematics of each reflex vertex (pos.x, pos.y, vel.x, vel.y, t0), parallel to `reflex`
	reflex_kin:     [dynamic][5]f64, // Owned.
	// current split time of each reflex vertex, parallel to `reflex`
	reflex_best:    [dynamic]f64, // Owned.
	queue:          Event_Queue, // Owned.
	nodes:          [dynamic]Node, // Owned.
	n_input:        int,
	arcs:           [dynamic]Arc, // Owned.
	now:            f64,
	stamp:          u32,
	zips:           [dynamic]u32, // Owned.
	modified:       [dynamic]u32, // Owned.
	new_verts:      [dynamic]u32, // Owned.
	// node to use for the next surgery instead of looking one up (rings touching at time 0)
	node_override:  u32,
	allocator:      mem.Allocator,
}

// Queue slots: even = edge event of a piece, odd = split event of a vertex. At equal times the
// queue pops even slots first, so an edge collapse is resolved before a split at the same instant.
@(private = "file")
eslot :: #force_inline proc(p: u32) -> u32 {
	return 2 * p
}

@(private = "file")
sslot :: #force_inline proc(v: u32) -> u32 {
	return 2 * v + 1
}

// The wavefront of `rings` at time 0. Returns memory from `allocator`, which the engine keeps for
// everything it allocates later; `engine_run` consumes it, else free it with `engine_destroy`.
@(private)
engine_make :: proc(rings: [][dynamic]V2, allocator := context.allocator) -> Engine {
	total := 0
	for r in rings {
		total += len(r)
	}
	e := Engine {
		lines          = make([dynamic]Line, 0, total, allocator),
		verts          = make([dynamic]Vert, 0, total * 3, allocator),
		pieces         = make([dynamic]Piece, 0, total * 2, allocator),
		line_pieces    = make([dynamic][dynamic]u32, 0, total, allocator),
		alive_verts    = make([dynamic]u32, 0, total, allocator),
		alive_pieces   = make([dynamic]u32, 0, total, allocator),
		alive_piece_nc = make([dynamic][3]f64, 0, total, allocator),
		alive_kin      = make([dynamic][5]f64, 0, total, allocator),
		reflex         = make([dynamic]u32, allocator),
		reflex_kin     = make([dynamic][5]f64, allocator),
		reflex_best    = make([dynamic]f64, allocator),
		queue          = event_queue_make(allocator),
		nodes          = make([dynamic]Node, 0, total * 2, allocator),
		n_input        = total,
		arcs           = make([dynamic]Arc, 0, total * 3, allocator),
		zips           = make([dynamic]u32, allocator),
		modified       = make([dynamic]u32, allocator),
		new_verts      = make([dynamic]u32, allocator),
		node_override  = NONE,
		allocator      = allocator,
	}
	for ring in rings {
		n := len(ring)
		vb := u32(len(e.verts))
		eb := u32(len(e.lines))
		for j in 0 ..< n {
			a := ring[j]
			b := ring[(j + 1) % n]
			v := b - a
			l := norm(v)
			d := v / l
			nn := V2{-d[1], d[0]}
			append(&e.lines, Line{d = d, n = nn, c = linalg.dot(nn, a)})
			append(&e.line_pieces, make([dynamic]u32, allocator))
		}
		for j in 0 ..< u32(n) {
			pid := engine_add_piece(&e, eb + j, vb + j, vb + (j + 1) % u32(n))
			assert(pid == eb + j)
		}
		for p, j in ring {
			in_p := eb + u32((j + n - 1) % n)
			out_p := eb + u32(j)
			d_in := e.lines[in_p].d
			d_out := e.lines[out_p].d
			sigma := ccw_angle(d_out, -d_in)
			id := u32(len(e.verts))
			append(&e.nodes, Node{pos = p, t = 0.0})
			engine_push_vert(&e, p, 0.0, in_p, out_p, id, sigma, false)
		}
	}
	return e
}

@(private)
engine_destroy :: proc(self: ^Engine) {
	delete(self.lines)
	delete(self.verts)
	delete(self.pieces)
	for pieces in self.line_pieces {
		delete(pieces)
	}
	delete(self.line_pieces)
	delete(self.alive_verts)
	delete(self.alive_pieces)
	delete(self.alive_kin)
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
	self^ = {}
}

@(private = "file")
engine_add_piece :: proc(self: ^Engine, line, start, end: u32) -> u32 {
	id := u32(len(self.pieces))
	append(
		&self.pieces,
		Piece{line = line, start = start, end = end, alive = true, alive_idx = u32(len(self.alive_pieces))},
	)
	append(&self.alive_pieces, id)
	ln := self.lines[line]
	append(&self.alive_piece_nc, [3]f64{ln.n[0], ln.n[1], ln.c})
	append(&self.line_pieces[line], id)
	return id
}

// `overlap`: the vertex joins two pieces that may lie on top of each other (it comes out of an
// event); a sector below `EPS_ANG` then means zero width. An input vertex is never zero-width,
// however sharp: it moves (fast) like any other.
@(private = "file")
engine_push_vert :: proc(self: ^Engine, pos: V2, t: f64, in_p, out_p, node: u32, sigma: f64, overlap: bool) -> u32 {
	id := u32(len(self.verts))
	sector := support.clamp_nan(sigma, 0.0, TAU)
	zip := overlap && sector < EPS_ANG
	reflex := !zip && sector > PI + EPS_REFLEX
	vel: V2
	if !zip {
		s := support.clamp_nan(sector, math.sqrt(f64(math.F64_MIN)), TAU - EPS_ANG)
		d_out := self.lines[self.pieces[out_p].line].d
		bis := rot(d_out, 0.5 * s)
		// `sin_cos`, not `math.sin`: libm's own `sin` differs in the last bit
		// for some angles, and the results are compared bit for bit.
		half_sin, _ := support.sin_cos(0.5 * s)
		vel = bis * (1.0 / half_sin)
	}
	append(
		&self.verts,
		Vert {
			pos = pos,
			t0 = t,
			vel = vel,
			in_p = in_p,
			out_p = out_p,
			node = node,
			sigma = sector,
			alive = true,
			reflex = reflex,
			zip = zip,
			alive_idx = u32(len(self.alive_verts)),
			reflex_idx = NONE,
			split_line = NONE,
			split_time = math.INF_F64,
		},
	)
	append(&self.alive_verts, id)
	append(&self.alive_kin, [5]f64{pos[0], pos[1], vel[0], vel[1], t})
	self.pieces[in_p].end = id
	self.pieces[out_p].start = id
	if reflex {
		self.verts[id].reflex_idx = u32(len(self.reflex))
		append(&self.reflex, id)
		append(&self.reflex_kin, [5]f64{pos[0], pos[1], vel[0], vel[1], t})
		append(&self.reflex_best, math.INF_F64)
	}
	return id
}

@(private = "file")
engine_pos :: #force_inline proc(self: ^Engine, v: u32, t: f64) -> V2 {
	vv := &self.verts[v]
	return vv.pos + vv.vel * (t - vv.t0)
}

@(private = "file")
engine_line_of :: #force_inline proc(self: ^Engine, p: u32) -> Line {
	return self.lines[self.pieces[p].line]
}

@(private = "file")
engine_kill_vert :: proc(self: ^Engine, v, node: u32) {
	vv := &self.verts[v]
	in_p, out_p, start := vv.in_p, vv.out_p, vv.node
	left := self.pieces[in_p].line
	right := self.pieces[out_p].line
	append(&self.arcs, Arc{a = start, b = node, left = left, right = right})
	vv.alive = false
	ai := int(vv.alive_idx)
	reflex_idx := vv.reflex_idx
	vv.reflex_idx = NONE
	unordered_remove(&self.alive_verts, ai)
	unordered_remove(&self.alive_kin, ai)
	if ai < len(self.alive_verts) {
		moved := self.alive_verts[ai]
		self.verts[moved].alive_idx = u32(ai)
	}
	if reflex_idx != NONE {
		ri := int(reflex_idx)
		unordered_remove(&self.reflex, ri)
		unordered_remove(&self.reflex_kin, ri)
		unordered_remove(&self.reflex_best, ri)
		if ri < len(self.reflex) {
			moved := self.reflex[ri]
			self.verts[moved].reflex_idx = u32(ri)
		}
	}
	event_queue_remove(&self.queue, sslot(v))
}

@(private = "file")
engine_kill_piece :: proc(self: ^Engine, p: u32) {
	pc := &self.pieces[p]
	if !pc.alive {
		return
	}
	pc.alive = false
	ai := int(pc.alive_idx)
	line := pc.line
	unordered_remove(&self.alive_pieces, ai)
	unordered_remove(&self.alive_piece_nc, ai)
	if ai < len(self.alive_pieces) {
		moved := self.alive_pieces[ai]
		self.pieces[moved].alive_idx = u32(ai)
	}
	lp := &self.line_pieces[line]
	if k, found := slice.linear_search(lp[:], p); found {
		unordered_remove(lp, k)
	}
	event_queue_remove(&self.queue, eslot(p))
}

@(private = "file")
engine_node_at :: proc(self: ^Engine, p: V2, t: f64) -> u32 {
	e2 := EPS_P * EPS_P
	#reverse for nd, i in self.nodes {
		if i < self.n_input {
			break
		}
		if nd.t < t - 4.0 * EPS_T {
			break
		}
		if abs(nd.t - t) <= EPS_T && linalg.length2(nd.pos - p) <= e2 {
			return u32(i)
		}
	}
	append(&self.nodes, Node{pos = p, t = t})
	return u32(len(self.nodes) - 1)
}

// Events

// The point and time at which the offset lines of `a`, `b` and `c_` meet, when the system is
// well conditioned (no two of the lines parallel with the same orientation).
@(private = "file")
engine_three_lines :: proc(self: ^Engine, a, b, c_: u32) -> (point: V2, t: f64, ok: bool) {
	la, lb, lc := self.lines[a], self.lines[b], self.lines[c_]
	// rows: n_i . p - t = c_i ; subtract row a from rows b and c to eliminate t
	r1 := lb.n - la.n
	r2 := lc.n - la.n
	det := linalg.cross(r1, r2)
	if abs(det) < EPS_DET {
		return
	}
	k1 := lb.c - la.c
	k2 := lc.c - la.c
	x := (k1 * r2[1] - k2 * r1[1]) / det
	y := (r1[0] * k2 - r2[0] * k1) / det
	time_ := linalg.dot(la.n, [2]f64{x, y}) - la.c
	if support.is_finite(x) && support.is_finite(y) && support.is_finite(time_) {
		return {x, y}, time_, true
	}
	return
}

// Collapse point and time of piece `p`, from the three lines when possible.
@(private = "file")
engine_edge_collapse :: proc(self: ^Engine, p: u32, t_traj: f64) -> (point: V2, t: f64) {
	pc := &self.pieces[p]
	u, w := pc.start, pc.end
	la := self.pieces[self.verts[u].in_p].line
	lc := self.pieces[self.verts[w].out_p].line
	if q, t3, ok := engine_three_lines(self, la, pc.line, lc);
	   ok && t3 >= self.now - EPS_T && abs(t3 - t_traj) <= 1e-7 + 1e-3 * abs(t_traj - self.now) {
		return q, support.max_num(t3, self.now)
	}
	return (engine_pos(self, u, t_traj) + engine_pos(self, w, t_traj)) * 0.5, t_traj
}

@(private = "file")
engine_update_edge_event :: proc(self: ^Engine, p: u32) {
	pc := &self.pieces[p]
	if !pc.alive {
		return
	}
	u, w := pc.start, pc.end
	vu, vw := &self.verts[u], &self.verts[w]
	if vu.zip || vw.zip {
		event_queue_remove(&self.queue, eslot(p))
		return
	}
	d := self.lines[pc.line].d
	t := self.now
	l0 := linalg.dot(d, engine_pos(self, w, t) - engine_pos(self, u, t))
	rate := linalg.dot(d, vw.vel - vu.vel)
	if rate < 0.0 {
		t_traj := t + support.max_num(l0, 0.0) / -rate
		if support.is_finite(t_traj) {
			_, tc := engine_edge_collapse(self, p, t_traj)
			event_queue_set(&self.queue, eslot(p), tc)
			return
		}
	}
	event_queue_remove(&self.queue, eslot(p))
}

// Time at which reflex vertex `r` reaches piece `p`, if it does so before `limit`.
@(private = "file")
engine_split_time :: proc(self: ^Engine, r, p: u32, limit: f64) -> (t: f64, ok: bool) {
	pc := &self.pieces[p]
	if pc.start == r || pc.end == r {
		return
	}
	rv := &self.verts[r]
	ln := self.lines[pc.line]
	now := self.now
	pr := engine_pos(self, r, now)
	dist0 := linalg.dot(ln.n, pr) - ln.c - now
	if dist0 < -EPS_P {
		return
	}
	closing := 1.0 - linalg.dot(ln.n, rv.vel)
	if closing <= 1e-12 {
		return
	}
	t_traj := now + support.max_num(dist0, 0.0) / closing
	// the three-line time below may differ from the trajectory by this much
	slack := 1e-7 + 1e-3 * (t_traj - now)
	if math.is_nan(t_traj) || t_traj >= limit + slack {
		return
	}
	vs, ve := &self.verts[pc.start], &self.verts[pc.end]
	if vs.zip || ve.zip {
		return
	}
	// cheap test on the trajectories first
	{
		q := pr + rv.vel * (t_traj - now)
		ss := linalg.dot(ln.d, engine_pos(self, pc.start, t_traj))
		se := linalg.dot(ln.d, engine_pos(self, pc.end, t_traj))
		sq := linalg.dot(ln.d, q)
		margin := 1e-6 + slack * (1.0 + norm(rv.vel) + norm(vs.vel) + norm(ve.vel))
		if se < ss - margin || sq < ss - margin || sq > se + margin {
			return
		}
	}
	q, th := engine_split_point(self, r, pc.line, t_traj)
	if th >= limit {
		return
	}
	// a vertex created at this instant has already been reconciled with everything at its
	// position (the surgery that created it saw all of it)
	if th - now <= EPS_T && rv.t0 >= now - EPS_T && linalg.length2(q - pr) <= EPS_P * EPS_P {
		return
	}
	ss := linalg.dot(ln.d, engine_pos(self, pc.start, th))
	se := linalg.dot(ln.d, engine_pos(self, pc.end, th))
	sq := linalg.dot(ln.d, q)
	tol := 0.5 * EPS_P
	if se < ss - tol || sq < ss - tol || sq > se + tol {
		return
	}
	return th, true
}

// Point and time at which reflex vertex `r` reaches the offset line `line`.
@(private = "file")
engine_split_point :: proc(self: ^Engine, r, line: u32, t_traj: f64) -> (point: V2, t: f64) {
	rv := &self.verts[r]
	la := self.pieces[rv.in_p].line
	lb := self.pieces[rv.out_p].line
	if q, t3, ok := engine_three_lines(self, la, lb, line);
	   ok && t3 >= self.now - EPS_T && abs(t3 - t_traj) <= 1e-7 + 1e-3 * abs(t_traj - self.now) {
		return q, support.max_num(t3, self.now)
	}
	return engine_pos(self, r, t_traj), t_traj
}

@(private = "file")
engine_set_split :: proc(self: ^Engine, r: u32, time_: f64, line: u32) {
	rv := &self.verts[r]
	rv.split_time = time_
	rv.split_line = line
	if rv.reflex_idx != NONE {
		self.reflex_best[rv.reflex_idx] = time_
	}
	if line != NONE {
		event_queue_set(&self.queue, sslot(r), time_)
	} else {
		event_queue_remove(&self.queue, sslot(r))
	}
}

// Cheap necessary condition for `r` (at `pr`, moving with `vel`) to reach the line `nc`
// before `limit`: the same arithmetic as the start of `engine_split_time`.
@(private = "file")
engine_may_reach :: #force_inline proc(nc: [3]f64, pr, vel: V2, t, limit: f64) -> bool {
	dist0 := nc[0] * pr[0] + nc[1] * pr[1] - nc[2] - t
	if dist0 < -EPS_P {
		return false
	}
	closing := 1.0 - (nc[0] * vel[0] + nc[1] * vel[1])
	if closing <= 1e-12 {
		return false
	}
	th := t + support.max_num(dist0, 0.0) / closing
	return th < limit + 1e-7 + 1e-3 * (th - t)
}

// Full search for the first split event of reflex vertex `r`.
@(private = "file")
engine_rescan :: proc(self: ^Engine, r: u32) {
	best := f64(math.INF_F64)
	best_line := NONE
	t := self.now
	pr := engine_pos(self, r, t)
	vel := self.verts[r].vel
	for nc, k in self.alive_piece_nc {
		if !engine_may_reach(nc, pr, vel, t, best) {
			continue
		}
		p := self.alive_pieces[k]
		if th, ok := engine_split_time(self, r, p, best); ok {
			best = th
			best_line = self.pieces[p].line
		}
	}
	engine_set_split(self, r, best, best_line)
}

// A piece changed: does any reflex vertex now reach it earlier than its current event?
@(private = "file")
engine_recheck :: proc(self: ^Engine, p: u32) {
	line := self.pieces[p].line
	ln := self.lines[line]
	nc := [3]f64{ln.n[0], ln.n[1], ln.c}
	t := self.now
	for kin, k in self.reflex_kin {
		px, py, vx, vy, t0 := kin[0], kin[1], kin[2], kin[3], kin[4]
		limit := self.reflex_best[k]
		pr := V2{px + vx * (t - t0), py + vy * (t - t0)}
		if !engine_may_reach(nc, pr, {vx, vy}, t, limit) {
			continue
		}
		r := self.reflex[k]
		if th, ok := engine_split_time(self, r, p, limit); ok {
			engine_set_split(self, r, th, line)
		}
	}
}

// Find the live piece of `line` that contains point `q` at time `t`.
@(private = "file")
engine_find_on_line :: proc(self: ^Engine, line, r: u32, q: V2, t: f64) -> Hit {
	ln := self.lines[line]
	sq := linalg.dot(ln.d, q)
	// A piece endpoint that shares a supporting line with `r` is exactly where `r` meets the
	// line (both lie on the shared line and on `line`). Fast vertices make the numeric test
	// below unreliable for this case.
	rv := &self.verts[r]
	ra, rb := self.pieces[rv.in_p].line, self.pieces[rv.out_p].line
	for p in self.line_pieces[line] {
		pc := &self.pieces[p]
		if pc.start == r || pc.end == r {
			continue
		}
		// each endpoint, and the line of the other piece it joins
		ends := [2][2]u32 {
			{pc.start, self.pieces[self.verts[pc.start].in_p].line},
			{pc.end, self.pieces[self.verts[pc.end].out_p].line},
		}
		for end in ends {
			w, other := end[0], end[1]
			if (other == ra || other == rb) && other != line && !self.verts[w].zip {
				lo := self.lines[other]
				if abs(linalg.cross(lo.d, ln.d)) > 1e-9 && linalg.length2(engine_pos(self, w, t) - q) <= 1e-6 {
					return Hit_Vertex(w)
				}
			}
		}
	}
	best: Hit = Hit_Nothing{}
	best_perp := f64(math.INF_F64)
	for p in self.line_pieces[line] {
		pc := &self.pieces[p]
		if pc.start == r || pc.end == r {
			continue
		}
		if self.verts[pc.start].zip || self.verts[pc.end].zip {
			continue
		}
		ss := linalg.dot(ln.d, engine_pos(self, pc.start, t))
		se := linalg.dot(ln.d, engine_pos(self, pc.end, t))
		if se < ss - EPS_P || sq < ss - EPS_P || sq > se + EPS_P {
			continue
		}
		perp := abs(linalg.dot(ln.n, q) - ln.c - t)
		if perp > 4.0 * EPS_P || perp >= best_perp {
			continue
		}
		best_perp = perp
		if sq - ss <= EPS_P {
			best = Hit_Vertex(pc.start)
		} else if se - sq <= EPS_P {
			best = Hit_Vertex(pc.end)
		} else {
			best = Hit_Interior(p)
		}
	}
	return best
}

// Surgery

@(private = "file")
engine_piece_through :: proc(self: ^Engine, p: u32, q: V2, t, radius: f64) -> bool {
	pc := &self.pieces[p]
	ln := self.lines[pc.line]
	perp := abs(linalg.dot(ln.n, q) - ln.c - t)
	if perp > radius {
		return false
	}
	ss := linalg.dot(ln.d, engine_pos(self, pc.start, t))
	se := linalg.dot(ln.d, engine_pos(self, pc.end, t))
	sq := linalg.dot(ln.d, q)
	return ss < sq && sq < se
}

// Sector of the vertex that would join pass `a`'s incoming piece to pass `b`'s outgoing one.
@(private = "file")
engine_pair_sector :: proc(self: ^Engine, a, b: ^Pass) -> f64 {
	d_in := engine_line_of(self, a.in_p).d
	d_out := engine_line_of(self, b.in_p).d if b.split else engine_line_of(self, b.out_p).d
	return ccw_angle(d_out, -d_in)
}

// Collect everything at `p` at time `t` within `radius`, and work out how to reconnect it.
// Nothing is modified (apart from marks). `ok` is false when no vertex is there. Returns memory
// from the engine's allocator; free with `plan_destroy`.
@(private = "file")
engine_plan :: proc(
	self: ^Engine,
	t: f64,
	p: V2,
	forced: []u32,
	forced_piece: u32,
	radius: f64,
) -> (
	plan: Plan,
	ok: bool,
) {
	self.stamp += 1
	st := self.stamp
	e2 := radius * radius
	// 1. vertices at p
	vs := make([dynamic]u32, self.allocator)
	for v in forced {
		vv := &self.verts[v]
		if vv.alive && vv.mark != st {
			vv.mark = st
			append(&vs, v)
		}
	}
	for kin, k in self.alive_kin {
		px, py, vx, vy, t0 := kin[0], kin[1], kin[2], kin[3], kin[4]
		q := V2{px + vx * (t - t0), py + vy * (t - t0)}
		if linalg.length2(q - p) > e2 {
			continue
		}
		v := self.alive_verts[k]
		if self.verts[v].mark != st {
			self.verts[v].mark = st
			append(&vs, v)
		}
	}
	// 2. pieces passing through p
	es := make([dynamic]u32, self.allocator)
	if forced_piece != NONE {
		pc := &self.pieces[forced_piece]
		if pc.alive && self.verts[pc.start].mark != st && self.verts[pc.end].mark != st {
			pc.mark = st
			append(&es, forced_piece)
		}
	}
	for nc, k in self.alive_piece_nc {
		if abs(nc[0] * p[0] + nc[1] * p[1] - nc[2] - t) > radius {
			continue
		}
		pid := self.alive_pieces[k]
		pc := &self.pieces[pid]
		if pc.mark == st || self.verts[pc.start].mark == st || self.verts[pc.end].mark == st {
			continue
		}
		if self.verts[pc.start].zip || self.verts[pc.end].zip {
			continue
		}
		if engine_piece_through(self, pid, p, t, radius) {
			pc.mark = st
			append(&es, pid)
		}
	}
	if len(vs) == 0 {
		delete(vs)
		delete(es)
		return
	}

	// 3. passes through p
	passes := make([dynamic]Pass, self.allocator)
	dead_verts := make([dynamic]u32, self.allocator)
	dead_pieces := make([dynamic]u32, self.allocator)
	whole_cycles := false
	consistent := true
	for v in vs {
		if self.verts[v].visit == st {
			continue
		}
		// walk back to the start of the chain
		s := v
		whole := false
		for {
			pv := self.pieces[self.verts[s].in_p].start
			if self.verts[pv].mark != st {
				break
			}
			if pv == v {
				whole = true
				break
			}
			s = pv
		}
		if whole {
			whole_cycles = true
			c := v
			for {
				self.verts[c].visit = st
				append(&dead_verts, c)
				op := self.verts[c].out_p
				append(&dead_pieces, op)
				c = self.pieces[op].end
				if c == v {
					break
				}
			}
			continue
		}
		in_p := self.verts[s].in_p
		c := s
		tsum := 0.0
		single := true
		for {
			cv := &self.verts[c]
			cv.visit = st
			tsum += PI - cv.sigma
			append(&dead_verts, c)
			op := cv.out_p
			nx := self.pieces[op].end
			if self.verts[nx].mark != st {
				break
			}
			append(&dead_pieces, op)
			single = false
			c = nx
		}
		out_p := self.verts[c].out_p
		sigma := PI - tsum
		// The chain plus the one vertex at the far end of both its pieces is the whole cycle:
		// a polygon whose lines all meet here, so it vanishes here, wherever rounding put that
		// vertex (a sliver tip can be off by a lot). Exception: two exactly anti-parallel
		// pieces lying on top of each other, a zero-width strip that is zipped instead.
		a0 := self.pieces[in_p].start
		if a0 == self.pieces[out_p].end && abs(sigma) > EPS_ANG {
			av := &self.verts[a0]
			av.mark = st
			av.visit = st
			append(&dead_verts, a0)
			append(&dead_pieces, in_p)
			append(&dead_pieces, out_p)
			whole_cycles = true
			continue
		}
		// a chain that turns by more than half a turn cannot collapse on its own: something
		// nearby is missing from the event
		if !(-EPS_ANG <= sigma && sigma <= TAU + EPS_ANG) {
			consistent = false
		}
		append(
			&passes,
			Pass {
				in_p = in_p,
				out_p = out_p,
				sigma = support.clamp_nan(sigma, 0.0, TAU),
				single = single,
				split = false,
			},
		)
	}
	for e in es {
		append(&passes, Pass{in_p = e, out_p = NONE, sigma = PI, split = true})
	}

	// 4. pair the rays: every In ray is joined to the Out ray just before it (clockwise)
	pairs := make([dynamic]Plan_Pair, self.allocator)
	if len(passes) != 0 {
		rays := make([dynamic]Ray, 0, 2 * len(passes), self.allocator)
		defer delete(rays)
		for &ps, k in passes {
			din := engine_line_of(self, ps.in_p).d
			dout := din if ps.split else engine_line_of(self, ps.out_p).d
			append(&rays, Ray{ang = angle(-din), is_in = true, pass = k})
			append(&rays, Ray{ang = angle(dout), pass = k})
		}
		slice.sort_by_cmp(rays[:], ray_cmp_ang)
		// start right after the widest angular gap, so that no group of tied rays wraps around
		nr := len(rays)
		best := 0
		best_gap := -1.0
		for r, i in rays {
			next := rays[i + 1].ang if i + 1 < nr else rays[0].ang + TAU
			if next - r.ang > best_gap {
				best_gap = next - r.ang
				best = (i + 1) % nr
			}
		}
		slice.rotate_left(rays[:], best)
		// groups of (numerically) tied rays: Out rays first, so a zero-width sector is interior
		cl := 0
		for i in 0 ..< nr {
			if i > 0 {
				d := rays[i].ang - rays[i - 1].ang
				if d < 0.0 {
					d += TAU
				}
				if d >= EPS_ANG {
					cl += 1
				}
			}
			rays[i].cluster = cl
		}
		slice.sort_by_cmp(rays[:], ray_cmp_cluster)
		for r, first_out in rays {
			if !r.is_in {
				slice.rotate_left(rays[:], first_out)
				break
			}
		}
		stack := make([dynamic]int, self.allocator)
		defer delete(stack)
		lone_in := make([dynamic]int, self.allocator)
		defer delete(lone_in)
		for r, i in rays {
			if r.is_in {
				if o, has_out := pop_safe(&stack); has_out {
					append(&pairs, Plan_Pair{r.pass, rays[o].pass, rays[o].cluster == r.cluster})
				} else {
					append(&lone_in, i)
				}
			} else {
				append(&stack, i)
			}
		}
		if len(lone_in) != 0 {
			consistent = false
		}
		// Events are collisions. If the rays say every pass just separates (nothing would
		// change), the passes overlap by a rounding error: pair them as colliding instead,
		// ordered by the middle of their exterior gaps.
		if !whole_cycles && len(passes) >= 2 && all_single(pairs[:], passes[:]) {
			order := make([dynamic]Order, 0, len(passes), self.allocator)
			defer delete(order)
			for &ps, k in passes {
				alpha := angle(-engine_line_of(self, ps.in_p).d)
				mid := alpha + 0.5 * (TAU - ps.sigma)
				if mid >= TAU {
					mid -= TAU
				}
				append(&order, Order{mid, k})
			}
			slice.sort_by_cmp(
				order[:],
				proc(a, b: Order) -> slice.Ordering {return support.total_cmp(a.middle, b.middle)},
			)
			m := len(order)
			clear(&pairs)
			for k in 0 ..< m {
				append(&pairs, Plan_Pair{order[(k + 1) % m].pass, order[k].pass, false})
			}
		}
		// In a collision every ray lies inside the other passes' sectors, so the sector of a
		// new vertex joining two different passes fits inside both of them.
		for pair in pairs {
			ia, ob, tied := pair.in_pass, pair.out_pass, pair.tied
			if ia != ob &&
			   !tied &&
			   engine_pair_sector(self, &passes[ia], &passes[ob]) >
				   support.min_num(passes[ia].sigma, passes[ob].sigma) + 1e-9 {
				consistent = false
			}
		}
		// inconsistent configurations: pair whatever is left in order
		for k in 0 ..< min(len(lone_in), len(stack)) {
			append(&pairs, Plan_Pair{rays[lone_in[k]].pass, rays[stack[k]].pass, false})
		}
	}
	return Plan {
			st = st,
			vs = vs,
			es = es,
			passes = passes,
			pairs = pairs,
			dead_verts = dead_verts,
			dead_pieces = dead_pieces,
			whole_cycles = whole_cycles,
			consistent = consistent,
		},
		true
}

// Resolve everything that happens at point `p` at time `t`. Returns false if nothing changed.
//
// When the reconnection comes out inconsistent (a chain turning by more than half a turn, or
// unmatched rays), a participant was missed because rounding put it slightly too far away;
// the collection radius is then widened tenfold, up to `EPS_P_MAX`.
@(private = "file")
engine_surgery :: proc(self: ^Engine, t: f64, p: V2, forced: []u32, forced_piece: u32) -> bool {
	radius := EPS_P
	plan: Plan
	defer plan_destroy(&plan)
	has_prev := false
	for {
		next := engine_plan(self, t, p, forced, forced_piece, radius) or_return
		// widening until nothing changes does not resolve an inconsistency: keep the last plan
		// that does something (its inverted slivers are closed below)
		if has_prev && plan_is_noop(&next) {
			plan_destroy(&next)
			break
		}
		plan_destroy(&plan)
		plan = next
		if plan.consistent || radius >= EPS_P_MAX {
			break
		}
		radius *= 10.0
		has_prev = true
	}
	if plan_is_noop(&plan) {
		return false
	}
	node := self.node_override if self.node_override != NONE else engine_node_at(self, p, t)

	// 5. apply: split pieces, remove what collapsed, create the new vertices
	for &ps in plan.passes {
		if ps.split {
			e := ps.in_p
			w := self.pieces[e].end
			line := self.pieces[e].line
			e2p := engine_add_piece(self, line, NONE, w)
			self.verts[w].in_p = e2p
			ps.out_p = e2p
		}
	}
	for v in plan.dead_verts {
		engine_kill_vert(self, v, node)
	}
	for pc in plan.dead_pieces {
		engine_kill_piece(self, pc)
	}
	clear(&self.new_verts)
	clear(&self.modified)
	for pair in plan.pairs {
		ia, ob, tied := pair.in_pass, pair.out_pass, pair.tied
		a := &plan.passes[ia]
		b := &plan.passes[ob]
		in_p, out_p := a.in_p, b.out_p
		d_in := engine_line_of(self, in_p).d
		d_out := engine_line_of(self, out_p).d
		geo := ccw_angle(d_out, -d_in)
		sigma: f64
		if tied {
			sigma = geo if geo < PI else 0.0
		} else if ia != ob && geo > support.min_num(a.sigma, b.sigma) + 1e-9 && TAU - geo < SLIVER {
			// an inverted sliver: the two pieces already overlap by a hair (an event next to
			// this one was resolved a rounding error late); close it like a zero-width sector
			sigma = 0.0
		} else if ia == ob {
			sigma = geo
			for cand in ([2]f64{geo - TAU, geo + TAU}) {
				if abs(cand - a.sigma) < abs(sigma - a.sigma) {
					sigma = cand
				}
			}
		} else {
			sigma = geo
		}
		nv := engine_push_vert(self, p, t, in_p, out_p, node, sigma, true)
		append(&self.new_verts, nv)
		for pc in ([2]u32{in_p, out_p}) {
			if self.pieces[pc].modified != plan.st {
				self.pieces[pc].modified = plan.st
				append(&self.modified, pc)
			}
		}
	}
	// 6. new events (nothing below changes `new_verts` or `modified`)
	for nv in self.new_verts {
		if self.verts[nv].zip {
			append(&self.zips, nv)
		}
	}
	for pc in self.modified {
		engine_update_edge_event(self, pc)
	}
	for nv in self.new_verts {
		if self.verts[nv].reflex {
			engine_rescan(self, nv)
		}
	}
	for pc in self.modified {
		engine_recheck(self, pc)
	}
	return true
}

// Slide a zero-width vertex along its overlapping pieces to the end of the shorter one.
@(private = "file")
engine_zip :: proc(self: ^Engine, z: u32, t: f64) {
	zv := &self.verts[z]
	zin, zout, p := zv.in_p, zv.out_p, zv.pos
	a0 := self.pieces[zin].start
	b1 := self.pieces[zout].end
	u := engine_line_of(self, zout).d
	pa := engine_pos(self, a0, t)
	pb := engine_pos(self, b1, t)
	la := linalg.dot(u, pa - p)
	lb := linalg.dot(u, pb - p)
	q: V2
	forced: [3]u32
	if a0 == b1 {
		// A two-vertex cycle. If the other vertex is zero-width too, the two pieces lie on top
		// of each other and the cycle is a segment: close it at the far end. Otherwise both
		// vertices sit where the same two lines cross, which is here; the other one is a
		// sliver tip whose extrapolated position is not trustworthy.
		q = pa if self.verts[a0].zip else p
		forced = {z, a0, NONE}
	} else if abs(la - lb) <= EPS_P {
		q = (pa + pb) * 0.5
		forced = {z, a0, b1}
	} else if la > lb {
		q = pb
		forced = {z, b1, NONE}
	} else {
		q = pa
		forced = {z, a0, NONE}
	}
	zv.pos = q
	zv.t0 = t
	zv.vel = {}
	self.alive_kin[zv.alive_idx] = {q[0], q[1], 0.0, 0.0, t}
	n := 2 if forced[2] == NONE else 3
	engine_surgery(self, t, q, forced[:n], NONE)
}

@(private = "file")
engine_drain_zips :: proc(self: ^Engine) {
	for z in pop_safe(&self.zips) {
		if self.verts[z].alive {
			engine_zip(self, z, self.now)
		}
	}
}

// Run the propagation. `touch_groups` lists input vertices at the same position
// (rings touching at a vertex); they are reconnected at time 0, at the node of
// the group's first vertex.
//
// Takes ownership of `self` on every path. Returns memory from the engine's
// allocator; free with `output_destroy`. Nothing is returned with an error.
//
// The budget counts events only. A very few polygons with holes a rounding
// error apart never end: a chain walk of `engine_plan` circles without meeting
// its end, or every zip makes another one.
@(private)
engine_run :: proc(self: Engine, touch_groups: [][dynamic]int) -> (output: Output, err: Engine_Error) {
	self := self
	defer engine_destroy(&self)
	ids := make([dynamic]u32, self.allocator)
	defer delete(ids)
	for g in touch_groups {
		clear(&ids)
		for v in g {
			append(&ids, u32(v))
		}
		canon := ids[0]
		p := self.verts[canon].pos
		self.node_override = canon
		engine_surgery(&self, 0.0, p, ids[:], NONE)
		self.node_override = NONE
	}
	// initial events
	for p in self.alive_pieces {
		engine_update_edge_event(&self, p)
	}
	for r in self.reflex {
		engine_rescan(&self, r)
	}
	for v in self.alive_verts {
		if self.verts[v].zip {
			append(&self.zips, v)
		}
	}
	engine_drain_zips(&self)
	budget := 200 * u64(self.n_input) + 10_000
	iters: u64
	for {
		event_time, slot := event_queue_pop(&self.queue) or_break
		iters += 1
		if iters > budget {
			return {}, .Runaway
		}
		t := support.max_num(event_time, self.now)
		self.now = t
		if slot & 1 == 0 {
			p := slot >> 1
			u, w := self.pieces[p].start, self.pieces[p].end
			q, _ := engine_edge_collapse(&self, p, t)
			engine_surgery(&self, t, q, {u, w}, NONE)
		} else {
			r := slot >> 1
			line := self.verts[r].split_line
			self.verts[r].split_time = math.INF_F64
			ri := self.verts[r].reflex_idx
			if ri != NONE {
				self.reflex_best[ri] = math.INF_F64
			}
			q, _ := engine_split_point(&self, r, line, t)
			changed := false
			switch hit in engine_find_on_line(&self, line, r, q, t) {
			case Hit_Interior:
				changed = engine_surgery(&self, t, q, {r}, u32(hit))
			case Hit_Vertex:
				changed = engine_surgery(&self, t, q, {r, u32(hit)}, NONE)
			case Hit_Nothing:
			}
			if !changed && self.verts[r].alive {
				engine_rescan(&self, r)
			}
		}
		engine_drain_zips(&self)
	}
	if len(self.alive_verts) != 0 {
		return {}, .Unfinished
	}
	output = {self.nodes, self.arcs}
	self.nodes, self.arcs = {}, {}
	return output, .None
}
