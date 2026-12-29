package mln_plugins_image_process

import "base:runtime"
import "core:slice"
import "core:strings"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// An image-process layer's `org.maplibre.mlnrs.plugin:source-target` member name.
@(private)
SOURCE_MEMBER :: "org.maplibre.mlnrs.plugin:source-target"

// An image-process layer's `org.maplibre.mlnrs.plugin:operations` member name.
@(private)
OPERATIONS_MEMBER :: "org.maplibre.mlnrs.plugin:operations"

// The most stops a `ramp` operation accepts.
@(private)
MAX_RAMP_STOPS :: int(8)

// The name of a shared target that a layer reads. Free it with
// `target_name_destroy`.
@(private)
Target_Name :: struct {
	name:      string, // Owned.
	allocator: runtime.Allocator, // `name`'s.
}

@(private)
target_name_destroy :: proc(target: ^Target_Name) {
	delete(target.name, target.allocator)
	target^ = {}
}

@(private, require_results)
target_name_equal :: proc(a, b: ^Target_Name) -> bool {
	return a.name == b.name
}

// What an image-process layer does to what it reads, in order. The zero value
// does nothing; free it with `operations_destroy`.
@(private)
Operations :: struct {
	// Owned: what the operations own is from the array's allocator too.
	steps: [dynamic]Operation,
}

@(private)
operations_destroy :: proc(operations: ^Operations) {
	support.destroy_list(&operations.steps, operation_destroy, operations.steps.allocator)
	operations^ = {}
}

// The coordinate system and scale of a `noise` lattice.
@(private)
Noise_Anchor :: union #no_nil {
	// Map coordinates, fading between octaves at consecutive integer zooms.
	Noise_Anchor_Adaptive,
	// Map coordinates, with feature size in logical pixels at `reference_zoom`.
	Noise_Anchor_Map,
	// Logical pixels from the viewport's top-left corner.
	Noise_Anchor_Viewport,
}
@(private)
Noise_Anchor_Adaptive :: struct {}
@(private)
Noise_Anchor_Map :: struct {
	reference_zoom: f64,
}
@(private)
Noise_Anchor_Viewport :: struct {}

// One `(coverage, color)` stop in a `ramp` operation.
@(private)
Ramp_Stop :: struct {
	at:    mln_plugin.Compiled_Expr(f32), // Owned.
	color: mln_plugin.Compiled_Expr(mln_plugin.Color), // Owned.
}

@(private)
ramp_stop_destroy :: proc(stop: ^Ramp_Stop) {
	mln_plugin.compiled_expr_destroy(&stop.at)
	mln_plugin.compiled_expr_destroy(&stop.color)
	stop^ = {}
}

// The shape of a `gradient` operation.
@(private)
Gradient_Kind :: union #no_nil {
	Gradient_Kind_Linear,
	Gradient_Kind_Radial,
}
// Along `angle` degrees clockwise from top to bottom through `center`,
// running 0 to 1 over `length` logical pixels (or the view corner to
// corner along `angle` when omitted).
@(private)
Gradient_Kind_Linear :: struct {
	angle:  mln_plugin.Compiled_Expr(f32), // Owned.
	center: mln_plugin.Compiled_Expr([2]f32), // Owned.
	length: Maybe(mln_plugin.Compiled_Expr(f32)), // Owned.
}
// Outward from `center`, reaching 1 at `radius` logical pixels (or the
// farthest view corner when omitted).
@(private)
Gradient_Kind_Radial :: struct {
	center: mln_plugin.Compiled_Expr([2]f32), // Owned.
	radius: Maybe(mln_plugin.Compiled_Expr(f32)), // Owned.
}

