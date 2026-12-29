package mln_third_party_read_fonts

// Building outlines from `glyf` data.
//
// `Outline_Plan` allocates nothing. It walks the composite tree, reports how
// much space the result needs through `outline_plan_buffer_lengths`, and
// loads (`outline_plan_load`) into buffers the caller supplies. Use it to
// control where the memory comes from, or to supply a `Hinter`.
//
// It reads through an `Outline_Context`, which states the tables and the
// variation location. `Outline_Tables` implements it by reading a font.
//
// A load produces an `Outline_Ref`, which borrows the caller's buffers.
