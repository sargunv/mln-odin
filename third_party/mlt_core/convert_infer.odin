package mln_third_party_mlt_core

import "core:mem"
import "core:strings"

// Column kind inference shared by the importers of dynamically typed
// properties (MVT, `GeoJSON`), which need one fixed `Prop_Kind` per column.

// Column kind inferred so far. `Unknown` is a column seen only as null, which
// resolves to `Prop_Kind.Str`.
Inferred_Kind :: enum u8 {
	Unknown,
	Bool,
	I64,
	U64,
	F32,
	F64,
	Str,
}

// Merge with another kind: `I64`+`U64` widen to `I64`, floats widen to
// `F64`, integers mixed with floats widen to `F64`, and any other conflict
// falls back to `Str`.
@(require_results)
inferred_kind_merge :: proc(self, other: Inferred_Kind) -> Inferred_Kind {
	if self == .Unknown {
		return other
	}
	if other == .Unknown || self == other {
		return self
	}
	return inferred_kind_from_prop_kind(prop_kind_merge(inferred_kind_prop_kind(self), inferred_kind_prop_kind(other)))
}

@(require_results)
inferred_kind_prop_kind :: proc(self: Inferred_Kind) -> Prop_Kind {
	@(static, rodata)
	kinds := [Inferred_Kind]Prop_Kind {
		.Unknown = .Str,
		.Str     = .Str,
		.Bool    = .Bool,
		.I64     = .I64,
		.U64     = .U64,
		.F32     = .F32,
		.F64     = .F64,
	}
	return kinds[self]
}

// The 8 and 32 bit integer kinds, which `Inferred_Kind` lacks, become `Str`.
inferred_kind_from_prop_kind :: proc(kind: Prop_Kind) -> Inferred_Kind {
	@(static, rodata)
	kinds := [Prop_Kind]Inferred_Kind {
		.Bool = .Bool,
		.I64  = .I64,
		.U64  = .U64,
		.F32  = .F32,
		.F64  = .F64,
		.I8   = .Str,
		.U8   = .Str,
		.I32  = .Str,
		.U32  = .Str,
		.Str  = .Str,
	}
	return kinds[kind]
}

// Column names in first-seen order, each with the kind merged from every value seen.
//
// Owns its names and tables, all from `allocator`; free it with
// `column_inference_destroy`, or take its columns with
// `column_inference_finish`.
@(private)
Column_Inference :: struct {
	// Keys borrowed: valid until the names they were read from are freed.
	index:     map[string]int,
	names:     [dynamic]string, // Owned, each.
	kinds:     [dynamic]Inferred_Kind,
	allocator: mem.Allocator,
}

// No columns yet. Returns memory from `allocator`; free it with
// `column_inference_destroy`.
@(private)
column_inference_default :: proc(allocator := context.allocator) -> Column_Inference {
	return Column_Inference {
		index = make(map[string]int, allocator),
		names = make([dynamic]string, allocator),
		kinds = make([dynamic]Inferred_Kind, allocator),
		allocator = allocator,
	}
}

// Frees the index, the names and the kinds.
@(private)
column_inference_destroy :: proc(self: ^Column_Inference) {
	delete(self.index)
	for name in self.names {
		delete(name, self.allocator)
	}
	delete(self.names)
	delete(self.kinds)
	self^ = {}
}

// The index of column `name`, adding it on first sight.
//
// `name` is borrowed until the inference is finished or destroyed.
@(private)
column_inference_column :: proc(self: ^Column_Inference, name: string) -> int {
	if idx, ok := self.index[name]; ok {
		return idx
	}
	append(&self.names, strings.clone(name, self.allocator))
	append(&self.kinds, Inferred_Kind.Unknown)
	idx := len(self.names) - 1
	self.index[name] = idx
	return idx
}

// Record a value of `kind` in the column at `idx`.
@(private)
column_inference_merge :: proc(self: ^Column_Inference, idx: int, kind: Inferred_Kind) {
	// One bounds check, not two.
	slot := &self.kinds[idx]
	slot^ = inferred_kind_merge(slot^, kind)
}

// The column names and their resolved kinds, in first-seen order.
//
// Consumes `self` (it is left the zero value). The names stay in the
// inference's allocator (each name too); the kinds are memory from it as well.
// Free each with `delete`, the names and `kinds` with that allocator.
@(private)
column_inference_finish :: proc(self: ^Column_Inference) -> (names: [dynamic]string, kinds: []Prop_Kind) {
	kinds = make([]Prop_Kind, len(self.kinds), self.allocator)
	for k, i in self.kinds {
		kinds[i] = inferred_kind_prop_kind(k)
	}
	names = self.names
	self.names = nil
	column_inference_destroy(self)
	return names, kinds
}
