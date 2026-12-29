package mln_third_party_mlt_core

// Describes how the vertex buffer should be encoded.
Vertex_Buffer_Type :: enum u8 {
	// Every vertex in order: componentwise delta under v1, predicted residuals under v2.
	Plain,
	// Morton (Z-order) dictionary encoding:
	// Unique vertices are sorted by their Morton code and stored once.
	// Each vertex position in the stream is replaced by its index into that dictionary.
	Morton,
	// Hilbert curve dictionary encoding:
	// Unique vertices are sorted by their Hilbert curve index and stored once,
	// componentwise-delta encoded. Each vertex position in the stream is replaced
	// by its index into that dictionary.
	Hilbert,
}
