package mln_third_party_mlt_core

import "core:slice"

import "mln:support"

// Staged ID column (encode-side, fully owned).
//
// Mirrors the `Staged_Property` union pattern but without a column name: the
// staged value itself carries the eventual ID column width and optionality.
//
// Its names and arrays come from one allocator; free it with
// `staged_id_destroy`.
Staged_Id :: union #no_nil {
	Staged_Id_None,
	Staged_Scalar(u32),
	Staged_Opt_Scalar(u32),
	Staged_Scalar(u64),
	Staged_Opt_Scalar(u64),
}

Staged_Id_None :: struct {}

// `ok` is false for `Staged_Id_None`.
@(require_results)
staged_id_feature_count :: proc(self: ^Staged_Id) -> (count: int, ok: bool) {
	switch &s in self {
	case Staged_Id_None:
		return
	case Staged_Scalar(u32):
		return len(s.values), true
	case Staged_Opt_Scalar(u32):
		return len(s.presence), true
	case Staged_Scalar(u64):
		return len(s.values), true
	case Staged_Opt_Scalar(u64):
		return len(s.presence), true
	}
	return
}

// Construct from a sparse `[]Maybe(u64)`.
//
// Width is selected from the maximum present value; any `nil` produces an
// optional variant with a dense values array.
//
// Returns memory from `allocator`; free it with `staged_id_destroy`.
@(require_results)
staged_id_from_optional :: proc(ids: []Maybe(u64), allocator := context.allocator) -> Staged_Id {
	values := make([dynamic]u32, 0, len(ids), allocator)
	values64: Maybe([dynamic]u64)
	presence: Maybe([dynamic]bool)

	for maybe_id, idx in ids {
		if id, ok := maybe_id.?; ok {
			if wide, promoted := &values64.?; promoted {
				append(wide, id)
			} else if id32, fits := support.try_int_cast(u32, id); fits {
				append(&values, id32)
			} else {
				wide := make([dynamic]u64, 0, len(ids), allocator)
				for v in values {
					append(&wide, u64(v))
				}
				append(&wide, id)
				values64 = wide
			}
			if mask, sparse := &presence.?; sparse {
				append(mask, true)
			}
		} else {
			mask, sparse := presence.?
			if !sparse {
				mask = make([dynamic]bool, idx, len(ids), allocator)
				slice.fill(mask[:], true)
			}
			append(&mask, false)
			presence = mask
		}
	}

	wide, promoted := values64.?
	mask, sparse := presence.?
	if len(values) == 0 && !promoted {
		delete(values)
		delete(mask)
		return Staged_Id_None{}
	}
	if sparse {
		if promoted {
			delete(values)
			return staged_opt_scalar_from_parts("", mask, wide, allocator)
		}
		return staged_opt_scalar_from_parts("", mask, values, allocator)
	}
	if promoted {
		delete(values)
		return staged_id_u64(wide)
	}
	return staged_id_u32(values)
}

// Construct from sparse IDs using a precomputed presence classification.
//
// A nil `analysis` gives `Staged_Id_None`. Returns memory from `allocator`;
// free it with `staged_id_destroy`.
@(private, require_results)
staged_id_from_optional_with_presence :: proc(
	ids: []Maybe(u64),
	analysis: ^Property_Stats,
	allocator := context.allocator,
) -> Staged_Id {
	if analysis == nil {
		return Staged_Id_None{}
	}
	switch _ in analysis.presence {
	case Presence_All_Null:
		return Staged_Id_None{}
	case Presence_All_Present:
		return staged_id_from_dense(ids, property_typed_stats_values_fit_u32(&analysis.stats), allocator)
	case Presence_Mixed, int:
		return staged_id_from_optional_sparse(ids, property_typed_stats_values_fit_u32(&analysis.stats), allocator)
	}
	return Staged_Id_None{}
}

// A nil id is skipped.
//
// Panics when `values_fit_u32` is not true of `ids`.
@(private = "file")
staged_id_from_dense :: proc(ids: []Maybe(u64), values_fit_u32: bool, allocator := context.allocator) -> Staged_Id {
	if values_fit_u32 {
		values := make([dynamic]u32, 0, len(ids), allocator)
		for maybe_id in ids {
			id := maybe_id.? or_continue
			append(&values, analyzed_u32(id))
		}
		return staged_id_u32(values)
	}
	values := make([dynamic]u64, 0, len(ids), allocator)
	for maybe_id in ids {
		id := maybe_id.? or_continue
		append(&values, id)
	}
	return staged_id_u64(values)
}

