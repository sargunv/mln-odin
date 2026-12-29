package mln_ffi_c

import "core:math"
import "core:mem"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// The versioning rules of the headers' structs: a leading `size` that says
// how much of the struct the caller knows, `fields` bits that say which
// option members are set, and enum values from a closed range.

// The headers' structs that start with a `uint32_t size` are those that
// abi_known_generated.odin's `versioned_name` takes, so a proc below that takes
// a pointer compiles for them alone. The smallest `size` that a caller may
// declare, `first_size`, is the struct's size when the headers first published
// it, which each still has.
//
// Each generic proc passes its type's name and sizes to a non-generic one, so
// the checks and their error formatting compile once rather than once per
// header struct.

// The `size` that the struct at `pointer` declares, checked to be non-null
// and at least `first_size`.
//
// `pointer` is null, or aligned and initialized.
@(private = "file")
declared_size :: proc(pointer: ^u32, name: string, first_size: int) -> (size: int, err: Error) {
	if pointer == nil {
		return 0, error_invalid_argumentf("%s must not be null", name)
	}
	size = int(pointer^)
	if size < first_size {
		return 0, error_invalid_argumentf("%s.size is too small", name)
	}
	return size, nil
}

// Checks a caller's output struct: non-null, of a size that covers its
// first version.
//
// `pointer` is null, or points to a struct whose `size` is initialized.
@(private, require_results)
check_out_size :: proc(pointer: ^$T) -> Error {
	_, err := declared_size((^u32)(pointer), versioned_name(T), size_of(T))
	return err
}

// Copies the first `min(size, length)` bytes of the struct at `source` to
// `target`, where `size` is the one it declares.
//
// `source` is as `declared_size` takes it and readable across the `size` it
// declares, and `target` is writable across `length` bytes and doesn't overlap
// it.
@(private, require_results)
read_prefix :: proc(source: ^u32, name: string, first_size: int, target: [^]u8, length: int) -> Error {
	size := declared_size(source, name, first_size) or_return
	mem.copy_non_overlapping(target, source, min(size, length))
	return nil
}

// Copies a caller's struct some of whose members may be uninitialized: the
// members its `size` covers, with every later byte zero, as a caller compiled
// against older headers expects. Callers read only the fields their masks or
// tags mark as initialized, and never copy the others.
//
// `pointer` is null, or points to a readable struct of the `size` it
// declares, with `size` initialized.
@(private)
read_sized :: proc(pointer: ^$T) -> (value: T, err: Error) {
	read_prefix((^u32)(pointer), versioned_name(T), size_of(T), ([^]u8)(&value), size_of(T)) or_return
	return value, nil
}

// Copies the bytes of `source` after its leading `u32` size, up to
// `min(size, length)`, to the struct at `target`, where `size` is the one
// `target` declares, which stays as it was.
//
// `target` is as `declared_size` takes it and writable across the `size` it
// declares, and `source` is readable across `length` bytes and doesn't overlap
// it. `first_size` and `length` are at least `size_of(u32)`.
@(private, require_results)
write_prefix :: proc(target: ^u32, name: string, first_size: int, source: [^]u8, length: int) -> Error {
	size := declared_size(target, name, first_size) or_return
	skip := size_of(u32)
	mem.copy_non_overlapping(([^]u8)(target)[skip:], source[skip:], min(size, length) - skip)
	return nil
}

// Writes `value` to a caller's struct, as much of it as the caller's `size`
// declares, which stays as the caller set it.
//
// `pointer` is null, or points to a writable struct of the `size` it
// declares, with `size` initialized.
@(private, require_results)
write_sized :: proc(pointer: ^$T, value: ^T) -> Error {
	return write_prefix((^u32)(pointer), versioned_name(T), size_of(T), ([^]u8)(value), size_of(T))
}

// The `fields` bits of an option struct, which say which of its members are set,
// checked to be only bits of `known`. A member whose bit is not set may be
// uninitialized: don't read it.
@(private)
check_fields :: proc(bits_: $S/bit_set[$E;u32], known: S, name: string) -> (fields: S, err: Error) {
	unknown := transmute(u32)(bits_ - known)
	if unknown != 0 {
		return {}, error_invalid_argumentf("%s has unknown bits 0x%x", name, unknown)
	}
	return bits_, nil
}

// Checks that an enum value is one that the headers define: `first` to `last`,
// both included. `E` is the header's enum, or `u32`.
@(private)
enum_value :: proc(
	value: $E,
	first, last: E,
	name: string,
) -> (
	checked: E,
	err: Error,
) where size_of(E) ==
	size_of(u32) {
	if first <= value && value <= last {
		return value, nil
	}
	return {}, error_invalid_argumentf("%s %d is out of range", name, u32(value))
}

// Converts `milliseconds` to a duration of whole nanoseconds: finite, not
// negative, and below `max(u64)` nanoseconds (which the nearest `f64` rounds
// up past). One past `max(time.Duration)`, 292 years, is that maximum.
@(private)
duration_ms :: proc(milliseconds: f64, name: string) -> (duration: time.Duration, err: Error) {
	nanos := milliseconds * 1e6
	// The upper bound also rejects infinity, and both reject NaN.
	if milliseconds >= 0.0 && nanos < f64(max(u64)) {
		return time.Duration(support.saturating_cast(i64, math.round(nanos))), nil
	}
	return 0, error_invalid_argumentf("%s must be finite, not negative, and fit the native duration range", name)
}

// As `duration_ms`, rejecting zero as well.
@(private)
positive_duration_ms :: proc(milliseconds: f64, name: string) -> (duration: time.Duration, err: Error) {
	nanos := milliseconds * 1e6
	// The upper bound also rejects infinity, and both reject NaN.
	if milliseconds > 0.0 && nanos < f64(max(u64)) {
		return time.Duration(support.saturating_cast(i64, math.round(nanos))), nil
	}
	return 0, error_invalid_argumentf("%s must be positive and fit the native duration range", name)
}

// The cubic Bézier curve through `bezier`'s control points, if
// `cubic_bezier_interpolator_make_checked` takes them.
@(private)
unit_bezier :: proc(
	bezier: mln_unit_bezier,
	name: string,
) -> (
	interpolator: mln_style.Cubic_Bezier_Interpolator,
	err: Error,
) {
	curve, ok := mln_style.cubic_bezier_interpolator_make_checked(bezier.x1, bezier.y1, bezier.x2, bezier.y2)
	if !ok {
		return {}, error_invalid_argumentf("%s x values must be within [0, 1] and all values must be finite", name)
	}
	return curve, nil
}

// A straight sRGB color whose channels are finite and in `[0, 1]`.
@(private)
color :: proc(color_: mln_color, name: string) -> (result: mln_style.Color, err: Error) {
	for c in ([4]f32{color_.r, color_.g, color_.b, color_.a}) {
		// False for NaN and the infinities too.
		if !(0.0 <= c && c <= 1.0) {
			return {}, error_invalid_argumentf("%s channels must be finite and within [0, 1]", name)
		}
	}
	return mln_style.color_rgba(color_.r, color_.g, color_.b, color_.a), nil
}
