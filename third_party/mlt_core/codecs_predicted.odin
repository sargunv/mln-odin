package mln_third_party_mlt_core

import "base:intrinsics"
import "core:slice"

// Predicted vertices: residuals against a guess from the decoded vertices, Rice coded with parameters per class.
//
// ```text
// [u8 header]                see `Predicted_Header`
// [varint shared vertices]   per class that holds a vertex, only when vertices are shared
// [varint copy ops length]   only with both copies and line references
// [u8 kx | ky << 4] [u8 kz]  per class that stores a residual, `kz` on triples alone
// [varint byte length]       only when vertices are shared
// [Rice bits]                least significant bit first, in vertex order
// [copy ops] [reference bits]
// ```

// A ring or line part, the only runs a guess looks back into.
@(private)
Vertex_Run_Kind :: enum u8 {
	Line,
	Ring,
}

// One ring or line part: `len` vertices from `start`.
@(private)
Vertex_Run :: struct {
	start: u32,
	len:   u32,
	kind:  Vertex_Run_Kind,
}

// The guess for the first vertex of a run.
@(private = "file")
Start_Guess :: enum u8 {
	// The previous vertex.
	Previous,
	// The first vertex of the previous run.
	Run_Start,
}

// The guess for a line vertex from the third on.
@(private = "file")
Line_Guess :: enum u8 {
	// The previous vertex.
	Previous,
	// The last edge continued, in line parts of six or more.
	Continued_From_Six,
	// The last edge continued, in line parts of three or more.
	Continued_From_Three,
}

// The shortest line part whose later vertices continue the last edge.
@(private = "file", rodata)
line_guess_min_len := [Line_Guess]int {
	.Previous             = max(int),
	.Continued_From_Six   = 6,
	.Continued_From_Three = 3,
}

// What a payload's header byte holds.
@(private)
Predicted_Header :: struct {
	start:           Start_Guess,
	line:            Line_Guess,
	// Runs of vertices are copied from earlier vertices.
	copies:          bool,
	// Line part endpoints name a vertex of an earlier line part.
	line_references: bool,
	// The bit stream pads to a byte before the first vertex of every run and of every point feature.
	run_aligned:     bool,
}

// The class of a vertex, which picks its Rice parameters and its guess.
@(private = "file")
Class :: enum u8 {
	Start,
	Point,
	Ring,
	Corner,
	Line_Second,
	Line,
}

@(private = "file")
QUAD :: 4
// The header bit that says a payload has copies.
@(private)
PREDICTED_COPIES :: u8(0x08)
@(private = "file")
LINE_REFERENCES :: u8(0x10)
@(private = "file")
RUN_ALIGNED :: u8(0x20)
@(private = "file")
RESERVED :: u8(0xC0)
// The z parameter byte flag of a class whose z residuals are all zero and have no codeword.
@(private = "file")
Z_ZERO :: u8(0x10)
@(private = "file")
Z_RESERVED :: u8(0xE0)

@(private = "file")
malformed :: #force_inline proc(reason: string) -> Mlt_Error {
	return Mlt_Error_Malformed_Predicted_Vertices(reason)
}

// The header of a payload.
@(private)
predicted_header :: proc(data: []u8) -> (header: Predicted_Header, err: Mlt_Error) {
	if len(data) == 0 {
		return {}, malformed("no header byte")
	}
	value := data[0]
	if value & RESERVED != 0 {
		return {}, malformed("reserved header bit set")
	}
	line := (value >> 1) & 0b11
	if line > u8(max(Line_Guess)) {
		return {}, malformed("unknown line guess")
	}
	return {
			start = .Previous if value & 1 == 0 else .Run_Start,
			line = Line_Guess(line),
			copies = value & PREDICTED_COPIES != 0,
			line_references = value & LINE_REFERENCES != 0,
			run_aligned = value & RUN_ALIGNED != 0,
		},
		nil
}

// Decode `vertex_count` interleaved `(x, y)` pairs (`D = 2`) or `(x, y, z)` triples (`D = 3`) over `runs`.
//
// `point_features` holds the first vertex of every point feature in order, which only a run-aligned payload reads.
//
// Returns memory from `allocator`; free with `delete`.
@(private)
predicted_decode :: proc(
	$D: int,
	data: []u8,
	runs: []Vertex_Run,
	point_features: []u32,
	vertex_count: u32,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	out: [dynamic]i32,
	err: Mlt_Error,
) where D == 2 ||
	D == 3 {
	header := predicted_header(data) or_return
	if header.run_aligned {
		return decode_with(D, true, data[1:], header, runs, point_features, vertex_count, dec, allocator)
	}
	return decode_with(D, false, data[1:], header, runs, nil, vertex_count, dec, allocator)
}

