package mln_engine

import mln_wire "mln:wire"

// One render pass of a frame.
Pass :: enum u8 {
	// The opaque pass, front to back.
	Opaque,
	// The translucent pass, back to front.
	Translucent,
}

// A set of render passes, such as those a layer or a draw draws in.
Passes :: distinct bit_set[Pass;u8]

// Every pass.
PASSES_ALL :: Passes{.Opaque, .Translucent}

// The set's bits, as a `u8`.
// impl(Wire)
passes_write :: proc(self: ^Passes, w: ^mln_wire.Writer) {
	bits := transmute(u8)self^
	mln_wire.u8_write(&bits, w)
}

// Reads what `passes_write` wrote; it fails (`ok = false`, "unknown render
// pass bits") for bits that no pass has.
// impl(Wire)
passes_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Passes {
	bits := mln_wire.u8_read(u8, r) or_return
	if bits &~ transmute(u8)PASSES_ALL != 0 {
		mln_wire.reader_fail(r, "unknown render pass bits")
		return
	}
	return transmute(Passes)bits, true
}
