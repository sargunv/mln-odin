#+test
#+private file
package mln_third_party_mlt_core

import "core:strings"
import "core:testing"

import "mln:support/testkit"

MORTON :: Morton {
	bits  = 4,
	shift = 0,
}

ALP :: Alp {
	scale = Alp_Scale{e = 3, f = 1},
	base = -5,
}

RLE :: Rle_Meta {
	runs           = 2,
	num_rle_values = 5,
}

every_stream_type_renders_its_wire_label :: proc(t: ^testing.T, stream_type: Stream_Type, expected: string) {
	b := strings.builder_make(context.temp_allocator)
	stream_type_format(&b, stream_type)
	testing.expect_value(t, strings.to_string(b), expected)
}

@(test)
port__decoder__stream__model__tests__every_stream_type_renders_its_wire_label__case_01_present :: proc(t: ^testing.T) {
	testkit.begin(t)
	every_stream_type_renders_its_wire_label(t, Stream_Type_Present{}, "present")
}

@(test)
port__decoder__stream__model__tests__every_stream_type_renders_its_wire_label__case_02_data_none :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_stream_type_renders_its_wire_label(t, Dictionary_Type.None, "data")
}

@(test)
port__decoder__stream__model__tests__every_stream_type_renders_its_wire_label__case_03_data_single :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_stream_type_renders_its_wire_label(t, Dictionary_Type.Single, "data[single]")
}

@(test)
port__decoder__stream__model__tests__every_stream_type_renders_its_wire_label__case_04_data_shared :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_stream_type_renders_its_wire_label(t, Dictionary_Type.Shared, "data[shared]")
}

@(test)
port__decoder__stream__model__tests__every_stream_type_renders_its_wire_label__case_05_data_vertex :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_stream_type_renders_its_wire_label(t, Dictionary_Type.Vertex, "data[vertex]")
}

@(test)
port__decoder__stream__model__tests__every_stream_type_renders_its_wire_label__case_06_data_morton :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_stream_type_renders_its_wire_label(t, Dictionary_Type.Morton, "data[morton]")
}

@(test)
port__decoder__stream__model__tests__every_stream_type_renders_its_wire_label__case_07_data_fsst :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_stream_type_renders_its_wire_label(t, Dictionary_Type.Fsst, "data[fsst]")
}

@(test)
port__decoder__stream__model__tests__every_stream_type_renders_its_wire_label__case_08_offset_vertex :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_stream_type_renders_its_wire_label(t, Offset_Type.Vertex, "offset[vertex]")
}

@(test)
port__decoder__stream__model__tests__every_stream_type_renders_its_wire_label__case_09_offset_index :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_stream_type_renders_its_wire_label(t, Offset_Type.Index, "offset[index]")
}

@(test)
port__decoder__stream__model__tests__every_stream_type_renders_its_wire_label__case_10_offset_string :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_stream_type_renders_its_wire_label(t, Offset_Type.String, "offset[string]")
}

@(test)
port__decoder__stream__model__tests__every_stream_type_renders_its_wire_label__case_11_offset_key :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_stream_type_renders_its_wire_label(t, Offset_Type.Key, "offset[key]")
}

@(test)
port__decoder__stream__model__tests__every_stream_type_renders_its_wire_label__case_12_length_var_binary :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_stream_type_renders_its_wire_label(t, Length_Type.Var_Binary, "length[var-binary]")
}

@(test)
port__decoder__stream__model__tests__every_stream_type_renders_its_wire_label__case_13_length_geometries :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_stream_type_renders_its_wire_label(t, Length_Type.Geometries, "length[geometries]")
}

@(test)
port__decoder__stream__model__tests__every_stream_type_renders_its_wire_label__case_14_length_parts :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_stream_type_renders_its_wire_label(t, Length_Type.Parts, "length[parts]")
}

@(test)
port__decoder__stream__model__tests__every_stream_type_renders_its_wire_label__case_15_length_rings :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_stream_type_renders_its_wire_label(t, Length_Type.Rings, "length[rings]")
}

@(test)
port__decoder__stream__model__tests__every_stream_type_renders_its_wire_label__case_16_length_triangles :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_stream_type_renders_its_wire_label(t, Length_Type.Triangles, "length[triangles]")
}

@(test)
port__decoder__stream__model__tests__every_stream_type_renders_its_wire_label__case_17_length_symbol :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_stream_type_renders_its_wire_label(t, Length_Type.Symbol, "length[symbol]")
}

@(test)
port__decoder__stream__model__tests__every_stream_type_renders_its_wire_label__case_18_length_dictionary :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_stream_type_renders_its_wire_label(t, Length_Type.Dictionary, "length[dictionary]")
}