// The body of `predicted_decode` after the header byte, padding to a byte before every run and
// point feature when `ALIGNED`.
//
// Returns memory from `allocator`; free with `delete`.
@(private = "file")
decode_with :: proc(
	$D: int,
	$ALIGNED: bool,
	data: []u8,
	header: Predicted_Header,
	runs: []Vertex_Run,
	point_features: []u32,
	vertex_count: u32,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	out: [dynamic]i32,
	err: Mlt_Error,
) {
	rest := data
	n := int(vertex_count)
	lengths := class_lengths(runs, n) or_return
	shares := header.copies || header.line_references
	if shares {
		for &length in lengths {
			if length == 0 {
				continue
			}
			count: u32
			rest, count = parse_varint(u32, rest) or_return
			if int(count) > length {
				return nil, malformed("more shared vertices than vertices in a stream")
			}
			length -= int(count)
		}
	}
	ops_len: u32
	if header.copies && header.line_references {
		rest, ops_len = parse_varint(u32, rest) or_return
	}
	walk: Walk(D)
	walk, rest = walk_make(D, rest, lengths, header, shares) or_return
	ops, reference_bits: []u8
	if !header.copies {
		reference_bits = rest
	} else if !header.line_references {
		ops = rest
	} else {
		if int(ops_len) > len(rest) {
			return nil, malformed("copy ops are cut short")
		}
		ops, reference_bits = rest[:ops_len], rest[ops_len:]
	}
	copier := copier_make(ops, runs, n, dec, allocator) or_return
	defer copier_destroy(&copier)
	references: Line_References
	if header.line_references {
		references = line_references_make(reference_bits, runs, dec, allocator) or_return
	}
	defer line_references_destroy(&references)

	words, overflow := intrinsics.overflow_mul(n, D)
	maybe_or_overflow(words, !overflow) or_return
	out = decoder_alloc(i32, dec, words, allocator) or_return
	defer if err != nil {
		delete(out)
	}
	resize(&out, words)
	vertices := slice.reinterpret([][D]i32, out[:])
	features := Point_Features{point_features}
	end := 0
	for run in runs {
		if run.len == 0 {
			continue
		}
		start := int(run.start)
		if start > end {
			walk_points(&walk, ALIGNED, vertices[:start], end, &copier, &features) or_return
		}
		when ALIGNED {
			bits_align(&walk.bits) or_return
		}
		length := int(run.len)
		end = start + length
		is_line := run.kind == .Line
		// An endpoint can only refer to an earlier line part.
		line_references := &references if header.line_references && is_line && references.slots > 0 else nil
		if line_references == nil && !copier_copies_before(&copier, end) {
			walk_residuals(&walk, vertices[:end], start, start, end, run.kind)
		} else {
			walk_shared_run(&walk, vertices[:end], start, run.kind, &copier, line_references) or_return
		}
		if header.line_references && is_line {
			line_references_completed(&references, start, length)
		}
	}
	walk_points(&walk, ALIGNED, vertices, end, &copier, &features) or_return
	walk_finish(&walk) or_return
	if header.line_references {
		bit_reader_finish(&references.bits) or_return
	}
	return out, nil
}

// The vertex count of every class, which only the topology decides.
@(private = "file")
class_lengths :: proc(runs: []Vertex_Run, vertex_count: int) -> (lengths: [Class]int, err: Mlt_Error) {
	covered, end := 0, 0
	for run in runs {
		start, length := int(run.start), int(run.len)
		if start < end {
			return {}, malformed("runs overlap or are out of order")
		}
		if length == 0 {
			continue
		}
		if start + length > vertex_count {
			return {}, malformed("a run ends past the last vertex")
		}
		end = start + length
		covered += length
		lengths[.Start] += 1
		switch run.kind {
		case .Ring:
			if length == QUAD {
				lengths[.Ring] += 2
				lengths[.Corner] += 1
			} else {
				lengths[.Ring] += length - 1
			}
		case .Line:
			lengths[.Line_Second] += int(length >= 2)
			lengths[.Line] += max(length - 2, 0)
		}
	}
	lengths[.Point] = vertex_count - covered
	return lengths, nil
}

