package mln_third_party_mlt_core

import "core:strings"

// Writes `present`, `data`, `data[fsst]`, `offset[string]`, `length[rings]`.
stream_type_format :: proc(b: ^strings.Builder, self: Stream_Type) {
	switch v in self {
	case Stream_Type_Present:
		strings.write_string(b, "present")
	case Dictionary_Type:
		@(static, rodata)
		names := [Dictionary_Type]string {
			.None   = "data",
			.Single = "data[single]",
			.Shared = "data[shared]",
			.Vertex = "data[vertex]",
			.Morton = "data[morton]",
			.Fsst   = "data[fsst]",
		}
		strings.write_string(b, names[v])
	case Offset_Type:
		@(static, rodata)
		names := [Offset_Type]string {
			.Vertex       = "offset[vertex]",
			.Index        = "offset[index]",
			.String       = "offset[string]",
			.Key          = "offset[key]",
			.Tree_Symbols = "offset[tree-symbols]",
			.Tree_Cycles  = "offset[tree-cycles]",
		}
		strings.write_string(b, names[v])
	case Length_Type:
		@(static, rodata)
		names := [Length_Type]string {
			.Var_Binary = "length[var-binary]",
			.Geometries = "length[geometries]",
			.Parts      = "length[parts]",
			.Rings      = "length[rings]",
			.Triangles  = "length[triangles]",
			.Symbol     = "length[symbol]",
			.Dictionary = "length[dictionary]",
			.Nested     = "length[nested]",
		}
		strings.write_string(b, names[v])
	}
}

// Writes the value kind, then its encoding: `int/rle`, `float/alp`,
// `vertex/morton-delta`.
//
// Run parameters are left out, they belong to the region's own annotation.
logical_encoding_format :: proc(b: ^strings.Builder, self: Logical_Encoding) {
	name :: proc(encoding: Logical_Encoding) -> string {
		switch e in encoding {
		case Int_Logical:
			switch _ in e {
			case Int_Logical_None:
				return "int/none"
			case Int_Logical_Delta:
				return "int/delta"
			case Int_Logical_Rle:
				return "int/rle"
			case Int_Logical_Delta_Rle:
				return "int/delta-rle"
			case Int_Logical_Delta2:
				return "int/delta2"
			}
		case Bool_Logical:
			switch _ in e {
			case Bool_Logical_None:
				return "bool/none"
			case Rle_Meta, Bool_Logical_Self_Delimited_Byte_Rle:
				return "bool/byte-rle"
			}
		case Float_Logical:
			switch _ in e {
			case Float_Logical_None:
				return "float/none"
			case Alp:
				return "float/alp"
			}
		case Vertex_Logical:
			switch _ in e {
			case Vertex_Logical_None:
				return "vertex/none"
			case Vertex_Logical_Delta:
				return "vertex/delta"
			case Vertex_Logical_Componentwise_Delta:
				return "vertex/componentwise-delta"
			case Morton:
				return "vertex/morton-delta"
			case Vertex_Logical_Predicted:
				return "vertex/predicted"
			case Vertex_Logical_Predicted_Xyz:
				return "vertex/xyz-predicted"
			}
		}
		return ""
	}
	strings.write_string(b, name(self))
}

// Writes `none`, `varint`, `bit-packed`, `fastpfor[256be]`.
physical_encoding_format :: proc(b: ^strings.Builder, self: Physical_Encoding) {
	switch kind in self {
	case Physical_Encoding_None:
		strings.write_string(b, "none")
	case Physical_Encoding_Var_Int:
		strings.write_string(b, "varint")
	case Physical_Encoding_Bit_Packed:
		strings.write_string(b, "bit-packed")
	case Fast_PFor_Kind:
		switch kind {
		case .Block256_Be:
			strings.write_string(b, "fastpfor[256be]")
		case .Block128_Le:
			strings.write_string(b, "fastpfor[128le]")
		}
	}
}
