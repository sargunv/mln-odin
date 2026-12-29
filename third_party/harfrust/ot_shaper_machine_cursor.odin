package mln_third_party_harfrust

// A position among the glyphs `pred` includes, by which the USE syllable
// machine moves. `machine_cursor_equal` compares positions alone.
@(private)
Machine_Cursor :: struct {
	data: []Glyph_Info, // Borrowed: valid until the buffer next changes.
	pred: Machine_Cursor_Pred,
	pos:  int,
}

// Whether item `i` of `data` is one the cursor stops at.
@(private)
Machine_Cursor_Pred :: #type proc(data: []Glyph_Info, i: int) -> bool

// A cursor at the first included item, or at the end.
@(private)
machine_cursor_make :: proc(data: []Glyph_Info, pred: Machine_Cursor_Pred) -> Machine_Cursor {
	pos := len(data)
	for i in 0 ..< len(data) {
		if pred(data, i) {
			pos = i
			break
		}
	}
	return Machine_Cursor{data = data, pred = pred, pos = pos}
}

@(private = "file")
machine_cursor_advance1 :: proc(self: ^Machine_Cursor) {
	for q in self.pos + 1 ..< len(self.data) {
		if self.pred(self.data, q) {
			self.pos = q
			return
		}
	}
	self.pos = len(self.data)
}

@(private = "file")
machine_cursor_recede1 :: proc(self: ^Machine_Cursor) {
	#reverse for _, q in self.data[:self.pos] {
		if self.pred(self.data, q) {
			self.pos = q
			return
		}
	}
	self.pos = 0
}

@(private)
machine_cursor_end :: proc(self: Machine_Cursor) -> Machine_Cursor {
	return Machine_Cursor{data = self.data, pred = self.pred, pos = len(self.data)}
}

@(private)
machine_cursor_add :: proc(self: Machine_Cursor, rhs: int) -> Machine_Cursor {
	self := self
	for _ in 0 ..< rhs {
		machine_cursor_advance1(&self)
	}
	return self
}

@(private)
machine_cursor_sub :: proc(self: Machine_Cursor, rhs: int) -> Machine_Cursor {
	self := self
	for _ in 0 ..< rhs {
		machine_cursor_recede1(&self)
	}
	return self
}

@(private)
machine_cursor_add_assign :: proc(self: ^Machine_Cursor, rhs: int) {
	for _ in 0 ..< rhs {
		machine_cursor_advance1(self)
	}
}

@(private)
machine_cursor_sub_assign :: proc(self: ^Machine_Cursor, rhs: int) {
	for _ in 0 ..< rhs {
		machine_cursor_recede1(self)
	}
}

@(private)
machine_cursor_equal :: proc(self, other: Machine_Cursor) -> bool {
	return self.pos == other.pos
}