@(private)
gradient_kind_destroy :: proc(kind: ^Gradient_Kind) {
	switch &k in kind {
	case Gradient_Kind_Linear:
		mln_plugin.compiled_expr_destroy(&k.angle)
		mln_plugin.compiled_expr_destroy(&k.center)
		if length, ok := &k.length.?; ok {
			mln_plugin.compiled_expr_destroy(length)
		}
	case Gradient_Kind_Radial:
		mln_plugin.compiled_expr_destroy(&k.center)
		if radius, ok := &k.radius.?; ok {
			mln_plugin.compiled_expr_destroy(radius)
		}
	}
	kind^ = {}
}

// One of an image-process layer's operations, on premultiplied colors,
// whose alpha is their coverage. Sizes and offsets are logical pixels;
// numbers, colors, and 2D vectors may follow the zoom and camera.
//
// A value tree whose memory comes from one allocator, which
// `operation_destroy` takes.
@(private)
Operation :: union #no_nil {
	Operation_Blur,
	Operation_Noise,
	Operation_Threshold,
	Operation_Invert,
	Operation_Sharpen,
	Operation_High_Pass,
	Operation_Convolve,
	Operation_Offset,
	Operation_Dilate,
	Operation_Erode,
	Operation_Combine,
	Operation_Opacity,
	Operation_Color,
	Operation_Luminance,
	Operation_Ramp,
	Operation_Gradient,
	Operation_Bands,
}
// A Gaussian blur whose standard deviation is `size` logical pixels.
@(private)
Operation_Blur :: struct {
	size: mln_plugin.Compiled_Expr(f32), // Owned.
}
// Perturbs coverage by up to `amount` (0–1) of gradient noise with
// features `size` logical pixels across, drifting at `speed` logical
// pixels per second when positive.
@(private)
Operation_Noise :: struct {
	size:   mln_plugin.Compiled_Expr(f32), // Owned.
	amount: mln_plugin.Compiled_Expr(f32), // Owned.
	speed:  mln_plugin.Compiled_Expr(f32), // Owned.
	anchor: Noise_Anchor,
}
// Coverage above `cutoff`, from 0 to 1, made whole and below it none,
// antialiased over an edge centered on the cutoff.
@(private)
Operation_Threshold :: struct {
	cutoff: mln_plugin.Compiled_Expr(f32), // Owned.
}
// Coverage becomes its absence (`1 - a`).
@(private)
Operation_Invert :: struct {}
// Unsharp mask: pushes each pixel `amount` away from its Gaussian blur
// of standard deviation `size`.
@(private)
Operation_Sharpen :: struct {
	size:   mln_plugin.Compiled_Expr(f32), // Owned.
	amount: mln_plugin.Compiled_Expr(f32), // Owned.
}
// Coverage beyond its Gaussian blur of standard deviation `size`:
// highlights the band inside an edge.
@(private)
Operation_High_Pass :: struct {
	size: mln_plugin.Compiled_Expr(f32), // Owned.
}
// Square convolution of 3×3, 5×5, or 7×7 weights, row by row.
@(private)
Operation_Convolve :: struct {
	kernel: [dynamic]f32, // Owned.
}
// Shifts the image by `translate` logical pixels, right and down.
@(private)
Operation_Offset :: struct {
	translate: mln_plugin.Compiled_Expr([2]f32), // Owned.
}
// Separable square morphological dilation of radius `size` logical pixels.
@(private)
Operation_Dilate :: struct {
	size: mln_plugin.Compiled_Expr(f32), // Owned.
}
// Separable square morphological erosion of radius `size` logical pixels.
@(private)
Operation_Erode :: struct {
	size: mln_plugin.Compiled_Expr(f32), // Owned.
}
// The image put together with the shared target `target`'s, as `mode`
// says.
@(private)
Operation_Combine :: struct {
	target: string, // Owned.
	mode:   Combine,
}
// Coverage scaled by `value`, from 0 to 1.
@(private)
Operation_Opacity :: struct {
	value: mln_plugin.Compiled_Expr(f32), // Owned.
}
// Every pixel painted `color`, its coverage kept.
@(private)
Operation_Color :: struct {
	color: mln_plugin.Compiled_Expr(mln_plugin.Color), // Owned.
}
// Coverage from Rec.709 luminance, painted white.
@(private)
Operation_Luminance :: struct {}
// Coverage mapped through ordered `(coverage, color)` stops.
@(private)
Operation_Ramp :: struct {
	stops: [dynamic]Ramp_Stop, // Owned.
}
// Replaces coverage with a viewport-space linear or radial gradient.
@(private)
Operation_Gradient :: struct {
	kind: Gradient_Kind, // Owned.
}
// Turns coverage into `count` antialiased stripes of duty cycle `width`.
@(private)
Operation_Bands :: struct {
	count: mln_plugin.Compiled_Expr(f32), // Owned.
	width: mln_plugin.Compiled_Expr(f32), // Owned.
}