every_logical_encoding_renders_kind_then_encoding :: proc(
	t: ^testing.T,
	encoding: Logical_Encoding,
	expected: string,
) {
	b := strings.builder_make(context.temp_allocator)
	logical_encoding_format(&b, encoding)
	testing.expect_value(t, strings.to_string(b), expected)
}

@(test)
port__decoder__stream__model__tests__every_logical_encoding_renders_kind_then_encoding__case_01_int_none :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_logical_encoding_renders_kind_then_encoding(t, Int_Logical(Int_Logical_None{}), "int/none")
}

@(test)
port__decoder__stream__model__tests__every_logical_encoding_renders_kind_then_encoding__case_02_int_delta :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_logical_encoding_renders_kind_then_encoding(t, Int_Logical(Int_Logical_Delta{}), "int/delta")
}

@(test)
port__decoder__stream__model__tests__every_logical_encoding_renders_kind_then_encoding__case_03_int_rle :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_logical_encoding_renders_kind_then_encoding(t, Int_Logical(Int_Logical_Rle(RLE)), "int/rle")
}

@(test)
port__decoder__stream__model__tests__every_logical_encoding_renders_kind_then_encoding__case_04_int_delta_rle :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_logical_encoding_renders_kind_then_encoding(t, Int_Logical(Int_Logical_Delta_Rle(RLE)), "int/delta-rle")
}

@(test)
port__decoder__stream__model__tests__every_logical_encoding_renders_kind_then_encoding__case_05_int_delta2 :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_logical_encoding_renders_kind_then_encoding(t, Int_Logical(Int_Logical_Delta2{}), "int/delta2")
}

@(test)
port__decoder__stream__model__tests__every_logical_encoding_renders_kind_then_encoding__case_06_bool_none :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_logical_encoding_renders_kind_then_encoding(t, Bool_Logical(Bool_Logical_None{}), "bool/none")
}

@(test)
port__decoder__stream__model__tests__every_logical_encoding_renders_kind_then_encoding__case_07_bool_byte_rle :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_logical_encoding_renders_kind_then_encoding(t, Bool_Logical(RLE), "bool/byte-rle")
}

@(test)
port__decoder__stream__model__tests__every_logical_encoding_renders_kind_then_encoding__case_08_bool_self_delimited_byte_rle :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_logical_encoding_renders_kind_then_encoding(
		t,
		Bool_Logical(Bool_Logical_Self_Delimited_Byte_Rle{}),
		"bool/byte-rle",
	)
}

@(test)
port__decoder__stream__model__tests__every_logical_encoding_renders_kind_then_encoding__case_09_float_none :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_logical_encoding_renders_kind_then_encoding(t, Float_Logical(Float_Logical_None{}), "float/none")
}

@(test)
port__decoder__stream__model__tests__every_logical_encoding_renders_kind_then_encoding__case_10_float_alp :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_logical_encoding_renders_kind_then_encoding(t, Float_Logical(ALP), "float/alp")
}

@(test)
port__decoder__stream__model__tests__every_logical_encoding_renders_kind_then_encoding__case_11_vertex_none :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_logical_encoding_renders_kind_then_encoding(t, Vertex_Logical(Vertex_Logical_None{}), "vertex/none")
}

@(test)
port__decoder__stream__model__tests__every_logical_encoding_renders_kind_then_encoding__case_12_vertex_delta :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_logical_encoding_renders_kind_then_encoding(t, Vertex_Logical(Vertex_Logical_Delta{}), "vertex/delta")
}

@(test)
port__decoder__stream__model__tests__every_logical_encoding_renders_kind_then_encoding__case_13_vertex_componentwise_delta :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_logical_encoding_renders_kind_then_encoding(
		t,
		Vertex_Logical(Vertex_Logical_Componentwise_Delta{}),
		"vertex/componentwise-delta",
	)
}

@(test)
port__decoder__stream__model__tests__every_logical_encoding_renders_kind_then_encoding__case_14_vertex_predicted :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_logical_encoding_renders_kind_then_encoding(
		t,
		Vertex_Logical(Vertex_Logical_Predicted{}),
		"vertex/predicted",
	)
}

@(test)
port__decoder__stream__model__tests__every_logical_encoding_renders_kind_then_encoding__case_15_vertex_morton_delta :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_logical_encoding_renders_kind_then_encoding(t, Vertex_Logical(MORTON), "vertex/morton-delta")
}

