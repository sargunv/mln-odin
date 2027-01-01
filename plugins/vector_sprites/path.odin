package mln_plugins_vector_sprites

import "base:runtime"
import "core:math"
import "core:math/linalg"
import "core:strings"
import "mln:support"
import kurbo "mln:third_party/kurbo"

// The outlines of SVG's shapes, and of their strokes.

// Parses the `d` of a path up to the first error, as SVG says. What it has is from
// `allocator`.
@(private, require_results)
path_parse :: proc(data: string, allocator: runtime.Allocator) -> kurbo.Bez_Path {
	path := kurbo.bez_path_make(allocator)
	rest := data
	command: u8
	// The start of the subpath, the current point, and the last control point of a
	// curve of the kind that `smooth` names.
	start, at, control: [2]f64
	smooth: u8
	// Takes `into` as numbers.
	take :: proc(rest: ^string, into: []f64) -> bool {
		for &number in into {
			skip_comma(rest)
			number = take_number(rest) or_return
		}
		return true
	}
	// An arc's flag may touch what follows it.
	take_flag :: proc(rest: ^string) -> (flag: bool, ok: bool) {
		skip_comma(rest)
		if rest^ == "" || rest[0] != '0' && rest[0] != '1' {
			return
		}
		flag = rest[0] == '1'
		rest^ = rest[1:]
		return flag, true
	}
	for {
		skip_comma(&rest)
		if rest == "" {
			return path
		}
		first := false
		if c_ := rest[0]; c_ >= 'a' && c_ <= 'z' || c_ >= 'A' && c_ <= 'Z' {
			command = c_
			first = true
			rest = rest[1:]
		}
		relative := command >= 'a'
		kind := command - 32 if relative else command
		if len(path.elements) == 0 && kind != 'M' || !first && (kind == 'Z' || command == 0) {
			return path
		}
		base := at if relative else {}
		n: [6]f64
		next_smooth: u8
		switch kind {
		case 'M', 'L', 'T':
			if !take(&rest, n[:2]) {
				return path
			}
			to := base + {n[0], n[1]}
			switch kind {
			case 'M':
				kurbo.bez_path_move_to(&path, to)
				start = to
				command -= 1 // Other points are of lines.
			case 'L':
				kurbo.bez_path_line_to(&path, to)
			case 'T':
				control = 2 * at - control if smooth == 'Q' else at
				kurbo.bez_path_quad_to(&path, control, to)
				next_smooth = 'Q'
			}
			at = to
		case 'H', 'V':
			if !take(&rest, n[:1]) {
				return path
			}
			axis := 0 if kind == 'H' else 1
			at[axis] = base[axis] + n[0]
			kurbo.bez_path_line_to(&path, at)
		case 'C', 'S':
			c1 := 2 * at - control if smooth == 'C' else at
			points := n[:]
			if kind == 'S' {
				points = n[2:]
			}
			if !take(&rest, points) {
				return path
			}
			if kind == 'C' {
				c1 = base + {n[0], n[1]}
			}
			control = base + {n[2], n[3]}
			at = base + {n[4], n[5]}
			kurbo.bez_path_curve_to(&path, c1, control, at)
			next_smooth = 'C'
		case 'Q':
			if !take(&rest, n[:4]) {
				return path
			}
			control = base + {n[0], n[1]}
			at = base + {n[2], n[3]}
			kurbo.bez_path_quad_to(&path, control, at)
			next_smooth = 'Q'
		case 'A':
			if !take(&rest, n[:3]) {
				return path
			}
			large, large_ok := take_flag(&rest)
			sweep, sweep_ok := take_flag(&rest)
			if !large_ok || !sweep_ok || !take(&rest, n[3:5]) {
				return path
			}
			to := base + {n[3], n[4]}
			path_arc_to(&path, at, {n[0], n[1]}, n[2], large, sweep, to)
			at = to
		case 'Z':
			kurbo.bez_path_close_path(&path)
			at = start
		case:
			return path
		}
		smooth = next_smooth
		if !kurbo.path_el_is_finite(path.elements[len(path.elements) - 1]) {
			pop(&path.elements)
			return path
		}
	}
}