// Frees what the operation owns, which was built from `allocator`.
@(private)
operation_destroy :: proc(operation: ^Operation, allocator := context.allocator) {
	switch &op in operation {
	case Operation_Blur:
		mln_plugin.compiled_expr_destroy(&op.size)
	case Operation_Noise:
		mln_plugin.compiled_expr_destroy(&op.size)
		mln_plugin.compiled_expr_destroy(&op.amount)
		mln_plugin.compiled_expr_destroy(&op.speed)
	case Operation_Threshold:
		mln_plugin.compiled_expr_destroy(&op.cutoff)
	case Operation_Invert:
	case Operation_Sharpen:
		mln_plugin.compiled_expr_destroy(&op.size)
		mln_plugin.compiled_expr_destroy(&op.amount)
	case Operation_High_Pass:
		mln_plugin.compiled_expr_destroy(&op.size)
	case Operation_Convolve:
		delete(op.kernel)
	case Operation_Offset:
		mln_plugin.compiled_expr_destroy(&op.translate)
	case Operation_Dilate:
		mln_plugin.compiled_expr_destroy(&op.size)
	case Operation_Erode:
		mln_plugin.compiled_expr_destroy(&op.size)
	case Operation_Combine:
		delete(op.target, allocator)
	case Operation_Opacity:
		mln_plugin.compiled_expr_destroy(&op.value)
	case Operation_Color:
		mln_plugin.compiled_expr_destroy(&op.color)
	case Operation_Luminance:
	case Operation_Ramp:
		support.destroy_list(&op.stops, ramp_stop_destroy)
	case Operation_Gradient:
		gradient_kind_destroy(&op.kind)
	case Operation_Bands:
		mln_plugin.compiled_expr_destroy(&op.count)
		mln_plugin.compiled_expr_destroy(&op.width)
	}
	operation^ = {}
}

// How `Operation_Combine` puts another target's image with the one it
// processes. The shaders know each by its index.
@(private)
Combine :: enum u8 {
	// Only where the other covers: a mask.
	Multiply,
	// Only where the other doesn't: a cut-out.
	Subtract,
	// Each channel's more of the two.
	Max,
	// Each channel's less of the two.
	Min,
	// The other drawn over it.
	Over,
	// The other drawn beneath it.
	Under,
}

// The mode that a `combine` operation's `text` names.
@(private = "file")
combine_from_name :: proc(text: string) -> (mode: Combine, ok: bool) {
	switch text {
	case "multiply":
		return .Multiply, true
	case "subtract":
		return .Subtract, true
	case "max":
		return .Max, true
	case "min":
		return .Min, true
	case "over":
		return .Over, true
	case "under":
		return .Under, true
	}
	return {}, false
}

@(private)
Source_Member :: struct {}

// The type of `Source_Member`, which `register` adds.
@(private, rodata)
source_member_type := mln_plugin.Style_Member_Type(Source_Member) {
	name  = SOURCE_MEMBER,
	place = source_member_place,
	parse = source_member_parse,
}

