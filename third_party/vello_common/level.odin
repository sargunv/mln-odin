package mln_third_party_vello_common

import "base:intrinsics"

// How a level computes `a * b + addend`: the only choice of the instructions that
// changes results, by a last bit.
Level :: enum u8 {
	// Rounded twice: on WebAssembly, and on x86-64 without FMA.
	Separate,
	// Rounded once: on ARM64, and on x86-64 with FMA and AVX2.
	Fused,
}

// The level that `level_detect` returns, where the target decides it.
@(private)
LEVEL_IS_FIXED :: ODIN_ARCH != .amd64

// The levels that are compiled. A test compares both with their goldens where
// the target has both.
@(private)
HAS_FUSED :: ODIN_ARCH == .arm64 || ODIN_ARCH == .amd64
@(private)
HAS_SEPARATE :: ODIN_ARCH != .arm64 || ODIN_TEST

// The CPU features that a procedure of the level `Fused` enables. It takes and
// returns no vectors, whose registers would depend on them, and what it calls is
// inlined into it.
@(private)
FUSED_FEATURES :: "fma,avx2" when ODIN_ARCH == .amd64 else ""

@(private)
F32x4 :: #simd[4]f32
@(private)
F32x8 :: #simd[8]f32

// `a * b + addend` at the level `L`.
@(private)
mul_add :: #force_inline proc "contextless" ($L: Level, a, b, addend: $T) -> T {
	when L == .Fused {
		return intrinsics.fused_mul_add(a, b, addend)
	} else {
		return a * b + addend
	}
}
