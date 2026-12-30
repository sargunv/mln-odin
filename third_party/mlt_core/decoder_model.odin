package mln_third_party_mlt_core

// Version-agnostic decode-side layer types.
//
// `Layer01` is the in-memory columnar form of tag `0x01` layers, whose wire
// format lives in decoder_model01.odin, and the core of tag `0x02` ones, whose
// wire format lives in decoder_model02.odin.

// A layer that can be one of the known types, or an unknown.
//
// Decoded or not is told by the type:
// - `Layer` - freshly parsed; columns may still be raw bytes.
// - `Parsed_Layer` - returned by `layer_decode_all`; all columns are decoded.
Layer :: union #no_nil {
	// MVT-compatible layer (tag = 1)
	Layer01,
	// v2 layer (tag = 2), which only `FEATURE_UNSTABLE_V2` parses.
	Layer02,
	// Unknown layer with tag, size, and value
	Unknown,
}

// A `Layer` whose columns are all decoded.
Parsed_Layer :: union #no_nil {
	Parsed_Layer01,
	Parsed_Layer02,
	Unknown,
}

// Frees what the layer owns.
layer_destroy :: proc(self: ^Layer) {
	switch &v in self {
	case Layer01:
		layer01_destroy(&v)
	case Layer02:
		layer01_destroy(&v.layer)
	case Unknown:
	}
}

// Frees what the layer owns.
parsed_layer_destroy :: proc(self: ^Parsed_Layer) {
	switch &v in self {
	case Parsed_Layer01:
		parsed_layer01_destroy(&v)
	case Parsed_Layer02:
		parsed_layer01_destroy(&v.layer)
	case Unknown:
	}
}

// Every layer starts with a one-byte tag that its size varint counts.
@(private = "file")
TAG_LEN :: 1

// The bytes a layer spends on the wire, by what they hold.
//
// Every byte the columns leave over is layer metadata: the tag, name and header.
// A v1 layer also keeps its column schema there.
Layer_Bytes :: struct {
	size:       u32,
	geometry:   u32,
	properties: u32,
	ids:        u32,
}

// Start counting a layer whose body is `body_len` bytes.
@(private, require_results)
layer_bytes_of_body :: proc(body_len: int) -> Layer_Bytes {
	// The body never exceeds the u32 size varint that framed it.
	return Layer_Bytes{size = u32(min(body_len + TAG_LEN, int(max(u32))))}
}

// Count `spent` bytes against the geometry.
@(private)
layer_bytes_add_geometry :: proc(self: ^Layer_Bytes, spent: int) -> Mlt_Error {
	self.geometry += try_from_int(u32(spent), spent >= 0 && spent <= int(max(u32))) or_return
	return nil
}

// Count `spent` bytes against the id column.
@(private)
layer_bytes_add_ids :: proc(self: ^Layer_Bytes, spent: int) -> Mlt_Error {
	self.ids += try_from_int(u32(spent), spent >= 0 && spent <= int(max(u32))) or_return
	return nil
}

// Count `spent` bytes against the properties.
@(private)
layer_bytes_add_properties :: proc(self: ^Layer_Bytes, spent: int) -> Mlt_Error {
	self.properties += try_from_int(u32(spent), spent >= 0 && spent <= int(max(u32))) or_return
	return nil
}

// What is left of the layer's size once every column is taken out.
@(require_results)
layer_bytes_metadata :: proc(self: ^Layer_Bytes) -> u32 {
	return self.size - self.geometry - self.properties - self.ids
}

// Unknown layer data, stored as encoded bytes.
//
// Returned inside `Layer` for any layer tag that is not recognized
// by this version of the library. Consumers can inspect the tag and raw bytes
// to forward or log the layer without losing data.
Unknown :: struct {
	tag:   u8,
	// Borrowed: valid until the tile bytes are freed.
	value: []u8,
}
