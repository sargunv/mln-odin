package mln_builtins

import queue "core:container/queue"
import "core:math/linalg"
import mln_style "mln:style"
import "mln:support"

// Whether a label of `label_length` centered on `anchor` fits on `line`
// with the line turning by at most `max_angle` radians within any stretch
// of `window_size`. An anchor without a segment, a horizontal label, always
// passes.
@(private, require_results)
check_max_angle :: proc(
	line: []mln_style.Geometry_Coordinate,
	anchor: ^Anchor,
	label_length: f32,
	window_size: f32,
	max_angle: f32,
) -> bool {
	segment, on_segment := anchor.segment.?
	if !on_segment {
		return true
	}
	half_length := label_length / 2.0

	start, behind := vertex_behind(line, anchor.point, segment, half_length)
	if behind < half_length {
		return false
	}

	// The corners within the window behind the current one, as their
	// distances from the anchor and turns, and the sum of those turns.
	Corner :: struct {
		distance: f32,
		turn:     f32,
	}
	corners: queue.Queue(Corner)
	queue.init(&corners, 0, context.temp_allocator)
	window_turn := f32(0.0)

	distance := -behind
	previous_direction: Maybe([2]f32)
	it := segments(line[start:])
	for a, b in segments_next(&it) {
		direction := b - a
		if direction == {} {
			continue
		}
		if previous, ok := previous_direction.?; ok {
			if distance >= half_length {
				return true
			}
			turn := abs(support.atan2(linalg.cross(previous, direction), linalg.dot(previous, direction)))
			queue.push_back(&corners, Corner{distance, turn})
			window_turn += turn
			for queue.len(corners) > 0 {
				corner := queue.front(&corners)
				if !(distance - corner.distance > window_size) {
					break
				}
				window_turn -= corner.turn
				queue.pop_front(&corners)
			}
			if window_turn > max_angle {
				return false
			}
		}
		distance += linalg.length(direction)
		previous_direction = direction
	}
	return distance >= half_length
}