// Appends an elliptical arc as cubic curves, by SVG's conversion from end points to a
// center.
@(private = "file")
path_arc_to :: proc(
	path: ^kurbo.Bez_Path,
	from: [2]f64,
	radii: [2]f64,
	rotation_degrees: f64,
	large, sweep: bool,
	to: [2]f64,
) {
	r := [2]f64{abs(radii.x), abs(radii.y)}
	if from == to {
		return
	}
	if r.x == 0 || r.y == 0 {
		kurbo.bez_path_line_to(path, to)
		return
	}
	sin, cos := support.sin_cos(math.to_radians(rotation_degrees))
	half := (from - to) / 2
	p := [2]f64{cos * half.x + sin * half.y, cos * half.y - sin * half.x}
	if size := (p.x / r.x) * (p.x / r.x) + (p.y / r.y) * (p.y / r.y); size > 1 {
		r *= math.sqrt(size)
	}
	top := r.x * r.x * r.y * r.y - r.x * r.x * p.y * p.y - r.y * r.y * p.x * p.x
	bottom := r.x * r.x * p.y * p.y + r.y * r.y * p.x * p.x
	factor := math.sqrt(max(top / bottom, 0)) if bottom > 0 else 0
	if large == sweep {
		factor = -factor
	}
	c_ := [2]f64{factor * r.x * p.y / r.y, -factor * r.y * p.x / r.x}
	middle := (from + to) / 2
	center := [2]f64{cos * c_.x - sin * c_.y, sin * c_.x + cos * c_.y} + middle
	start := support.atan2((p.y - c_.y) / r.y, (p.x - c_.x) / r.x)
	end := support.atan2((-p.y - c_.y) / r.y, (-p.x - c_.x) / r.x)
	span := end - start
	if sweep && span < 0 {
		span += 2 * math.PI
	} else if !sweep && span > 0 {
		span -= 2 * math.PI
	}
	count := max(support.saturating_cast(int, support.ceil(abs(span) / (math.PI / 2) - 1e-9)), 1)
	step := span / f64(count)
	k := 4.0 / 3.0 * support.tan(step / 4)
	on :: proc(center, r: [2]f64, sin, cos: f64, unit: [2]f64) -> kurbo.Point {
		q := unit * r
		return center + {cos * q.x - sin * q.y, sin * q.x + cos * q.y}
	}
	for i in 0 ..< count {
		s0, c0 := support.sin_cos(start + step * f64(i))
		s1, c1 := support.sin_cos(start + step * f64(i + 1))
		end_point := to if i == count - 1 else on(center, r, sin, cos, {c1, s1})
		kurbo.bez_path_curve_to(
			path,
			on(center, r, sin, cos, {c0 - k * s0, s0 + k * c0}),
			on(center, r, sin, cos, {c1 + k * s1, s1 - k * c1}),
			end_point,
		)
	}
}

// Appends a rectangle with the corner radii `r`, which fit it.
@(private)
path_rect :: proc(path: ^kurbo.Bez_Path, x, y, width, height: f64, r: [2]f64) {
	if r.x <= 0 || r.y <= 0 {
		kurbo.bez_path_move_to(path, {x, y})
		kurbo.bez_path_line_to(path, {x + width, y})
		kurbo.bez_path_line_to(path, {x + width, y + height})
		kurbo.bez_path_line_to(path, {x, y + height})
		kurbo.bez_path_close_path(path)
		return
	}
	x1, y1 := x + width, y + height
	kurbo.bez_path_move_to(path, {x + r.x, y})
	kurbo.bez_path_line_to(path, {x1 - r.x, y})
	path_arc_to(path, {x1 - r.x, y}, r, 0, false, true, {x1, y + r.y})
	kurbo.bez_path_line_to(path, {x1, y1 - r.y})
	path_arc_to(path, {x1, y1 - r.y}, r, 0, false, true, {x1 - r.x, y1})
	kurbo.bez_path_line_to(path, {x + r.x, y1})
	path_arc_to(path, {x + r.x, y1}, r, 0, false, true, {x, y1 - r.y})
	kurbo.bez_path_line_to(path, {x, y + r.y})
	path_arc_to(path, {x, y + r.y}, r, 0, false, true, {x + r.x, y})
	kurbo.bez_path_close_path(path)
}

@(private)
path_ellipse :: proc(path: ^kurbo.Bez_Path, center, r: [2]f64) {
	at := center + {r.x, 0}
	kurbo.bez_path_move_to(path, at)
	for to in ([4][2]f64{{0, r.y}, {-r.x, 0}, {0, -r.y}, {r.x, 0}}) {
		path_arc_to(path, at, r, 0, false, true, center + to)
		at = center + to
	}
	kurbo.bez_path_close_path(path)
}