// The first vertices of the point features, taken in order while the points are decoded.
@(private = "file")
Point_Features :: struct {
	starts: []u32,
}

// Drops the starts before `at`, and takes the one at `at` if there is one.
@(private = "file")
point_features_starts_at :: proc(self: ^Point_Features, at: int) -> bool {
	for len(self.starts) != 0 && int(self.starts[0]) <= at {
		start := int(self.starts[0])
		self.starts = self.starts[1:]
		if start == at {
			return true
		}
	}
	return false
}

// The bits an index into `count` slots takes.
@(private = "file")
index_bits :: proc(count: int) -> u32 {
	if count <= 1 {
		return 0
	}
	return u32(64 - intrinsics.count_leading_zeros(u64(count - 1)))
}

// Reads bits most significant first.
@(private = "file")
Bit_Reader :: struct {
	// Borrowed: valid until the tile bytes are freed.
	data: []u8,
	at:   int,
}

@(private = "file")
bit_reader_take :: proc(self: ^Bit_Reader, count: u32) -> (value: int, err: Mlt_Error) {
	for _ in 0 ..< count {
		if self.at / 8 >= len(self.data) {
			return 0, malformed("reference bits are cut short")
		}
		value = value << 1 | int(self.data[self.at / 8] >> uint(7 - self.at % 8) & 1)
		self.at += 1
	}
	return value, nil
}

// Checks that only zero padding follows the last bit read.
@(private = "file")
bit_reader_finish :: proc(self: ^Bit_Reader) -> Mlt_Error {
	last, used := self.at / 8, uint(self.at % 8)
	padding_is_zero := last >= len(self.data) || self.data[last] & (0xFF >> used) == 0
	if (self.at + 7) / 8 != len(self.data) || !padding_is_zero {
		return malformed("bytes after the last reference bit")
	}
	return nil
}

// Reads line part endpoint references while the vertices are decoded in order.
//
// Free with `line_references_destroy`.
@(private = "file")
Line_References :: struct {
	bits:  Bit_Reader,
	// The first slot and the first vertex of every completed line part. Owned.
	parts: [dynamic][2]int,
	// The vertices of every completed line part.
	slots: int,
}

@(private = "file")
line_references_make :: proc(
	data: []u8,
	runs: []Vertex_Run,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	references: Line_References,
	err: Mlt_Error,
) {
	lines := 0
	for run in runs {
		lines += int(run.kind == .Line && run.len > 0)
	}
	parts := decoder_alloc([2]int, dec, lines, allocator) or_return
	return {bits = {data = data}, parts = parts}, nil
}

@(private = "file")
line_references_destroy :: proc(self: ^Line_References) {
	delete(self.parts)
	self^ = {}
}

// The vertex that a line part endpoint refers to, or `ok = false` when its flag is clear.
// A line part is completed.
@(private = "file")
line_references_reference :: proc(
	self: ^Line_References,
	vertices: [][$D]i32,
) -> (
	vertex: [D]i32,
	ok: bool,
	err: Mlt_Error,
) {
	if (bit_reader_take(&self.bits, 1) or_return) == 0 {
		return {}, false, nil
	}
	slot := bit_reader_take(&self.bits, index_bits(self.slots)) or_return
	if slot >= self.slots {
		return {}, false, malformed("reference index past the slots")
	}
	// The first part starts at slot 0, so one starts at or before any slot.
	part := self.parts[pairs_starting_by(self.parts[:], slot) - 1]
	return vertices[part[1] + slot - part[0]], true, nil
}

// Takes the `length` vertices of the line part at `start` into the slots.
@(private = "file")
line_references_completed :: proc(self: ^Line_References, start: int, length: int) {
	append(&self.parts, [2]int{self.slots, start})
	self.slots += length
}

// The decoder state between runs: the parameters of each class over the one bit data.
@(private = "file")
Walk :: struct($D: int) {
	bits:           Bits,
	params:         [Class]Rice_Params,
	start_guess:    Start_Guess,
	// The shortest line part whose later vertices continue the last edge.
	continued_from: int,
	// The first vertex of the latest run.
	run_start:      [D]i32,
}