@(private = "file")
source_member_place :: proc(member: ^Source_Member) -> mln_plugin.Member_Place {
	return .Layer
}

// Returns a `Target_Name` erased in memory from `allocator`; free with
// `support.erased_destroy`.
@(private = "file")
source_member_parse :: proc(
	member: ^Source_Member,
	json_: string,
	cx: ^mln_plugin.Expr_Compile_Cx,
	allocator: runtime.Allocator,
) -> (
	value: support.Erased,
	err: mln_plugin.Error,
) {
	document := parse_json(json_, context.temp_allocator) or_return
	id := name(&document, allocator) or_return
	return support.erased_make(Target_Name{name = id, allocator = allocator}, target_name_destroy, allocator), nil
}

@(private)
Operations_Member :: struct {}

// The type of `Operations_Member`, which `register` adds.
@(private, rodata)
operations_member_type := mln_plugin.Style_Member_Type(Operations_Member) {
	name  = OPERATIONS_MEMBER,
	place = operations_member_place,
	parse = operations_member_parse,
}

@(private = "file")
operations_member_place :: proc(member: ^Operations_Member) -> mln_plugin.Member_Place {
	return .Layer
}

// Returns an `Operations` erased in memory from `allocator`; free with
// `support.erased_destroy`.
@(private = "file")
operations_member_parse :: proc(
	member: ^Operations_Member,
	json_: string,
	cx: ^mln_plugin.Expr_Compile_Cx,
	allocator: runtime.Allocator,
) -> (
	value: support.Erased,
	err: mln_plugin.Error,
) {
	document := parse_json(json_, context.temp_allocator) or_return
	operations := parse_operations(&document, cx, allocator) or_return
	return support.erased_make(operations, operations_destroy, allocator), nil
}

// Returns memory from `allocator`; free with `serde_json.value_destroy`.
@(private = "file")
parse_json :: proc(json_: string, allocator := context.allocator) -> (value: serde_json.Value, err: mln_plugin.Error) {
	json_err: serde_json.Error
	value, json_err = serde_json.from_str(json_, allocator)
	if json_err != nil {
		return nil, mln_plugin.error_invalid_argumentf("invalid JSON: %s", serde_json.error_text(json_err))
	}
	return value, nil
}

// The target's id that `value` holds: a copy from `allocator`.
@(private = "file")
name :: proc(value: ^serde_json.Value, allocator := context.allocator) -> (id: string, err: mln_plugin.Error) {
	text, ok := serde_json.value_as_str(value^)
	if !ok {
		return "", mln_plugin.error_invalid_argument("expected a target's id")
	}
	return strings.clone(text, allocator), nil
}

// Fails on a member of the object `object` that isn't among `members`.
@(private = "file")
only :: proc(object: ^serde_json.Object, members: []string) -> (err: mln_plugin.Error) {
	for member in object {
		if !slice.contains(members, member.key) {
			return mln_plugin.error_invalid_argumentf("no member \"%s\"", member.key)
		}
	}
	return nil
}

// Returns memory from `allocator`; free with `operations_destroy`.
@(private = "file")
parse_operations :: proc(
	value: ^serde_json.Value,
	cx: ^mln_plugin.Expr_Compile_Cx,
	allocator := context.allocator,
) -> (
	operations: Operations,
	err: mln_plugin.Error,
) {
	items, ok := &value.(serde_json.Array)
	if !ok {
		return {}, mln_plugin.error_invalid_argument("expected an array of operations")
	}
	list := Operations{make([dynamic]Operation, 0, len(items), allocator)}
	for &item, i in items {
		operation, operation_err := parse_operation(&item, cx, allocator)
		if operation_err != nil {
			operations_destroy(&list)
			return {}, mln_plugin.error_invalid_argumentf("[%d]: %s", i, operation_err.message)
		}
		append(&list.steps, operation)
	}
	return list, nil
}