@(private)
Stroke_Cap :: enum {
	Butt,
	Round,
	Square,
}

@(private)
Stroke_Join :: enum {
	Miter,
	Round,
	Bevel,
}

@(private)
Stroke_Style :: struct {
	width:       f64,
	cap:         Stroke_Cap,
	join:        Stroke_Join,
	miter_limit: f64,
	// Lengths of dashes and gaps in turn, an even number of them; none for a line
	// without gaps.
	dashes:      []f64,
	dash_offset: f64,
}

// The farthest that lines may be from the curve that they stand for, in pixels.
@(private = "file")
TOLERANCE :: 0.05

// The most dashes that a path is cut into.
@(private = "file")
MAX_DASHES :: 100_000

// A point of a line, with the directions that the line has before and after it, which
// differ at a corner.
@(private = "file")
Line_Point :: struct {
	p:         [2]f64,
	from, to_: [2]f64,
}

// A subpath as points: two that follow each other differ.
@(private = "file")
Polyline :: struct {
	points: [dynamic]Line_Point,
	closed: bool,
	// Where a subpath without a length is.
	dot:    Maybe([2]f64),
}

// The outline of `path` stroked as `style` says, to fill by the nonzero rule. `scale`
// is how many pixels a unit of the path has. What it has is from `allocator`.
@(private, require_results)
path_stroke :: proc(
	path: ^kurbo.Bez_Path,
	style: ^Stroke_Style,
	scale: f64,
	allocator: runtime.Allocator,
) -> kurbo.Bez_Path {
	outline := kurbo.bez_path_make(allocator)
	scratch: runtime.Arena
	defer runtime.arena_destroy(&scratch)
	scratch_allocator := runtime.arena_allocator(&scratch)
	r := style.width / 2
	tolerance := TOLERANCE / scale
	// How far a line of a round shape of the stroke's radius may turn.
	turn := 2 * support.acos(max(1 - tolerance / max(r, tolerance), 0.5))
	dashes := 0
	for &line in path_polylines(path, tolerance, turn, scratch_allocator) {
		if dot, has_dot := line.dot.?; has_dot {
			stroke_dot(&outline, dot, {1, 0}, style.cap, r, turn)
			continue
		}
		if len(style.dashes) == 0 {
			stroke_line(&outline, line.points[:], line.closed, style, r, turn)
			continue
		}
		stroke_dashes(&outline, &line, style, r, turn, &dashes, scratch_allocator)
	}
	return outline
}

