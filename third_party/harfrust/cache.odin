package mln_third_party_harfrust

import "base:intrinsics"
import "core:sync"

// A cache's storage is a plain integer, touched only atomically with relaxed
// ordering. An empty slot holds its type's maximum.

@(private)
atomic_storage_get :: #force_inline proc "contextless" (self: ^$T) -> u32 where T == u8 || T == u16 || T == u32 {
	return u32(sync.atomic_load_explicit(self, .Relaxed))
}

@(private)
atomic_storage_set :: #force_inline proc "contextless" (self: ^$T, val: u32) where T == u8 || T == u16 || T == u32 {
	sync.atomic_store_explicit(self, T(val), .Relaxed)
}

@(private)
atomic_storage_default :: #force_inline proc "contextless" ($T: typeid) -> T where T == u8 || T == u16 || T == u32 {
	return max(T)
}

// A direct-mapped cache of `CACHE_SIZE` atomic slots mapping `KEY_BITS`-bit
// keys to `VALUE_BITS`-bit values. A slot holds the value and the key's bits
// above the slot's index, which must fit in `T`. Crosses threads.
@(private)
Cache :: struct($KEY_BITS, $VALUE_BITS, $CACHE_SIZE: int, $T: typeid) where T == u8 || T == u16 || T == u32 {
	values: [CACHE_SIZE]T, // atomic
}

@(private)
cache_max_value :: #force_inline proc "contextless" ($C: typeid/Cache($K, $V, $S, $T)) -> u32 {
	return (1 << u32(V)) - 1
}

@(private)
cache_make :: proc "contextless" (
	$KEY_BITS, $VALUE_BITS, $CACHE_SIZE: int,
	$T: typeid,
) -> (
	cache: Cache(KEY_BITS, VALUE_BITS, CACHE_SIZE, T),
) where T == u8 ||
	T == u16 ||
	T == u32 {
	#assert(
		intrinsics.constant_log2(CACHE_SIZE) >= 0 && (CACHE_SIZE & (CACHE_SIZE - 1)) == 0,
		"CACHE_SIZE must be a power of two",
	)
	#assert(KEY_BITS >= intrinsics.constant_log2(CACHE_SIZE), "KEY_BITS must be >= log2(CACHE_SIZE)")
	#assert(
		KEY_BITS + VALUE_BITS <= intrinsics.constant_log2(CACHE_SIZE) + 8 * size_of(T),
		"KEY_BITS + VALUE_BITS must fit in CACHE_BITS + T::BITS",
	)

	for &v in cache.values {
		v = atomic_storage_default(T)
	}
	return
}

// `cache_make` with `u16` storage.
@(private)
cache_empty :: proc "contextless" (
	$KEY_BITS, $VALUE_BITS, $CACHE_SIZE: int,
) -> (
	cache: Cache(KEY_BITS, VALUE_BITS, CACHE_SIZE, u16),
) {
	for &v in cache.values {
		v = max(u16)
	}
	return
}

@(private)
cache_get :: #force_inline proc "contextless" (self: ^Cache($K, $V, $S, $T), key: u32) -> (value: u32, ok: bool) {
	CACHE_BITS :: u32(intrinsics.constant_log2(S))
	index := int(key) & (S - 1)
	stored := atomic_storage_get(&self.values[index])
	tag := stored >> u32(V)
	expected_tag := key >> CACHE_BITS

	if stored == u32(atomic_storage_default(T)) || tag != expected_tag {
		return 0, false
	}

	return stored & ((1 << u32(V)) - 1), true
}

@(private)
cache_set :: #force_inline proc "contextless" (self: ^Cache($K, $V, $S, $T), key: u32, value: u32) {
	if (key >> u32(K)) != 0 || (value >> u32(V)) != 0 {
		return
	}
	cache_set_unchecked(self, key, value)
}

@(private = "file")
cache_set_unchecked :: #force_inline proc "contextless" (self: ^Cache($K, $V, $S, $T), key: u32, value: u32) {
	CACHE_BITS :: u32(intrinsics.constant_log2(S))
	index := int(key) & (S - 1)
	packed := ((key >> CACHE_BITS) << u32(V)) | value
	atomic_storage_set(&self.values[index], packed)
}