// Compiles the expression that `field` holds with `compile`, one of the
// `mln_plugin.expr_compile_cx_compile_*`. Free the result with
// `mln_plugin.compiled_expr_destroy`.
@(private = "file")
compile_value :: proc(
	value: ^serde_json.Value,
	field: string,
	cx: ^mln_plugin.Expr_Compile_Cx,
	compile: proc(cx: ^mln_plugin.Expr_Compile_Cx, json_: string) -> (mln_plugin.Compiled_Expr($T), mln_plugin.Error),
) -> (
	expr: mln_plugin.Compiled_Expr(T),
	err: mln_plugin.Error,
) {
	json_ := serde_json.to_string(value^, context.temp_allocator)
	expr, err = compile(cx, json_)
	if err != nil {
		return {}, mln_plugin.error_invalid_argumentf("%s: %s", field, err.message)
	}
	return expr, nil
}

// `compile_value` of the member `field` of `object`, when it has one that
// isn't null.
@(private = "file")
compile_param :: proc(
	object: ^serde_json.Object,
	field: string,
	cx: ^mln_plugin.Expr_Compile_Cx,
	compile: proc(cx: ^mln_plugin.Expr_Compile_Cx, json_: string) -> (mln_plugin.Compiled_Expr($T), mln_plugin.Error),
) -> (
	expr: mln_plugin.Compiled_Expr(T),
	ok: bool,
	err: mln_plugin.Error,
) {
	member := serde_json.object_member(object, field)
	if member == nil || serde_json.value_is_null(member^) {
		return {}, false, nil
	}
	expr = compile_value(member, field, cx, compile) or_return
	return expr, true, nil
}

// Returns memory from `allocator`.
@(private = "file")
parse_kernel :: proc(
	object: ^serde_json.Object,
	allocator := context.allocator,
) -> (
	weights: [dynamic]f32,
	err: mln_plugin.Error,
) {
	raw := serde_json.object_member(object, "kernel")
	if raw == nil {
		return nil, mln_plugin.error_invalid_argument("expected a kernel")
	}
	items, ok := &raw.(serde_json.Array)
	if !ok {
		return nil, mln_plugin.error_invalid_argument("kernel: expected an array of weights")
	}
	list := make([dynamic]f32, 0, len(items), allocator)
	defer if err != nil {
		delete(list)
	}
	for item, i in items {
		number, is_number := serde_json.value_as_f64(item)
		if !is_number {
			return nil, mln_plugin.error_invalid_argumentf("kernel: [%d]: expected a number", i)
		}
		weight := f32(number)
		if !support.is_finite(weight) {
			return nil, mln_plugin.error_invalid_argumentf("kernel: [%d]: expected a finite number", i)
		}
		append(&list, weight)
	}
	switch len(list) {
	case 9, 25, 49:
	case:
		return nil, mln_plugin.error_invalid_argumentf(
			"kernel: expected 9, 25, or 49 weights (3x3, 5x5, or 7x7), got %d",
			len(list),
		)
	}
	return list, nil
}

// Free the result with `ramp_stop_destroy`.
@(private = "file")
parse_ramp_stop :: proc(
	value: ^serde_json.Value,
	cx: ^mln_plugin.Expr_Compile_Cx,
) -> (
	stop: Ramp_Stop,
	err: mln_plugin.Error,
) {
	pair, ok := &value.(serde_json.Array)
	if !ok || len(pair) != 2 {
		return {}, mln_plugin.error_invalid_argument("expected a [coverage, color] pair")
	}
	at := compile_value(&pair[0], "coverage", cx, mln_plugin.expr_compile_cx_compile_f32) or_return
	defer if err != nil {
		mln_plugin.compiled_expr_destroy(&at)
	}
	color := compile_value(&pair[1], "color", cx, mln_plugin.expr_compile_cx_compile_color) or_return
	return {at, color}, nil
}