every_physical_encoding_renders_its_wire_label :: proc(t: ^testing.T, encoding: Physical_Encoding, expected: string) {
	b := strings.builder_make(context.temp_allocator)
	physical_encoding_format(&b, encoding)
	testing.expect_value(t, strings.to_string(b), expected)
}

@(test)
port__decoder__stream__model__tests__every_physical_encoding_renders_its_wire_label__case_1_none :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_physical_encoding_renders_its_wire_label(t, Physical_Encoding_None{}, "none")
}

@(test)
port__decoder__stream__model__tests__every_physical_encoding_renders_its_wire_label__case_2_varint :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_physical_encoding_renders_its_wire_label(t, Physical_Encoding_Var_Int{}, "varint")
}

@(test)
port__decoder__stream__model__tests__every_physical_encoding_renders_its_wire_label__case_3_fastpfor_256be :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	every_physical_encoding_renders_its_wire_label(t, Fast_PFor_Kind.Block256_Be, "fastpfor[256be]")
}

a_stream_counts_its_words_as_values :: proc(t: ^testing.T, logical: Logical_Encoding, words: int, values: u32) {
	meta, err := stream_meta_new2(Stream_Type_Present{}, logical, Physical_Encoding_Var_Int{}, words)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect_value(t, meta.num_values, values)
	num_words, words_err := stream_meta_num_words(&meta)
	testing.expectf(t, words_err == nil, "%v", words_err)
	testing.expect_value(t, int(num_words), words)
}

@(test)
port__decoder__stream__model__tests__a_stream_counts_its_words_as_values__case_1_ints :: proc(t: ^testing.T) {
	testkit.begin(t)
	a_stream_counts_its_words_as_values(t, Int_Logical(Int_Logical_Delta{}), 6, 6)
}

@(test)
port__decoder__stream__model__tests__a_stream_counts_its_words_as_values__case_2_pairs :: proc(t: ^testing.T) {
	testkit.begin(t)
	a_stream_counts_its_words_as_values(t, Vertex_Logical(Vertex_Logical_Componentwise_Delta{}), 6, 3)
}

@(test)
port__decoder__stream__model__tests__a_stream_counts_its_words_as_values__case_3_morton_codes :: proc(t: ^testing.T) {
	testkit.begin(t)
	a_stream_counts_its_words_as_values(t, Vertex_Logical(MORTON), 6, 6)
}

a_stream_of_partial_vertices_is_rejected :: proc(
	t: ^testing.T,
	logical: Logical_Encoding,
	words: u32,
	per_vertex: u32,
) {
	_, err := stream_meta_new2(Stream_Type_Present{}, logical, Physical_Encoding_Var_Int{}, int(words))
	e, ok := err.(Mlt_Error_Partial_Vertex)
	testing.expectf(t, ok && e.words == words && e.per_vertex == per_vertex, "%v", err)
}

@(test)
port__decoder__stream__model__tests__a_stream_of_partial_vertices_is_rejected__case_1_pairs :: proc(t: ^testing.T) {
	testkit.begin(t)
	a_stream_of_partial_vertices_is_rejected(t, Vertex_Logical(Vertex_Logical_Delta{}), 5, 2)
}

the_identity_encoding_of_a_kind_reports_that_kind_back :: proc(
	t: ^testing.T,
	expected: Logical_Encoding,
	kind: Value_Kind,
) {
	none := logical_encoding_none(kind)
	testing.expect(t, none == expected)
	testing.expect_value(t, logical_encoding_kind(none), kind)
	testing.expect(t, logical_encoding_is_identity(none))
}

@(test)
port__decoder__stream__model__tests__the_identity_encoding_of_a_kind_reports_that_kind_back__case_1_int :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_identity_encoding_of_a_kind_reports_that_kind_back(t, Int_Logical(Int_Logical_None{}), .Int)
}

@(test)
port__decoder__stream__model__tests__the_identity_encoding_of_a_kind_reports_that_kind_back__case_2_bool :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_identity_encoding_of_a_kind_reports_that_kind_back(t, Bool_Logical(Bool_Logical_None{}), .Bool)
}

@(test)
port__decoder__stream__model__tests__the_identity_encoding_of_a_kind_reports_that_kind_back__case_3_float :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_identity_encoding_of_a_kind_reports_that_kind_back(t, Float_Logical(Float_Logical_None{}), .Float)
}

@(test)
port__decoder__stream__model__tests__the_identity_encoding_of_a_kind_reports_that_kind_back__case_4_vertex :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_identity_encoding_of_a_kind_reports_that_kind_back(t, Vertex_Logical(Vertex_Logical_None{}), .Vertex)
}