// The subpaths of `path`.
@(private = "file", require_results)
path_polylines :: proc(path: ^kurbo.Bez_Path, tolerance, turn: f64, allocator: runtime.Allocator) -> []Polyline {
	lines := make([dynamic]Polyline, allocator)
	// Appends a piece of a line, whose ends have the directions `from` and `to`.
	add :: proc(line: ^Polyline, start, end, from, to: [2]f64) {
		if n := len(line.points); n > 0 {
			line.points[n - 1].to_ = from
		} else {
			append(&line.points, Line_Point{start, from, from})
		}
		append(&line.points, Line_Point{end, to, to})
	}
	// Appends a cubic curve, as lines whose ends have the curve's own directions.
	curve :: proc(line: ^Polyline, c_: [4][2]f64, tolerance, turn: f64) {
		if c_[0] == c_[1] && c_[0] == c_[2] && c_[0] == c_[3] {
			return
		}
		// Of the steps that the curve's distance from its lines takes, and its turns.
		bend := max(linalg.length(c_[0] - 2 * c_[1] + c_[2]), linalg.length(c_[1] - 2 * c_[2] + c_[3]))
		steps := math.sqrt(6 * bend / (8 * tolerance))
		turned: f64
		previous: [2]f64
		for i in 0 ..< 3 {
			direction := linalg.normalize0(c_[i + 1] - c_[i])
			if direction == 0 {
				continue
			}
			if previous != 0 {
				turned += support.acos(clamp(linalg.dot(previous, direction), -1, 1))
			}
			previous = direction
		}
		count := clamp(support.saturating_cast(int, support.ceil(max(steps, 1.5 * turned / turn))), 1, 1024)
		direction_at :: proc(c_: [4][2]f64, t: f64) -> [2]f64 {
			s := 1 - t
			d := s * s * (c_[1] - c_[0]) + 2 * s * t * (c_[2] - c_[1]) + t * t * (c_[3] - c_[2])
			if linalg.length(d) > 1e-9 {
				return linalg.normalize0(d)
			}
			// A control point on an end, or a cusp.
			if t < 0.5 {
				return linalg.normalize0(c_[2] - c_[0] if c_[2] != c_[0] else c_[3] - c_[0])
			}
			return linalg.normalize0(c_[3] - c_[1] if c_[3] != c_[1] else c_[3] - c_[0])
		}
		at, from := c_[0], direction_at(c_, 0)
		for i in 1 ..= count {
			t := f64(i) / f64(count)
			s := 1 - t
			p := s * s * s * c_[0] + 3 * s * s * t * c_[1] + 3 * s * t * t * c_[2] + t * t * t * c_[3]
			if i == count {
				p = c_[3]
			}
			to := direction_at(c_, t)
			if p != at {
				add(line, at, p, from, to)
			}
			at, from = p, to
		}
	}
	straight :: proc(line: ^Polyline, start, end: [2]f64) {
		if start != end {
			direction := linalg.normalize0(end - start)
			add(line, start, end, direction, direction)
		}
	}
	finish :: proc(lines: ^[dynamic]Polyline, line: ^Polyline, start: [2]f64, drew: bool) {
		if len(line.points) == 0 {
			if !drew {
				return
			}
			line.dot = start
		} else if line.closed {
			// The last point is the first.
			last := pop(&line.points)
			line.points[0].from = last.from
		}
		append(lines, line^)
	}
	start, at: [2]f64
	line := Polyline {
		points = make([dynamic]Line_Point, allocator),
	}
	drew := false
	for element in path.elements {
		if drew && line.closed {
			finish(&lines, &line, start, drew)
			line = {
				points = make([dynamic]Line_Point, allocator),
			}
			drew = false
		}
		switch el in element {
		case kurbo.Move_To:
			finish(&lines, &line, start, drew)
			line = {
				points = make([dynamic]Line_Point, allocator),
			}
			drew = false
			start, at = el.p, el.p
		case kurbo.Line_To:
			straight(&line, at, el.p)
			at, drew = el.p, true
		case kurbo.Quad_To:
			c_ := el.p1
			to := el.p2
			curve(&line, {at, at + (c_ - at) * 2 / 3, to + (c_ - to) * 2 / 3, to}, tolerance, turn)
			at, drew = to, true
		case kurbo.Curve_To:
			to := el.p3
			curve(&line, {at, el.p1, el.p2, to}, tolerance, turn)
			at, drew = to, true
		case kurbo.Close_Path:
			straight(&line, at, start)
			at, drew = start, true
			line.closed = true
		}
	}
	finish(&lines, &line, start, drew)
	return lines[:]
}

@(private = "file", require_results)
normal :: proc(direction: [2]f64) -> [2]f64 {
	return {-direction.y, direction.x}
}

@(private = "file")
line_to :: proc(out: ^kurbo.Bez_Path, p: [2]f64) {
	kurbo.bez_path_line_to(out, p)
}

// Lines from the direction `a` to `b`, a turn of less than a half circle, on the circle
// of radius `r` around `p`, without its ends.
@(private = "file")
round_between :: proc(out: ^kurbo.Bez_Path, p, a, b: [2]f64, r, turn: f64) {
	angle := support.atan2(linalg.cross(a, b), linalg.dot(a, b))
	count := support.saturating_cast(int, support.ceil(abs(angle) / turn))
	for i in 1 ..< count {
		sin, cos := support.sin_cos(angle * f64(i) / f64(count))
		line_to(out, p + r * [2]f64{cos * a.x - sin * a.y, sin * a.x + cos * a.y})
	}
}