// Returns memory from `allocator`; free each stop with `ramp_stop_destroy`.
@(private = "file")
parse_ramp_stops :: proc(
	object: ^serde_json.Object,
	cx: ^mln_plugin.Expr_Compile_Cx,
	allocator := context.allocator,
) -> (
	stops: [dynamic]Ramp_Stop,
	err: mln_plugin.Error,
) {
	raw := serde_json.object_member(object, "stops")
	if raw == nil {
		return nil, mln_plugin.error_invalid_argument("expected stops")
	}
	items, ok := &raw.(serde_json.Array)
	if !ok {
		return nil, mln_plugin.error_invalid_argument("stops: expected an array of stops")
	}
	list := make([dynamic]Ramp_Stop, 0, len(items), allocator)
	defer if err != nil {
		support.destroy_list(&list, ramp_stop_destroy)
	}
	for &item, i in items {
		stop, stop_err := parse_ramp_stop(&item, cx)
		if stop_err != nil {
			return nil, mln_plugin.error_invalid_argumentf("stops: [%d]: %s", i, stop_err.message)
		}
		append(&list, stop)
	}
	if len(list) == 0 || len(list) > MAX_RAMP_STOPS {
		return nil, mln_plugin.error_invalid_argumentf(
			"stops: expected 1 to %d stops, got %d",
			MAX_RAMP_STOPS,
			len(list),
		)
	}
	return list, nil
}

// Free the result with `gradient_kind_destroy`.
@(private = "file")
parse_gradient :: proc(
	object: ^serde_json.Object,
	cx: ^mln_plugin.Expr_Compile_Cx,
) -> (
	kind: Gradient_Kind,
	err: mln_plugin.Error,
) {
	kind_text := "linear"
	if value := serde_json.object_get(object^, "kind") or_else nil; value != nil {
		kind_text = value.(string) or_else ""
	}
	switch kind_text {
	case "linear":
		only(object, {"type", "kind", "angle", "center", "length"}) or_return
		linear: Gradient_Kind_Linear
		defer if err != nil {
			mln_plugin.compiled_expr_destroy(&linear.center)
			mln_plugin.compiled_expr_destroy(&linear.angle)
		}
		angle, has_angle := compile_param(object, "angle", cx, mln_plugin.expr_compile_cx_compile_f32) or_return
		linear.angle = angle if has_angle else mln_plugin.compiled_expr_constant(f32(0.0))
		center, has_center := compile_param(object, "center", cx, mln_plugin.expr_compile_cx_compile_vec2) or_return
		linear.center = center if has_center else mln_plugin.compiled_expr_constant([2]f32{})
		if length, ok := compile_param(object, "length", cx, mln_plugin.expr_compile_cx_compile_f32) or_return; ok {
			linear.length = length
		}
		return linear, nil
	case "radial":
		only(object, {"type", "kind", "center", "radius"}) or_return
		radial: Gradient_Kind_Radial
		defer if err != nil {
			mln_plugin.compiled_expr_destroy(&radial.center)
		}
		center, has_center := compile_param(object, "center", cx, mln_plugin.expr_compile_cx_compile_vec2) or_return
		radial.center = center if has_center else mln_plugin.compiled_expr_constant([2]f32{})
		if radius, ok := compile_param(object, "radius", cx, mln_plugin.expr_compile_cx_compile_f32) or_return; ok {
			radial.radius = radius
		}
		return radial, nil
	}
	return {}, mln_plugin.error_invalid_argument(`expected a kind of "linear" or "radial"`)
}

