package mln_third_party_geo_straight_skeleton

// Indexed binary min-heap: one entry per slot, so the queue never holds more entries than there
// are live wavefront vertices and edges (memory stays linear in the input size).

@(private)
Event_Queue :: struct {
	heap: [dynamic]Event_Queue_Heap, // Owned.
	// slot -> position in `heap` plus one (0 = not queued)
	pos:  [dynamic]u32, // Owned.
}

// An event's time and its slot.
@(private)
Event_Queue_Heap :: struct {
	time: f64,
	slot: u32,
}

// Order by time, then even slots before odd ones, then by slot.
@(private = "file")
less :: #force_inline proc(a, b: Event_Queue_Heap) -> bool {
	return(
		a.time < b.time ||
		(a.time == b.time && ((a.slot & 1) < (b.slot & 1) || ((a.slot & 1) == (b.slot & 1) && a.slot < b.slot))) \
	)
}

// Returns memory from `allocator`; free with `event_queue_destroy`.
@(private)
event_queue_make :: proc(allocator := context.allocator) -> Event_Queue {
	return {heap = make([dynamic]Event_Queue_Heap, allocator), pos = make([dynamic]u32, allocator)}
}

@(private)
event_queue_destroy :: proc(self: ^Event_Queue) {
	delete(self.heap)
	delete(self.pos)
	self^ = {}
}

// Insert `slot` with `time_`, or move it to `time_` if it is already queued.
@(private)
event_queue_set :: proc(self: ^Event_Queue, slot: u32, time_: f64) {
	s := int(slot)
	if s >= len(self.pos) {
		resize(&self.pos, s + 1)
	}
	p := self.pos[s]
	if p == 0 {
		append(&self.heap, Event_Queue_Heap{time_, slot})
		self.pos[s] = u32(len(self.heap))
		event_queue_up(self, len(self.heap) - 1)
		return
	}
	i := int(p) - 1
	old := self.heap[i].time
	self.heap[i].time = time_
	if time_ < old {
		event_queue_up(self, i)
	} else {
		event_queue_down(self, i)
	}
}

@(private)
event_queue_remove :: proc(self: ^Event_Queue, slot: u32) {
	s := int(slot)
	if s >= len(self.pos) || self.pos[s] == 0 {
		return
	}
	i := int(self.pos[s]) - 1
	self.pos[s] = 0
	// never empty: a queued slot has an entry
	last, ok := pop_safe(&self.heap)
	if !ok {
		return
	}
	if i < len(self.heap) {
		self.heap[i] = last
		self.pos[last.slot] = u32(i) + 1
		event_queue_up(self, i)
		j := int(self.pos[last.slot]) - 1
		event_queue_down(self, j)
	}
}

@(private)
event_queue_pop :: proc(self: ^Event_Queue) -> (time_: f64, slot: u32, ok: bool) {
	if len(self.heap) == 0 {
		return
	}
	top := self.heap[0]
	event_queue_remove(self, top.slot)
	return top.time, top.slot, true
}

@(private = "file")
event_queue_up :: proc(self: ^Event_Queue, i: int) {
	i := i
	for i > 0 {
		p := (i - 1) / 2
		if !less(self.heap[i], self.heap[p]) {
			break
		}
		event_queue_swap(self, i, p)
		i = p
	}
}

@(private = "file")
event_queue_down :: proc(self: ^Event_Queue, i: int) {
	i := i
	n := len(self.heap)
	for {
		l := 2 * i + 1
		r := l + 1
		m := i
		if l < n && less(self.heap[l], self.heap[m]) {
			m = l
		}
		if r < n && less(self.heap[r], self.heap[m]) {
			m = r
		}
		if m == i {
			break
		}
		event_queue_swap(self, i, m)
		i = m
	}
}

@(private = "file")
event_queue_swap :: proc(self: ^Event_Queue, i, j: int) {
	self.heap[i], self.heap[j] = self.heap[j], self.heap[i]
	self.pos[self.heap[i].slot] = u32(i) + 1
	self.pos[self.heap[j].slot] = u32(j) + 1
}