// Appends the side of a line that is on the left of its direction, without moving to
// its start: the points at the distance `r`, with the joins at its corners.
@(private = "file")
stroke_side :: proc(
	out: ^kurbo.Bez_Path,
	points: []Line_Point,
	closed, backward: bool,
	style: ^Stroke_Style,
	r, turn: f64,
) {
	n := len(points)
	for k in 0 ..< n {
		point := points[n - 1 - k if backward else k]
		from, to := point.from, point.to_
		if backward {
			from, to = -point.to_, -point.from
		}
		if !closed && k == 0 {
			from = to
		}
		if !closed && k == n - 1 {
			to = from
		}
		a, b := normal(from), normal(to)
		if k == 0 && closed {
			kurbo.bez_path_move_to(out, point.p + r * a)
		} else {
			line_to(out, point.p + r * a)
		}
		cross, dot := linalg.cross(from, to), linalg.dot(from, to)
		if abs(cross) < 1e-9 && dot > 0 {
			continue
		}
		if cross > 0 {
			// The inner side of the turn goes by the corner itself, so that short lines
			// don't leave a hole.
			line_to(out, point.p)
		} else {
			switch style.join {
			case .Round:
				if dot < 0 && abs(cross) < 1e-9 {
					round_between(out, point.p, a, from, r, turn)
					line_to(out, point.p + r * from)
					round_between(out, point.p, from, b, r, turn)
				} else {
					round_between(out, point.p, a, b, r, turn)
				}
			case .Miter:
				// One over the sine of half the angle between the lines.
				if length := math.sqrt(2 / max(1 + dot, 1e-12)); length <= style.miter_limit {
					line_to(out, point.p + r * (a + b) / (1 + dot))
				}
			case .Bevel:
			}
		}
		line_to(out, point.p + r * b)
	}
}

// Appends the cap at the end `p` of a line with the direction `direction`, from its left
// to its right side.
@(private = "file")
stroke_cap :: proc(out: ^kurbo.Bez_Path, p, direction: [2]f64, cap_: Stroke_Cap, r, turn: f64) {
	left := normal(direction)
	switch cap_ {
	case .Butt:
	case .Round:
		round_between(out, p, left, direction, r, turn)
		line_to(out, p + r * direction)
		round_between(out, p, direction, -left, r, turn)
	case .Square:
		line_to(out, p + r * (left + direction))
		line_to(out, p + r * (direction - left))
	}
}

@(private = "file")
stroke_line :: proc(out: ^kurbo.Bez_Path, points: []Line_Point, closed: bool, style: ^Stroke_Style, r, turn: f64) {
	if closed {
		stroke_side(out, points, true, false, style, r, turn)
		kurbo.bez_path_close_path(out)
		stroke_side(out, points, true, true, style, r, turn)
		kurbo.bez_path_close_path(out)
		return
	}
	first, last := points[0], points[len(points) - 1]
	kurbo.bez_path_move_to(out, first.p + r * normal(first.to_))
	stroke_side(out, points, false, false, style, r, turn)
	stroke_cap(out, last.p, last.from, style.cap, r, turn)
	stroke_side(out, points, false, true, style, r, turn)
	stroke_cap(out, first.p, -first.to_, style.cap, r, turn)
	kurbo.bez_path_close_path(out)
}

// Appends what a line without a length at `p` shows: its two caps.
@(private = "file")
stroke_dot :: proc(out: ^kurbo.Bez_Path, p, direction: [2]f64, cap_: Stroke_Cap, r, turn: f64) {
	if cap_ == .Butt {
		return
	}
	kurbo.bez_path_move_to(out, p + r * normal(direction))
	stroke_cap(out, p, direction, cap_, r, turn)
	line_to(out, p - r * normal(direction))
	stroke_cap(out, p, -direction, cap_, r, turn)
	kurbo.bez_path_close_path(out)
}