// Reads the parameters of the classes with `lengths` vertices off `data`, then locates the bit data.
//
// With `delimited`, a byte length precedes the bit data, which otherwise runs to the end.
@(private = "file")
walk_make :: proc(
	$D: int,
	data: []u8,
	lengths: [Class]int,
	header: Predicted_Header,
	delimited: bool,
) -> (
	walk: Walk(D),
	rest: []u8,
	err: Mlt_Error,
) {
	rest = data
	for length, class in lengths {
		if length > 0 {
			if len(rest) < D - 1 {
				return {}, nil, malformed("rice parameters are cut short")
			}
			walk.params[class] = rice_params_make(rest[0], length)
			when D == 3 {
				rice_params_set_z(&walk.params[class], rest[1]) or_return
			}
			rest = rest[D - 1:]
		}
	}
	bits: []u8
	if delimited {
		byte_len: u32
		rest, byte_len = parse_varint(u32, rest) or_return
		if int(byte_len) > len(rest) {
			return {}, nil, malformed("rice bits are cut short")
		}
		bits, rest = rest[:byte_len], rest[byte_len:]
	} else {
		bits, rest = rest, nil
	}
	walk.bits.data = bits
	walk.start_guess = header.start
	walk.continued_from = line_guess_min_len[header.line]
	return walk, rest, nil
}

// Decodes the points from `from` to the end of `vertices`, padding to a byte before each point feature when `ALIGNED`.
@(private = "file")
walk_points :: proc(
	self: ^Walk($D),
	$ALIGNED: bool,
	vertices: [][D]i32,
	from: int,
	copier: ^Copier,
	features: ^Point_Features,
) -> Mlt_Error {
	when !ALIGNED {
		return walk_point_stretch(self, vertices, from, copier)
	} else {
		at := from
		for at < len(vertices) {
			if point_features_starts_at(features, at) {
				bits_align(&self.bits) or_return
			}
			next := len(vertices)
			if len(features.starts) != 0 {
				next = min(int(features.starts[0]), next)
			}
			walk_point_stretch(self, vertices[:next], at, copier) or_return
			at = next
		}
		return nil
	}
}

// Decodes the points from `from` to the end of `vertices`, from copies or residuals.
@(private = "file")
walk_point_stretch :: proc(self: ^Walk($D), vertices: [][D]i32, from: int, copier: ^Copier) -> Mlt_Error {
	i := from
	for i < len(vertices) {
		if shared := copier_copies(copier, i, vertices) or_return; shared > 0 {
			i += shared
			continue
		}
		stop := min(copier.next, len(vertices))
		rice_fill(D, false, &self.bits, &self.params[.Point], vertices[i:stop], [D]i32{}, previous(vertices, i))
		i = stop
	}
	return nil
}

// Decodes the run from `start` to the end of `vertices`, where copies or line `references`, when
// not nil, may share vertices.
@(private = "file")
walk_shared_run :: proc(
	self: ^Walk($D),
	vertices: [][D]i32,
	start: int,
	kind: Vertex_Run_Kind,
	copier: ^Copier,
	references: ^Line_References,
) -> Mlt_Error {
	end := len(vertices)
	last := end - 1
	i := start
	for i < end {
		if shared := copier_copies(copier, i, vertices) or_return; shared > 0 {
			i += shared
			continue
		}
		if references != nil && (i == start || i == last) {
			if vertex, ok := line_references_reference(references, vertices) or_return; ok {
				vertices[i] = vertex
				i += 1
				continue
			}
		}
		stop := min(copier.next, end)
		if references != nil && i < last {
			stop = min(stop, last)
		}
		walk_residuals(self, vertices, start, i, stop, kind)
		i = stop
	}
	self.run_start = vertices[start]
	return nil
}

