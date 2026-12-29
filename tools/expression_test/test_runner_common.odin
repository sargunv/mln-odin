package mln_tools_expression_test

import "core:c/libc"
import "core:math"

import mln_style "mln:style"
import "mln:support"

@(private = "file", require_results)
numeric_value :: proc(value: ^mln_style.Feature_Value) -> (number: f64, ok: bool) {
	#partial switch t in value {
	case u64:
		return f64(t), true
	case i64:
		return f64(t), true
	case f64:
		return t, true
	}
	return 0, false
}

@(private = "file", require_results)
strip_number :: proc(num: f64) -> f64 {
	decimal_sig_figs :: 6.0
	if num == 0.0 {
		return num
	}

	e := decimal_sig_figs - support.ceil(libc.log10(abs(num)))
	multiplier := math.pow(f64(10.0), support.max_num(e, 0.0))

	// We strip precision twice in a row here to avoid cases where stripping
	// an already stripped number will modify its value due to bad floating
	// point precision luck, eg
	// `Math.floor(8.16598 * 100000) / 100000` -> 8.16597
	first_strip := support.floor(num * multiplier) / multiplier
	return support.floor(first_strip * multiplier) / multiplier
}

// `value` with its numbers truncated to 6 significant figures, as the
// suite's expected outputs hold them, so that results compare with them.
// Returns memory from `allocator`; free it with
// `mln_style.feature_value_destroy`.
@(private, require_results)
strip_precision :: proc(value: ^mln_style.Feature_Value, allocator := context.allocator) -> mln_style.Feature_Value {
	if num, ok := numeric_value(value); ok {
		return strip_number(num)
	}
	#partial switch &v in value {
	case [dynamic]mln_style.Feature_Value:
		array := make([dynamic]mln_style.Feature_Value, 0, len(v), allocator)
		for &item in v {
			append(&array, strip_precision(&item, allocator))
		}
		return array
	case ^mln_style.Value_Object:
		object := value_object_make(allocator)
		it := mln_style.sorted_map_iter(v)
		for key, member in mln_style.sorted_map_iter_next(&it) {
			value_object_set(&object, key, strip_precision(member, allocator))
		}
		return mln_style.feature_value_from_object(object, allocator)
	}
	return mln_style.feature_value_clone(value, allocator)
}

@(private = "file", require_results)
kind :: proc(v: ^mln_style.Feature_Value) -> int {
	switch _ in v {
	case mln_style.Feature_Value_Null:
		return 0
	case bool:
		return 1
	case u64:
		return 2
	case i64:
		return 3
	case f64:
		return 4
	case string:
		return 5
	case [dynamic]mln_style.Feature_Value:
		return 6
	case ^mln_style.Value_Object:
		return 7
	}
	return 0
}

@(private, require_results)
deep_equal :: proc(a, b: ^mln_style.Feature_Value) -> bool {
	anum, a_numeric := numeric_value(a)
	bnum, b_numeric := numeric_value(b)
	if a_numeric && b_numeric {
		a_double, b_double := mln_style.Feature_Value(anum), mln_style.Feature_Value(bnum)
		// Numbers strip to numbers, which own nothing.
		a_stripped, b_stripped := strip_precision(&a_double), strip_precision(&b_double)
		return mln_style.feature_value_equal(&a_stripped, &b_stripped)
	}

	if kind(a) != kind(b) {
		return false
	}

	avec, a_is_array := &a.([dynamic]mln_style.Feature_Value)
	bvec, b_is_array := &b.([dynamic]mln_style.Feature_Value)
	if a_is_array && b_is_array {
		if len(avec) != len(bvec) {
			return false
		}
		for &x, i in avec {
			deep_equal(&x, &bvec[i]) or_return
		}
		return true
	}

	amap, a_is_object := a.(^mln_style.Value_Object)
	bmap, b_is_object := b.(^mln_style.Value_Object)
	if a_is_object && b_is_object {
		if mln_style.sorted_map_len(amap) != mln_style.sorted_map_len(bmap) {
			return false
		}
		it := mln_style.sorted_map_iter(amap)
		for k, v in mln_style.sorted_map_iter_next(&it) {
			other := mln_style.sorted_map_get(bmap, k) or_return
			deep_equal(v, other) or_return
		}
		return true
	}

	return mln_style.feature_value_equal(a, b)
}

// How far a color channel in [0, 1] may be from the fixture's. The fixtures
// hold f64 results truncated to 6 significant figures; mln-rs converts Lab and
// Oklab colors in f32, so a channel can land a couple of 1e-6 away and truncate
// to a different 6th digit. A difference of one 8-bit step, 1/255, is far
// outside the tolerance.
@(private)
COLOR_CHANNEL_TOLERANCE :: f64(1e-5)

// `deep_equal` for an output of a color or colorArray expression, except that
// numeric channels within `COLOR_CHANNEL_TOLERANCE` of each other are equal.
@(private, require_results)
color_output_equal :: proc(a, b: ^mln_style.Feature_Value) -> bool {
	x, x_numeric := numeric_value(a)
	y, y_numeric := numeric_value(b)
	if x_numeric && y_numeric {
		return deep_equal(a, b) || abs(x - y) <= COLOR_CHANNEL_TOLERANCE
	}
	avec, a_is_array := &a.([dynamic]mln_style.Feature_Value)
	bvec, b_is_array := &b.([dynamic]mln_style.Feature_Value)
	if a_is_array && b_is_array {
		if len(avec) != len(bvec) {
			return false
		}
		for &item, i in avec {
			color_output_equal(&item, &bvec[i]) or_return
		}
		return true
	}
	amap, a_is_object := a.(^mln_style.Value_Object)
	bmap, b_is_object := b.(^mln_style.Value_Object)
	if a_is_object && b_is_object {
		if mln_style.sorted_map_len(amap) != mln_style.sorted_map_len(bmap) {
			return false
		}
		it := mln_style.sorted_map_iter(amap)
		for k, v in mln_style.sorted_map_iter_next(&it) {
			other := mln_style.sorted_map_get(bmap, k) or_return
			color_output_equal(v, other) or_return
		}
		return true
	}
	return deep_equal(a, b)
}

// `deep_equal` of two optional values: nil is equal to nil only.
@(private, require_results)
deep_equal_opt :: proc(a, b: ^mln_style.Feature_Value) -> bool {
	if a == nil || b == nil {
		return a == b
	}
	return deep_equal(a, b)
}