@(private = "file")
parse_noise_anchor :: proc(object: ^serde_json.Object) -> (anchor: Noise_Anchor, err: mln_plugin.Error) {
	kind := "adaptive"
	if value := serde_json.object_get(object^, "anchor") or_else nil; value != nil {
		kind = value.(string) or_else ""
	}
	switch kind {
	case "adaptive":
		if (serde_json.object_get(object^, "reference-zoom") or_else nil) != nil {
			return {}, mln_plugin.error_invalid_argument(`reference-zoom is only valid when anchor is "map"`)
		}
		return Noise_Anchor_Adaptive{}, nil
	case "viewport":
		if (serde_json.object_get(object^, "reference-zoom") or_else nil) != nil {
			return {}, mln_plugin.error_invalid_argument(`reference-zoom is only valid when anchor is "map"`)
		}
		return Noise_Anchor_Viewport{}, nil
	case "map":
		raw := serde_json.object_get(object^, "reference-zoom") or_else nil
		if raw == nil {
			return {}, mln_plugin.error_invalid_argument(`expected a reference-zoom when anchor is "map"`)
		}
		reference_zoom, ok := serde_json.value_as_f64(raw)
		if !ok || !support.is_finite(reference_zoom) {
			return {}, mln_plugin.error_invalid_argument("reference-zoom: expected a finite number")
		}
		return Noise_Anchor_Map{reference_zoom = reference_zoom}, nil
	}
	return {}, mln_plugin.error_invalid_argument(`expected an anchor of "adaptive", "map", or "viewport"`)
}