// Decodes the vertices `from ..< to` of the run from `start` to the end of `vertices` from their residuals.
@(private = "file")
walk_residuals :: proc(self: ^Walk($D), vertices: [][D]i32, start, from, to: int, kind: Vertex_Run_Kind) {
	length := len(vertices) - start
	k := from - start
	bits := &self.bits
	if k == 0 {
		guess: [D]i32
		switch self.start_guess {
		case .Previous:
			guess = previous(vertices, start)
		case .Run_Start:
			guess = self.run_start
		}
		self.run_start = guess + rice_residual(D, bits, &self.params[.Start])
		vertices[start] = self.run_start
		k = 1
	}
	run := vertices[start:to]
	if k >= len(run) {
		return
	}
	switch kind {
	case .Ring:
		ring := &self.params[.Ring]
		if length != QUAD {
			rice_fill(D, false, bits, ring, run[k:], [D]i32{}, run[k - 1])
			return
		}
		for ; k < len(run); k += 1 {
			if k == 3 {
				run[3] = run[0] + run[2] - run[1] + rice_residual(D, bits, &self.params[.Corner])
			} else {
				run[k] = run[k - 1] + rice_residual(D, bits, ring)
			}
		}
	case .Line:
		if k == 1 {
			run[1] = run[0] + rice_residual(D, bits, &self.params[.Line_Second])
			k = 2
		}
		if k >= len(run) {
			return
		}
		line := &self.params[.Line]
		if length >= self.continued_from {
			rice_fill(D, true, bits, line, run[k:], run[k - 2], run[k - 1])
		} else {
			rice_fill(D, false, bits, line, run[k:], [D]i32{}, run[k - 1])
		}
	}
}

// Checks that the vertices took every residual of every class and only padding is left.
@(private = "file")
walk_finish :: proc(self: ^Walk($D)) -> Mlt_Error {
	for &p in self.params {
		if p.bad != .None {
			return malformed(rice_failure_reasons[p.bad])
		}
		if p.remaining > 0 {
			return malformed(rice_failure_reasons[.Disagree])
		}
	}
	return bits_finish(&self.bits)
}

// The vertex before `i`, or the origin for the first.
@(private = "file")
previous :: #force_inline proc(vertices: [][$D]i32, i: int) -> [D]i32 {
	return vertices[i - 1] if i > 0 else {}
}

// The Rice bit data, read least significant bit first through a 64 bit buffer.
@(private = "file")
Bits :: struct {
	// Borrowed: valid until the tile bytes are freed.
	data:   []u8,
	// The next byte of `data` to buffer.
	at:     int,
	buf:    u64,
	// The bits of `buf` that hold data.
	filled: u32,
}

@(private = "file")
bits_refill :: #force_inline proc(self: ^Bits) {
	if len(self.data) - self.at >= 8 {
		self.buf |= u64(intrinsics.unaligned_load((^u64le)(raw_data(self.data[self.at:])))) << self.filled
		self.at += int((63 - self.filled) / 8)
		self.filled |= 0x38
		return
	}
	for self.filled <= 56 && self.at < len(self.data) {
		self.buf |= u64(self.data[self.at]) << self.filled
		self.filled += 8
		self.at += 1
	}
}

// Skips the zero bits up to the next byte boundary.
@(private = "file")
bits_align :: proc(self: ^Bits) -> Mlt_Error {
	padding := self.filled % 8
	if self.buf & (1 << padding - 1) != 0 {
		return malformed("rice padding bit is set")
	}
	self.buf >>= padding
	self.filled -= padding
	return nil
}

// Checks that only zero padding follows the last codeword.
@(private = "file")
bits_finish :: proc(self: ^Bits) -> Mlt_Error {
	if self.at != len(self.data) || self.filled >= 8 {
		return malformed("bytes after the last rice value")
	}
	if self.buf != 0 {
		return malformed("rice padding bit is set")
	}
	return nil
}

@(private = "file")
Rice_Failure :: enum u8 {
	None,
	Cut_Short,
	Wide_Escape,
	Past_U32,
	Disagree,
}

@(private = "file", rodata)
rice_failure_reasons := [Rice_Failure]string {
	.None        = "",
	.Cut_Short   = "rice bits are cut short",
	.Wide_Escape = "rice escape wider than 32 bits",
	.Past_U32    = "rice value exceeds 32 bits",
	.Disagree    = "shared vertices disagree with the stream lengths",
}

// The unary quotient from which a Rice value escapes.
@(private = "file")
RICE_ESCAPE_Q :: 16

// Bits an escaped value takes at most, the largest read between two refills.
@(private = "file")
RICE_MAX_BITS :: RICE_ESCAPE_Q + 6 + 32

