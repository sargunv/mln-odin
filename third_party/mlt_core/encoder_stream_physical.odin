package mln_third_party_mlt_core

Physical_Encoder :: enum u8 {
	None,
	// Can produce better results in combination with a heavyweight compression scheme like `Gzip`.
	// Simple compression scheme where the encoding is easier to implement compared to `FastPFOR`.
	Var_Int,
	// Preferred, tends to produce the best compression ratio and decoding performance.
	//
	// v1 has no `FastPFOR` of 64-bit integers.
	Fast_PFOR,
}