// Returns memory from `allocator`; free with `operation_destroy`.
@(private = "file")
parse_operation :: proc(
	value: ^serde_json.Value,
	cx: ^mln_plugin.Expr_Compile_Cx,
	allocator := context.allocator,
) -> (
	operation: Operation,
	err: mln_plugin.Error,
) {
	// A number that has to be there: `missing` is the error of one that isn't.
	required_f32 :: proc(
		object: ^serde_json.Object,
		field: string,
		missing: string,
		cx: ^mln_plugin.Expr_Compile_Cx,
	) -> (
		expr: mln_plugin.Compiled_Expr(f32),
		err: mln_plugin.Error,
	) {
		value, ok := compile_param(object, field, cx, mln_plugin.expr_compile_cx_compile_f32) or_return
		if !ok {
			return {}, mln_plugin.error_invalid_argument(missing)
		}
		return value, nil
	}
	// A number that is `default` when it isn't there.
	f32_or :: proc(
		object: ^serde_json.Object,
		field: string,
		default: f32,
		cx: ^mln_plugin.Expr_Compile_Cx,
	) -> (
		expr: mln_plugin.Compiled_Expr(f32),
		err: mln_plugin.Error,
	) {
		value, ok := compile_param(object, field, cx, mln_plugin.expr_compile_cx_compile_f32) or_return
		return value if ok else mln_plugin.compiled_expr_constant(default), nil
	}

	object, is_object := &value.(serde_json.Object)
	if !is_object {
		return {}, mln_plugin.error_invalid_argument("expected an operation's type")
	}
	kind, has_kind := serde_json.value_as_str(serde_json.object_get(object^, "type") or_else nil)
	if !has_kind {
		return {}, mln_plugin.error_invalid_argument("expected an operation's type")
	}
	switch kind {
	case "blur":
		only(object, {"type", "size"}) or_return
		size := required_f32(object, "size", "expected a size", cx) or_return
		return Operation_Blur{size = size}, nil
	case "noise":
		only(object, {"type", "size", "amount", "speed", "anchor", "reference-zoom"}) or_return
		noise: Operation_Noise
		defer if err != nil {
			mln_plugin.compiled_expr_destroy(&noise.speed)
			mln_plugin.compiled_expr_destroy(&noise.amount)
			mln_plugin.compiled_expr_destroy(&noise.size)
		}
		noise.size = required_f32(object, "size", "expected a size", cx) or_return
		noise.amount = required_f32(object, "amount", "expected an amount", cx) or_return
		noise.speed = f32_or(object, "speed", 0.0, cx) or_return
		noise.anchor = parse_noise_anchor(object) or_return
		return noise, nil
	case "threshold":
		only(object, {"type", "cutoff"}) or_return
		cutoff := f32_or(object, "cutoff", 0.5, cx) or_return
		return Operation_Threshold{cutoff = cutoff}, nil
	case "invert":
		only(object, {"type"}) or_return
		return Operation_Invert{}, nil
	case "sharpen":
		only(object, {"type", "size", "amount"}) or_return
		sharpen: Operation_Sharpen
		defer if err != nil {
			mln_plugin.compiled_expr_destroy(&sharpen.size)
		}
		sharpen.size = required_f32(object, "size", "expected a size", cx) or_return
		sharpen.amount = f32_or(object, "amount", 1.0, cx) or_return
		return sharpen, nil
	case "high-pass":
		only(object, {"type", "size"}) or_return
		size := required_f32(object, "size", "expected a size", cx) or_return
		return Operation_High_Pass{size = size}, nil
	case "convolve":
		only(object, {"type", "kernel"}) or_return
		kernel := parse_kernel(object, allocator) or_return
		return Operation_Convolve{kernel = kernel}, nil
	case "offset":
		only(object, {"type", "translate"}) or_return
		translate, ok := compile_param(object, "translate", cx, mln_plugin.expr_compile_cx_compile_vec2) or_return
		if !ok {
			return {}, mln_plugin.error_invalid_argument("expected a translate")
		}
		return Operation_Offset{translate = translate}, nil
	case "dilate":
		only(object, {"type", "size"}) or_return
		size := required_f32(object, "size", "expected a size", cx) or_return
		return Operation_Dilate{size = size}, nil
	case "erode":
		only(object, {"type", "size"}) or_return
		size := required_f32(object, "size", "expected a size", cx) or_return
		return Operation_Erode{size = size}, nil
	case "combine":
		only(object, {"type", "target", "mode"}) or_return
		target_member := serde_json.object_member(object, "target")
		if target_member == nil {
			return {}, mln_plugin.error_invalid_argument("expected a target")
		}
		target := name(target_member, allocator) or_return
		mode := Combine.Multiply
		if mode_member := serde_json.object_get(object^, "mode") or_else nil; mode_member != nil {
			text, _ := serde_json.value_as_str(mode_member)
			known: bool
			mode, known = combine_from_name(text)
			if !known {
				delete(target, allocator)
				return {}, mln_plugin.error_invalid_argument("expected a mode of multiply, subtract, max, min, over or under")
			}
		}
		return Operation_Combine{target = target, mode = mode}, nil
	case "opacity":
		only(object, {"type", "value"}) or_return
		opacity := required_f32(object, "value", "expected a value", cx) or_return
		return Operation_Opacity{value = opacity}, nil
	case "color":
		only(object, {"type", "color"}) or_return
		color, ok := compile_param(object, "color", cx, mln_plugin.expr_compile_cx_compile_color) or_return
		if !ok {
			return {}, mln_plugin.error_invalid_argument("expected a color")
		}
		return Operation_Color{color = color}, nil
	case "luminance":
		only(object, {"type"}) or_return
		return Operation_Luminance{}, nil
	case "ramp":
		only(object, {"type", "stops"}) or_return
		stops := parse_ramp_stops(object, cx, allocator) or_return
		return Operation_Ramp{stops = stops}, nil
	case "gradient":
		gradient := parse_gradient(object, cx) or_return
		return Operation_Gradient{kind = gradient}, nil
	case "bands":
		only(object, {"type", "count", "width"}) or_return
		bands: Operation_Bands
		defer if err != nil {
			mln_plugin.compiled_expr_destroy(&bands.count)
		}
		bands.count = required_f32(object, "count", "expected a count", cx) or_return
		bands.width = f32_or(object, "width", 0.5, cx) or_return
		return bands, nil
	}
	return {}, mln_plugin.error_invalid_argumentf("no operation \"%s\": expected blur, noise, threshold, invert, sharpen, high-pass, convolve, offset, dilate, erode, combine, opacity, color, luminance, ramp, gradient, or bands", kind)
}