// The parameters of one class and the vertices it has left.
@(private = "file")
Rice_Params :: struct {
	// The parameter of each axis.
	ks:         [2]u32,
	// The low `k` bits of each axis.
	masks:      [2]u32,
	// The bits a pair takes at most without an escape.
	pair_bits:  u32,
	// The bits of a pair that do not depend on its quotients: both terminators and both remainders.
	fixed_bits: u32,
	kz:         u32,
	z_mask:     u32,
	// The bits a z takes at most without an escape.
	z_bits:     u32,
	// Every z residual is zero and has no codeword.
	z_zero:     bool,
	// The first malformed condition met.
	bad:        Rice_Failure,
	// The vertices left to read.
	remaining:  int,
}

// The parameters an `(x, y)` byte holds, for a class of `vertices`.
@(private = "file")
rice_params_make :: proc(value: u8, vertices: int) -> Rice_Params {
	kx, ky := u32(value & 0x0F), u32(value >> 4)
	return {
		ks = {kx, ky},
		masks = {1 << kx - 1, 1 << ky - 1},
		fixed_bits = 2 + kx + ky,
		pair_bits = 2 * RICE_ESCAPE_Q + kx + ky,
		remaining = vertices,
	}
}

// Takes the parameter of `z` from its byte.
@(private = "file")
rice_params_set_z :: proc(self: ^Rice_Params, value: u8) -> Mlt_Error {
	if value & Z_RESERVED != 0 {
		return malformed("reserved z parameter bit set")
	}
	kz := u32(value & 0x0F)
	self.z_zero = value & Z_ZERO != 0
	if self.z_zero && kz != 0 {
		return malformed("z parameter with the zero flag has a nonzero k")
	}
	self.kz = kz
	self.z_mask = 1 << kz - 1
	self.z_bits = RICE_ESCAPE_Q + kz
	return nil
}

// Records the first malformed condition, which `walk_finish` reports.
@(private = "file", cold)
rice_fail :: #force_no_inline proc(p: ^Rice_Params, failure: Rice_Failure) {
	if p.bad == .None {
		p.bad = failure
	}
}

// The value of the next residual, with parameter `k`.
@(private = "file")
rice_value :: proc(b: ^Bits, k: u32) -> (value: u32, failure: Rice_Failure) {
	if b.filled < RICE_MAX_BITS {
		bits_refill(b)
	}
	zeros := u32(intrinsics.count_trailing_zeros(b.buf))
	if zeros < RICE_ESCAPE_Q {
		used := zeros + 1 + k
		if used > b.filled {
			return 0, .Cut_Short
		}
		low := u32(b.buf >> (zeros + 1)) & (1 << k - 1)
		b.buf >>= used
		b.filled -= used
		return zeros << k | low, .None
	}
	if b.filled < RICE_ESCAPE_Q + 6 {
		return 0, .Cut_Short
	}
	n := u32(b.buf >> RICE_ESCAPE_Q) & 0x3F
	if n > 32 {
		return 0, .Wide_Escape
	}
	used := RICE_ESCAPE_Q + 6 + n
	if used > b.filled {
		return 0, .Cut_Short
	}
	e := b.buf >> (RICE_ESCAPE_Q + 6) & (1 << n - 1)
	wide := u64(RICE_ESCAPE_Q) << k + e
	if wide > u64(max(u32)) {
		return 0, .Past_U32
	}
	b.buf >>= used
	b.filled -= used
	return u32(wide), .None
}

// The residual of the next vertex of the class of `p`.
@(private = "file")
rice_residual :: proc($D: int, bits_: ^Bits, p: ^Rice_Params) -> [D]i32 {
	out: [1][D]i32
	rice_fill(D, false, bits_, p, out[:], [D]i32{}, [D]i32{})
	return out[0]
}

// Sets each vertex of `out` to its guess plus the next residual of the class of `p`. The guess is
// the vertex before, or with `CONTINUED` the last edge continued. `a` and `b` are the two vertices
// before `out`, of which `a` matters only with `CONTINUED`.
//
// A malformed stream leaves some of `out` unset, for `walk_finish` to report.
@(private = "file")
rice_fill :: #force_inline proc(
	$D: int,
	$CONTINUED: bool,
	bits_: ^Bits,
	p: ^Rice_Params,
	out: [][D]i32,
	a, b: [D]i32,
) {
	when D == 3 {
		if !p.z_zero {
			rice_fill_with(D, CONTINUED, true, bits_, p, out, a, b)
			return
		}
	}
	rice_fill_with(D, CONTINUED, false, bits_, p, out, a, b)
}