// Panics as `staged_id_from_dense` does.
@(private = "file")
staged_id_from_optional_sparse :: proc(
	ids: []Maybe(u64),
	values_fit_u32: bool,
	allocator := context.allocator,
) -> Staged_Id {
	presence := make([dynamic]bool, 0, len(ids), allocator)
	if values_fit_u32 {
		values := make([dynamic]u32, 0, len(ids), allocator)
		for maybe_id in ids {
			id, ok := maybe_id.?
			append(&presence, ok)
			if ok {
				append(&values, analyzed_u32(id))
			}
		}
		return staged_opt_scalar_from_parts("", presence, values, allocator)
	}
	values := make([dynamic]u64, 0, len(ids), allocator)
	for maybe_id in ids {
		id, ok := maybe_id.?
		append(&presence, ok)
		if ok {
			append(&values, id)
		}
	}
	return staged_opt_scalar_from_parts("", presence, values, allocator)
}

// An id whose column's analysis found that every value fits a `u32`.
@(private = "file")
analyzed_u32 :: proc(id: u64) -> u32 {
	v, ok := support.try_int_cast(u32, id)
	assert(ok, "ID analysis guarantees u32-compatible values")
	return v
}

// Takes ownership of `values`.
@(require_results)
staged_id_u32 :: proc(values: [dynamic]u32) -> Staged_Id {
	return Staged_Scalar(u32){name = "", values = values}
}

// Returns memory from `allocator`; free it with `staged_id_destroy`.
@(require_results)
staged_id_opt_u32 :: proc(values: []Maybe(u32), allocator := context.allocator) -> Staged_Id {
	return staged_opt_scalar_from_optional("", values, allocator)
}

// Takes ownership of `values`.
@(require_results)
staged_id_u64 :: proc(values: [dynamic]u64) -> Staged_Id {
	return Staged_Scalar(u64){name = "", values = values}
}

// Returns memory from `allocator`; free it with `staged_id_destroy`.
@(require_results)
staged_id_opt_u64 :: proc(values: []Maybe(u64), allocator := context.allocator) -> Staged_Id {
	return staged_opt_scalar_from_optional("", values, allocator)
}

// Encode and write the ID column to `enc`.
//
// Takes ownership of `self`, whose strings came from `allocator`, and frees it.
staged_id_write_to :: proc(
	self: Staged_Id,
	enc: ^Encoder,
	codecs: ^Codecs,
	allocator := context.allocator,
) -> Mlt_Error {
	self := self
	defer staged_id_destroy(&self, allocator)
	switch &v in self {
	case Staged_Id_None:
	case Staged_Scalar(u32):
		return codecs_write_scalar_col(codecs, .Id, nil, &v, enc)
	case Staged_Opt_Scalar(u32):
		return codecs_write_opt_scalar_col(codecs, .Opt_Id, nil, &v, enc)
	case Staged_Scalar(u64):
		return codecs_write_scalar_col(codecs, .Long_Id, nil, &v, enc)
	case Staged_Opt_Scalar(u64):
		return codecs_write_opt_scalar_col(codecs, .Opt_Long_Id, nil, &v, enc)
	}
	return nil
}

// Frees the column, whose strings came from `allocator`, and leaves
// `Staged_Id_None`.
staged_id_destroy :: proc(self: ^Staged_Id, allocator := context.allocator) {
	switch &s in self {
	case Staged_Id_None:
	case Staged_Scalar(u32):
		staged_scalar_destroy(&s, allocator)
	case Staged_Opt_Scalar(u32):
		staged_opt_scalar_destroy(&s, allocator)
	case Staged_Scalar(u64):
		staged_scalar_destroy(&s, allocator)
	case Staged_Opt_Scalar(u64):
		staged_opt_scalar_destroy(&s, allocator)
	}
	self^ = Staged_Id_None{}
}

// Returns memory from `allocator`; free it with `staged_id_destroy`.
@(require_results)
staged_id_clone :: proc(self: ^Staged_Id, allocator := context.allocator) -> Staged_Id {
	switch &s in self {
	case Staged_Id_None:
		return Staged_Id_None{}
	case Staged_Scalar(u32):
		return staged_scalar_clone(&s, allocator)
	case Staged_Opt_Scalar(u32):
		return staged_opt_scalar_clone(&s, allocator)
	case Staged_Scalar(u64):
		return staged_scalar_clone(&s, allocator)
	case Staged_Opt_Scalar(u64):
		return staged_opt_scalar_clone(&s, allocator)
	}
	return Staged_Id_None{}
}

// Whether both are the same variant with equal contents.
@(require_results)
staged_id_equal :: proc(a, b: ^Staged_Id) -> bool {
	switch &x in a {
	case Staged_Id_None:
		_, ok := b.(Staged_Id_None)
		return ok
	case Staged_Scalar(u32):
		y, ok := &b.(Staged_Scalar(u32))
		return ok && staged_scalar_equal(&x, y)
	case Staged_Opt_Scalar(u32):
		y, ok := &b.(Staged_Opt_Scalar(u32))
		return ok && staged_opt_scalar_equal(&x, y)
	case Staged_Scalar(u64):
		y, ok := &b.(Staged_Scalar(u64))
		return ok && staged_scalar_equal(&x, y)
	case Staged_Opt_Scalar(u64):
		y, ok := &b.(Staged_Opt_Scalar(u64))
		return ok && staged_opt_scalar_equal(&x, y)
	}
	return false
}