// Strokes the dashes of `line`, one after another. `count` counts those of the path.
@(private = "file")
stroke_dashes :: proc(
	out: ^kurbo.Bez_Path,
	line: ^Polyline,
	style: ^Stroke_Style,
	r, turn: f64,
	count: ^int,
	allocator: runtime.Allocator,
) {
	whole: f64
	for dash in style.dashes {
		whole += dash
	}
	offset := math.mod(style.dash_offset, whole)
	if offset < 0 {
		offset += whole
	}
	index := 0
	for offset >= style.dashes[index] && offset > 0 {
		offset -= style.dashes[index]
		index = (index + 1) % len(style.dashes)
	}
	left := style.dashes[index] - offset
	// Of a closed line that begins in a dash, the first dash, which its last one
	// continues.
	first: [dynamic]Line_Point
	has_first := false
	joins := line.closed && index % 2 == 0

	n := len(line.points)
	dash := make([dynamic]Line_Point, allocator)
	begin :: proc(dash: ^[dynamic]Line_Point, p, direction: [2]f64) {
		clear(dash)
		append(dash, Line_Point{p, direction, direction})
	}
	if index % 2 == 0 {
		begin(&dash, line.points[0].p, line.points[0].to_)
	}
	for i in 0 ..< (n if line.closed else n - 1) {
		a, b := line.points[i], line.points[(i + 1) % n]
		length := linalg.length(b.p - a.p)
		if length == 0 {
			continue
		}
		direction := (b.p - a.p) / length
		done: f64
		for {
			// A dash ends at the end of this segment, which a gap leaves to the next
			// one, and a closed line's last dash to its first.
			rest := length - done
			ends := index % 2 == 0 && !(joins && i == n - 1)
			if !(left < rest - 1e-9 || ends && left <= rest) {
				break
			}
			done += left
			p := a.p + done * direction
			count^ += 1
			if count^ > MAX_DASHES {
				return
			}
			if index % 2 == 0 {
				if len(dash) == 1 && dash[0].p == p {
					stroke_dot(out, p, direction, style.cap, r, turn)
				} else {
					append(&dash, Line_Point{p, direction, direction})
					if joins && !has_first {
						first, has_first = dash, true
						dash = make([dynamic]Line_Point, allocator)
					} else {
						stroke_line(out, dash[:], false, style, r, turn)
					}
				}
			} else {
				begin(&dash, p, direction)
			}
			index = (index + 1) % len(style.dashes)
			left = style.dashes[index]
		}
		left = max(left - (length - done), 0)
		if index % 2 == 0 && done < length {
			append(&dash, b)
		}
	}
	if index % 2 == 0 && len(dash) > 1 {
		if joins && !has_first {
			// One dash all around.
			pop(&dash)
			dash[0].from = line.points[0].from
			stroke_line(out, dash[:], true, style, r, turn)
			return
		}
		if has_first {
			dash[len(dash) - 1].to_ = first[0].to_
			append(&dash, ..first[1:])
			has_first = false
		}
		stroke_line(out, dash[:], false, style, r, turn)
	}
	if has_first {
		stroke_line(out, first[:], false, style, r, turn)
	}
}

// Parses a `transform` list; `ok` is false for one that isn't valid, which the element
// then does without.
@(private, require_results)
parse_transform :: proc(text: string, allocator: runtime.Allocator) -> (transform: kurbo.Affine, ok: bool) {
	transform = kurbo.AFFINE_IDENTITY
	rest := strings.trim_space(text)
	for rest != "" {
		open := strings.index_byte(rest, '(')
		close := strings.index_byte(rest, ')')
		if open < 0 || close < open {
			return kurbo.AFFINE_IDENTITY, false
		}
		n := parse_numbers(rest[open + 1:close], allocator)
		item := kurbo.AFFINE_IDENTITY
		valid := true
		switch strings.trim_space(rest[:open]) {
		case "matrix":
			if valid = len(n) == 6; valid {
				item = {n[0], n[1], n[2], n[3], n[4], n[5]}
			}
		case "translate":
			if valid = len(n) == 1 || len(n) == 2; valid {
				item = kurbo.affine_translate({n[0], n[1] if len(n) == 2 else 0})
			}
		case "scale":
			if valid = len(n) == 1 || len(n) == 2; valid {
				item = kurbo.affine_scale_non_uniform(n[0], n[1] if len(n) == 2 else n[0])
			}
		case "rotate":
			if valid = len(n) == 1 || len(n) == 3; valid {
				sin, cos := support.sin_cos(math.to_radians(n[0]))
				item = {cos, sin, -sin, cos, 0, 0}
				if len(n) == 3 {
					item = kurbo.affine_mul(item, kurbo.affine_translate({-n[1], -n[2]}))
					item = kurbo.affine_mul(kurbo.affine_translate({n[1], n[2]}), item)
				}
			}
		case "skewX":
			if valid = len(n) == 1; valid {
				item = {1, 0, support.tan(math.to_radians(n[0])), 1, 0, 0}
			}
		case "skewY":
			if valid = len(n) == 1; valid {
				item = {1, support.tan(math.to_radians(n[0])), 0, 1, 0, 0}
			}
		case:
			valid = false
		}
		if !valid {
			return kurbo.AFFINE_IDENTITY, false
		}
		transform = kurbo.affine_mul(transform, item)
		rest = rest[close + 1:]
		skip_comma(&rest)
	}
	for value in transform {
		if !support.is_finite(value) {
			return kurbo.AFFINE_IDENTITY, false
		}
	}
	return transform, true
}