// The body of `rice_fill`, with a z codeword per vertex when `Z`. The bit buffer and the
// parameters are locals, which keeps them in registers.
@(private = "file")
rice_fill_with :: proc(
	$D: int,
	$CONTINUED: bool,
	$Z: bool,
	bits_: ^Bits,
	params: ^Rice_Params,
	out: [][D]i32,
	a, b: [D]i32,
) {
	if len(out) > params.remaining {
		rice_fail(params, .Disagree)
		return
	}
	params.remaining -= len(out)
	p := params^
	local := bits_^
	b := b
	when CONTINUED {
		a := a
	}
	for &v in out {
		if local.filled < p.pair_bits {
			bits_refill(&local)
		}
		r: [D]i32
		pair, fast := [2]i32{}, false
		if local.filled >= p.pair_bits {
			pair, fast = fast_pair(&p, &local)
		}
		if fast {
			r[0], r[1] = pair[0], pair[1]
			when Z {
				if local.filled < p.z_bits {
					bits_refill(&local)
				}
				z, z_fast := i32(0), false
				if local.filled >= p.z_bits {
					z, z_fast = fast_z(&p, &local)
				}
				r[2] = z if z_fast else z_exact(&local, params)
			}
		} else {
			r = vertex_exact(D, Z, &local, params)
		}
		when CONTINUED {
			v = b * 2 - a + r
			a = b
		} else {
			v = b + r
		}
		b = v
	}
	bits_^ = local
}

// The z residual of the next vertex after its x and y, with every cut-short check.
@(private = "file")
z_exact :: #force_no_inline proc(bits_: ^Bits, p: ^Rice_Params) -> i32 {
	z, failure := rice_value(bits_, p.kz)
	if failure != .None {
		rice_fail(p, failure)
		return 0
	}
	return unzigzag(z)
}

// The residual of the next vertex, with a z codeword when `Z` and every cut-short check.
@(private = "file")
vertex_exact :: #force_no_inline proc($D: int, $Z: bool, bits_: ^Bits, p: ^Rice_Params) -> [D]i32 {
	r: [D]i32
	ks := [3]u32{p.ks[0], p.ks[1], p.kz}
	failure: Rice_Failure
	for axis in 0 ..< (3 when Z else 2) {
		value, axis_failure := rice_value(bits_, ks[axis])
		if failure == .None {
			failure = axis_failure
		}
		r[axis] = unzigzag(value)
	}
	if failure != .None {
		rice_fail(p, failure)
		return {}
	}
	return r
}

@(private = "file")
unzigzag :: #force_inline proc(value: u32) -> i32 {
	return i32(value >> 1) ~ -i32(value & 1)
}

// The `(x, y)` residual of the next vertex when it takes no escape, given that `bits_` holds `pair_bits` bits.
@(private = "file")
fast_pair :: #force_inline proc(p: ^Rice_Params, bits_: ^Bits) -> (pair: [2]i32, ok: bool) {
	kx, ky := p.ks[0], p.ks[1]
	zx := u32(intrinsics.count_trailing_zeros(bits_.buf))
	if zx >= RICE_ESCAPE_Q {
		return {}, false
	}
	rest := bits_.buf >> (zx + 1)
	lx := u32(rest) & p.masks[0]
	rest >>= kx
	zy := u32(intrinsics.count_trailing_zeros(rest))
	if zy >= RICE_ESCAPE_Q {
		return {}, false
	}
	ly := u32(rest >> (zy + 1)) & p.masks[1]
	bits_.buf = rest >> (zy + 1 + ky)
	bits_.filled -= zx + zy + p.fixed_bits
	return {unzigzag(zx << kx | lx), unzigzag(zy << ky | ly)}, true
}

// The z residual of the next vertex when it takes no escape, given that `bits_` holds `z_bits` bits.
@(private = "file")
fast_z :: #force_inline proc(p: ^Rice_Params, bits_: ^Bits) -> (z: i32, ok: bool) {
	zz := u32(intrinsics.count_trailing_zeros(bits_.buf))
	if zz >= RICE_ESCAPE_Q {
		return 0, false
	}
	rest := bits_.buf >> (zz + 1)
	lz := u32(rest) & p.z_mask
	bits_.buf = rest >> p.kz
	bits_.filled -= zz + 1 + p.kz
	return unzigzag(zz << p.kz | lz), true
}
