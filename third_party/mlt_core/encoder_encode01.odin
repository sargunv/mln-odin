package mln_third_party_mlt_core

// Layer envelope and column ordering for tag `0x01` (v1) layers.

import "core:strings"

// Encode and serialize a staged layer as a v1 (tag `0x01`) body into `enc`.
//
// Takes ownership of `layer` and `enc`, and frees both when it fails.
// Returns `enc`; free it with `encoder_destroy`.
@(private)
encode_into01 :: proc(layer: Staged_Layer, enc: Encoder, codecs: ^Codecs) -> (out: Encoder, err: Mlt_Error) {
	layer, enc := layer, enc
	// Each is zeroed as its fields move on.
	defer staged_layer_destroy(&layer)
	defer encoder_destroy(&enc)
	_, no_id := layer.id.(Staged_Id_None)
	// The ID column, the geometry and the properties.
	column_count := (0 if no_id else 1) + 1 + len(layer.properties)

	id := layer.id
	layer.id = Staged_Id_None{}
	staged_id_write_to(id, &enc, codecs, layer.allocator) or_return
	geometry := layer.geometry
	if geometry.layout == .Meshes {
		return {}, Mlt_Error_Mesh_Needs_V2(strings.clone(layer.name, context.temp_allocator))
	}
	if geometry.z_axis != nil {
		return {}, Mlt_Error_Z_Needs_V2(strings.clone(layer.name, context.temp_allocator))
	}
	layer.geometry = {}
	geometry_values_write_to(geometry, &enc, codecs) or_return
	for &prop in layer.properties {
		write_prop(&prop, &enc, codecs) or_return
	}
	encoder_write_header01(&enc, layer.name, u32(layer.extent), column_count) or_return

	out = enc
	enc = {}
	return out, nil
}
