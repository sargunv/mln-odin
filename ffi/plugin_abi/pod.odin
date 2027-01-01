package mln_ffi_plugin_abi

// The plain structs of `maplibre_plugin_abi.h` and their bytes. Fields are
// written at fixed offsets in little-endian order, so the bytes are the C
// struct's on 32-bit targets (Wasm among them) and 64-bit ones alike.

import "core:encoding/endian"
import "core:math"
import "core:slice"
import "core:strings"

import "mln:support"

// Numbers and arrays of them

@(require_results)
encode_u32 :: proc(value: u32) -> [4]u8 {
	return transmute([4]u8)u32le(value)
}

// The `u32` in exactly four bytes.
decode_u32 :: proc(bytes_: []u8) -> (value: u32, err: Abi_Error) {
	if len(bytes_) != 4 {
		return 0, Abi_Error_Invalid_Pod_Length{expected = 4, actual = len(bytes_)}
	}
	return read_u32(bytes_, 0), nil
}

@(require_results)
encode_u64 :: proc(value: u64) -> [8]u8 {
	return transmute([8]u8)u64le(value)
}

// The `u64` in exactly eight bytes.
decode_u64 :: proc(bytes_: []u8) -> (value: u64, err: Abi_Error) {
	if len(bytes_) != 8 {
		return 0, Abi_Error_Invalid_Pod_Length{expected = 8, actual = len(bytes_)}
	}
	return read_u64(bytes_, 0), nil
}

@(require_results)
encode_i64 :: proc(value: i64) -> [8]u8 {
	return transmute([8]u8)i64le(value)
}

// The `i64` in exactly eight bytes.
decode_i64 :: proc(bytes_: []u8) -> (value: i64, err: Abi_Error) {
	if len(bytes_) != 8 {
		return 0, Abi_Error_Invalid_Pod_Length{expected = 8, actual = len(bytes_)}
	}
	return read_i64(bytes_, 0), nil
}

@(require_results)
encode_f32 :: proc(value: f32) -> [4]u8 {
	return transmute([4]u8)f32le(value)
}

// The `f32` in exactly four bytes.
decode_f32 :: proc(bytes_: []u8) -> (value: f32, err: Abi_Error) {
	if len(bytes_) != 4 {
		return 0, Abi_Error_Invalid_Pod_Length{expected = 4, actual = len(bytes_)}
	}
	return read_f32(bytes_, 0), nil
}

@(require_results)
encode_f32_pair :: proc(a, b: f32) -> [8]u8 {
	out: [8]u8
	write_f32(out[:], 0, a)
	write_f32(out[:], 4, b)
	return out
}

// The two `f32`s in exactly eight bytes.
decode_f32_pair :: proc(bytes_: []u8) -> (a, b: f32, err: Abi_Error) {
	if len(bytes_) != 8 {
		return 0, 0, Abi_Error_Invalid_Pod_Length{expected = 8, actual = len(bytes_)}
	}
	return read_f32(bytes_, 0), read_f32(bytes_, 4), nil
}

// A coordinate pair on the wire, at any address.
@(private = "file")
Wire_F64_Pair :: struct #packed {
	a, b: f64le,
}

// Appends tightly packed `[2]f64` coordinate pairs (latitudes and longitudes,
// or projected points) to `out`.
append_f64_pairs :: proc(out: ^[dynamic]u8, pairs: [][2]f64) {
	start := len(out)
	resize(out, start + len(pairs) * size_of(Wire_F64_Pair))
	for &wire, i in slice.reinterpret([]Wire_F64_Pair, out[start:]) {
		wire = {f64le(pairs[i][0]), f64le(pairs[i][1])}
	}
}

// Reads as many tightly packed coordinate pairs into `out` as both have room
// for, and returns their number.
read_f64_pairs :: proc(bytes_: []u8, out: [][2]f64) -> int {
	wire := slice.reinterpret([]Wire_F64_Pair, bytes_)
	count := min(len(wire), len(out))
	for &pair, i in out[:count] {
		pair = {f64(wire[i].a), f64(wire[i].b)}
	}
	return count
}

// Encodes tightly packed `[2]f64` coordinate pairs. Returns memory from
// `allocator`.
@(require_results)
encode_f64_pairs :: proc(pairs: [][2]f64, allocator := context.allocator) -> [dynamic]u8 {
	out := make([dynamic]u8, 0, len(pairs) * size_of(Wire_F64_Pair), allocator)
	append_f64_pairs(&out, pairs)
	return out
}

// Decodes tightly packed `[2]f64` coordinate pairs. Returns memory from
// `allocator`.
decode_f64_pairs :: proc(bytes_: []u8, allocator := context.allocator) -> (pairs: [dynamic][2]f64, err: Abi_Error) {
	STRIDE :: size_of(Wire_F64_Pair)
	if len(bytes_) % STRIDE != 0 {
		return nil, Abi_Error_Invalid_Payload_Stride{stride = STRIDE, actual = len(bytes_)}
	}
	pairs = make([dynamic][2]f64, len(bytes_) / STRIDE, allocator)
	read_f64_pairs(bytes_, pairs[:])
	return pairs, nil
}

// Encodes tightly packed `[2]i16` tile points. Returns memory from `allocator`.
@(require_results)
encode_i16_pairs :: proc(pairs: [][2]i16, allocator := context.allocator) -> [dynamic]u8 {
	out := make([dynamic]u8, 0, len(pairs) * 4, allocator)
	for pair in pairs {
		a := transmute([2]u8)i16le(pair[0])
		b := transmute([2]u8)i16le(pair[1])
		append(&out, ..a[:])
		append(&out, ..b[:])
	}
	return out
}

// Decodes tightly packed `[2]i16` tile points. Returns memory from `allocator`.
decode_i16_pairs :: proc(bytes_: []u8, allocator := context.allocator) -> (pairs: [dynamic][2]i16, err: Abi_Error) {
	STRIDE :: 4
	if len(bytes_) % STRIDE != 0 {
		return nil, Abi_Error_Invalid_Payload_Stride{stride = STRIDE, actual = len(bytes_)}
	}
	pairs = make([dynamic][2]i16, 0, len(bytes_) / STRIDE, allocator)
	for start := 0; start < len(bytes_); start += STRIDE {
		chunk := bytes_[start:start + STRIDE]
		x := i16(endian.unchecked_get_u16le(chunk[0:2]))
		y := i16(endian.unchecked_get_u16le(chunk[2:4]))
		append(&pairs, [2]i16{x, y})
	}
	return pairs, nil
}

// Encodes a slice of `u16` index values in little-endian order. Returns
// memory from `allocator`.
@(require_results)
encode_u16_slice :: proc(values: []u16, allocator := context.allocator) -> [dynamic]u8 {
	out := make([dynamic]u8, 0, len(values) * 2, allocator)
	for v in values {
		le := transmute([2]u8)u16le(v)
		append(&out, ..le[:])
	}
	return out
}

// Decodes a little-endian `u16` index slice. Returns memory from
// `allocator`.
decode_u16_slice :: proc(bytes_: []u8, allocator := context.allocator) -> (values: [dynamic]u16, err: Abi_Error) {
	STRIDE :: 2
	if len(bytes_) % STRIDE != 0 {
		return nil, Abi_Error_Invalid_Payload_Stride{stride = STRIDE, actual = len(bytes_)}
	}
	values = make([dynamic]u16, 0, len(bytes_) / STRIDE, allocator)
	for start := 0; start < len(bytes_); start += STRIDE {
		chunk := bytes_[start:start + STRIDE]
		append(&values, endian.unchecked_get_u16le(chunk))
	}
	return values, nil
}

// Encodes packed 2D ground frames (`[east_x, east_y, north_x, north_y]` in
// little-endian `f32`, 16 bytes each), writing four NaNs for nil or any
// entry with a non-finite component. Returns memory from `allocator`.
@(require_results)
encode_ground_frames :: proc(frames: []Maybe([4]f32), allocator := context.allocator) -> [dynamic]u8 {
	out := make([dynamic]u8, 0, len(frames) * 16, allocator)
	for frame in frames {
		values := [4]f32 {
			0 ..< 4 = F32_NAN,
		}
		if v, ok := frame.?; ok && support.is_finite(v) {
			values = v
		}
		for value in values {
			le := encode_f32(value)
			append(&out, ..le[:])
		}
	}
	return out
}

// Decodes packed 2D ground frames (`[east_x, east_y, north_x, north_y]` in
// little-endian `f32`, 16 bytes each), treating four NaNs as nil and
// rejecting partially non-finite entries. Returns memory from `allocator`.
decode_ground_frames :: proc(
	bytes_: []u8,
	allocator := context.allocator,
) -> (
	frames: [dynamic]Maybe([4]f32),
	err: Abi_Error,
) {
	STRIDE :: 16
	if len(bytes_) % STRIDE != 0 {
		return nil, Abi_Error_Invalid_Payload_Stride{stride = STRIDE, actual = len(bytes_)}
	}
	frames = make([dynamic]Maybe([4]f32), 0, len(bytes_) / STRIDE, allocator)
	for start := 0; start < len(bytes_); start += STRIDE {
		chunk := bytes_[start:start + STRIDE]
		values := [4]f32{read_f32(chunk, 0), read_f32(chunk, 4), read_f32(chunk, 8), read_f32(chunk, 12)}
		if support.is_finite(values) {
			append(&frames, values)
		} else if all_nan(values) {
			append(&frames, nil)
		} else {
			delete(frames)
			return nil, Abi_Error_Invalid_Value("ground frame has partially non-finite components")
		}
	}
	return frames, nil
}

// The NaN that stands for nil on the wire.
@(private = "file")
F32_NAN :: f32(0h7fc0_0000)

@(private = "file")
all_nan :: proc(values: [4]f32) -> bool {
	for value in values {
		if !math.is_nan(value) {
			return false
		}
	}
	return true
}

// Little-endian fields at an offset

@(private = "file")
read_u32 :: proc(buf: []u8, offset: int) -> u32 {
	return endian.unchecked_get_u32le(buf[offset:offset + 4])
}

@(private = "file")
read_u64 :: proc(buf: []u8, offset: int) -> u64 {
	return endian.unchecked_get_u64le(buf[offset:offset + 8])
}

@(private = "file")
read_i64 :: proc(buf: []u8, offset: int) -> i64 {
	return i64(read_u64(buf, offset))
}

@(private = "file")
read_f32 :: proc(buf: []u8, offset: int) -> f32 {
	return transmute(f32)read_u32(buf, offset)
}

@(private = "file")
read_f64 :: proc(buf: []u8, offset: int) -> f64 {
	return transmute(f64)read_u64(buf, offset)
}

@(private = "file")
write_u32 :: proc(buf: []u8, offset: int, value: u32) {
	endian.unchecked_put_u32le(buf[offset:offset + 4], value)
}

@(private = "file")
write_u64 :: proc(buf: []u8, offset: int, value: u64) {
	endian.unchecked_put_u64le(buf[offset:offset + 8], value)
}

@(private = "file")
write_i64 :: proc(buf: []u8, offset: int, value: i64) {
	write_u64(buf, offset, u64(value))
}

@(private = "file")
write_f32 :: proc(buf: []u8, offset: int, value: f32) {
	write_u32(buf, offset, transmute(u32)value)
}

@(private = "file")
write_f64 :: proc(buf: []u8, offset: int, value: f64) {
	write_u64(buf, offset, transmute(u64)value)
}

// Writes `text` NUL-padded into the `cap_` bytes at `offset`; it must be
// shorter than `cap_` and contain no NUL.
@(private)
write_fixed_cstr :: proc(buf: []u8, offset, cap_: int, text: string) -> Abi_Error {
	if len(text) >= cap_ || strings.index_byte(text, 0) >= 0 {
		return Abi_Error_Invalid_Value("fixed C string exceeds capacity or contains NUL")
	}
	slice.zero(buf[offset:offset + cap_])
	copy(buf[offset:offset + len(text)], text)
	return nil
}

// The UTF-8 text before the first NUL of the `cap_` bytes at `offset`, which
// must have one. Returns memory from `allocator`.
@(private)
read_fixed_cstr :: proc(
	buf: []u8,
	offset, cap_: int,
	allocator := context.allocator,
) -> (
	text: string,
	err: Abi_Error,
) {
	field := buf[offset:offset + cap_]
	// The header's strings end in a NUL within their field.
	len_, has_nul := slice.linear_search(field, 0)
	if !has_nul {
		return "", Abi_Error_Invalid_Value("fixed C string without a NUL")
	}
	if _, valid := support.utf8_validate(field[:len_]); !valid {
		return "", Abi_Error_Invalid_Value("invalid UTF-8 in fixed C string")
	}
	return strings.clone_from_bytes(field[:len_], allocator), nil
}

// Enums

RENDER_PASS_NONE :: u32(0)
RENDER_PASS_OPAQUE :: u32(1 << 0)
RENDER_PASS_TRANSLUCENT :: u32(1 << 1)

// `mln_plugin_projection_variant`.
Projection_Variant_Pod :: enum u32 {
	Mercator          = 0,
	Globe             = 1,
	Mercator_Standing = 2,
	Globe_Standing    = 3,
}

@(require_results)
projection_variant_pod_from_u32 :: proc(raw: u32) -> (value: Projection_Variant_Pod, ok: bool) {
	switch raw {
	case 0:
		return .Mercator, true
	case 1:
		return .Globe, true
	case 2:
		return .Mercator_Standing, true
	case 3:
		return .Globe_Standing, true
	}
	return {}, false
}

// `mln_plugin_alignment`.
Alignment_Pod :: enum u32 {
	Map      = 0,
	Viewport = 1,
}

@(require_results)
alignment_pod_from_u32 :: proc(raw: u32) -> (value: Alignment_Pod, ok: bool) {
	switch raw {
	case 0:
		return .Map, true
	case 1:
		return .Viewport, true
	}
	return {}, false
}

// `mln_plugin_overlap_mode`.
Overlap_Mode_Pod :: enum u32 {
	Never       = 0,
	Always      = 1,
	Cooperative = 2,
}

@(require_results)
overlap_mode_pod_from_u32 :: proc(raw: u32) -> (value: Overlap_Mode_Pod, ok: bool) {
	switch raw {
	case 0:
		return .Never, true
	case 1:
		return .Always, true
	case 2:
		return .Cooperative, true
	}
	return {}, false
}

// `mln_plugin_lend_at`. Its zero value is no member.
Lend_At_Pod :: enum u32 {
	Before_Passes = 1,
	Pass          = 2,
}

@(require_results)
lend_at_pod_from_u32 :: proc(raw: u32) -> (value: Lend_At_Pod, ok: bool) {
	switch raw {
	case 1:
		return .Before_Passes, true
	case 2:
		return .Pass, true
	}
	return {}, false
}

@(require_results)
lend_at_pod_to_bytes :: proc(self: Lend_At_Pod) -> [4]u8 {
	return encode_u32(u32(self))
}

lend_at_pod_from_bytes :: proc(bytes_: []u8) -> (value: Lend_At_Pod, err: Abi_Error) {
	at, ok := lend_at_pod_from_u32(decode_u32(bytes_) or_return)
	if !ok {
		return {}, Abi_Error_Invalid_Value("unknown mln_plugin_lend_at value")
	}
	return at, nil
}

// `mln_plugin_gpu_end`. Its zero value is no member.
Gpu_End_Pod :: enum u32 {
	Completed    = 1,
	Context_Lost = 2,
}

@(require_results)
gpu_end_pod_from_u32 :: proc(raw: u32) -> (value: Gpu_End_Pod, ok: bool) {
	switch raw {
	case 1:
		return .Completed, true
	case 2:
		return .Context_Lost, true
	}
	return {}, false
}

@(require_results)
gpu_end_pod_to_bytes :: proc(self: Gpu_End_Pod) -> [4]u8 {
	return encode_u32(u32(self))
}

gpu_end_pod_from_bytes :: proc(bytes_: []u8) -> (value: Gpu_End_Pod, err: Abi_Error) {
	end, ok := gpu_end_pod_from_u32(decode_u32(bytes_) or_return)
	if !ok {
		return {}, Abi_Error_Invalid_Value("unknown mln_plugin_gpu_end value")
	}
	return end, nil
}

// `mln_render_backend` from `maplibre_native_c/base.h`. It has the header's
// values, whichever backends are built. Its zero value is no member.
Render_Backend_Pod :: enum u32 {
	Metal   = 1,
	Vulkan  = 2,
	Open_Gl = 3,
	Web_Gpu = 4,
	D3d12   = 5,
}

@(require_results)
render_backend_pod_from_u32 :: proc(raw: u32) -> (value: Render_Backend_Pod, ok: bool) {
	switch raw {
	case 1:
		return .Metal, true
	case 2:
		return .Vulkan, true
	case 3:
		return .Open_Gl, true
	case 4:
		return .Web_Gpu, true
	case 5:
		return .D3d12, true
	}
	return {}, false
}

// Evaluation result

// `mln_plugin_placement_params` (32 bytes). Its default is
// `PLACEMENT_PARAMS_POD_DEFAULT`.
Placement_Params_Pod :: struct {
	overlap:          Overlap_Mode_Pod,
	translate_x:      f32,
	translate_y:      f32,
	translate_anchor: Alignment_Pod,
	box_scale:        f32,
	ignore_placement: bool,
	pitch_with_map:   bool,
	rotate_with_map:  bool,
}

// No overlap, no translation, map anchor, a box scale of 1.
PLACEMENT_PARAMS_POD_DEFAULT :: Placement_Params_Pod {
	overlap          = .Never,
	translate_anchor = .Map,
	box_scale        = 1,
}

PLACEMENT_PARAMS_POD_BYTE_SIZE :: 32

@(require_results)
placement_params_pod_to_bytes :: proc(self: ^Placement_Params_Pod) -> [PLACEMENT_PARAMS_POD_BYTE_SIZE]u8 {
	buf: [PLACEMENT_PARAMS_POD_BYTE_SIZE]u8
	write_u32(buf[:], 0, PLACEMENT_PARAMS_POD_BYTE_SIZE)
	write_u32(buf[:], 4, u32(self.overlap))
	write_f32(buf[:], 8, self.translate_x)
	write_f32(buf[:], 12, self.translate_y)
	write_u32(buf[:], 16, u32(self.translate_anchor))
	write_f32(buf[:], 20, self.box_scale)
	buf[24] = u8(self.ignore_placement)
	buf[25] = u8(self.pitch_with_map)
	buf[26] = u8(self.rotate_with_map)
	return buf
}

// Reads at least `PLACEMENT_PARAMS_POD_BYTE_SIZE` bytes; a box scale of 0
// reads as 1.
placement_params_pod_from_bytes :: proc(bytes_: []u8) -> (value: Placement_Params_Pod, err: Abi_Error) {
	if len(bytes_) < PLACEMENT_PARAMS_POD_BYTE_SIZE {
		return {}, Abi_Error_Invalid_Pod_Length{expected = PLACEMENT_PARAMS_POD_BYTE_SIZE, actual = len(bytes_)}
	}
	overlap, overlap_known := overlap_mode_pod_from_u32(read_u32(bytes_, 4))
	if !overlap_known {
		return {}, Abi_Error_Invalid_Value("unknown overlap mode")
	}
	translate_anchor, anchor_known := alignment_pod_from_u32(read_u32(bytes_, 16))
	if !anchor_known {
		return {}, Abi_Error_Invalid_Value("unknown translate anchor")
	}
	box_scale := read_f32(bytes_, 20)
	if box_scale == 0 {
		box_scale = 1
	}
	value = {
		overlap          = overlap,
		translate_x      = read_f32(bytes_, 8),
		translate_y      = read_f32(bytes_, 12),
		translate_anchor = translate_anchor,
		box_scale        = box_scale,
		ignore_placement = bytes_[24] != 0,
		pitch_with_map   = bytes_[25] != 0,
		rotate_with_map  = bytes_[26] != 0,
	}
	return value, nil
}

// `mln_plugin_evaluation_result` (80 bytes).
Evaluation_Result_Pod :: struct {
	passes:                 u32,
	solid_color:            Maybe([4]f32),
	drapes_by_bearing:      bool,
	drapes_by_zoom:         bool,
	needs_repaint:          bool,
	repaint_after_ns:       Maybe(u64),
	reads_collision_shapes: bool,
	blend:                  Wire_Layer_Blend,
	casts_shadow:           bool,
	placement:              Maybe(Placement_Params_Pod),
}

EVALUATION_RESULT_POD_BYTE_SIZE :: 80

@(require_results)
evaluation_result_pod_to_bytes :: proc(self: ^Evaluation_Result_Pod) -> [EVALUATION_RESULT_POD_BYTE_SIZE]u8 {
	buf: [EVALUATION_RESULT_POD_BYTE_SIZE]u8
	write_u32(buf[:], 0, EVALUATION_RESULT_POD_BYTE_SIZE)
	write_u32(buf[:], 4, self.passes)
	write_u64(buf[:], 8, self.repaint_after_ns.? or_else 0)
	if color, ok := self.solid_color.?; ok {
		write_f32(buf[:], 16, color[0])
		write_f32(buf[:], 20, color[1])
		write_f32(buf[:], 24, color[2])
		write_f32(buf[:], 28, color[3])
		buf[32] = 1
	}
	buf[33] = u8(self.drapes_by_bearing)
	buf[34] = u8(self.drapes_by_zoom)
	buf[35] = u8(self.needs_repaint)
	buf[36] = u8(self.repaint_after_ns != nil)
	buf[37] = u8(self.reads_collision_shapes)
	buf[38] = u8(self.blend)
	if placement, ok := self.placement.?; ok {
		buf[39] = 1
		placement_bytes := placement_params_pod_to_bytes(&placement)
		copy(buf[48:80], placement_bytes[:])
	}
	buf[40] = u8(self.casts_shadow)
	return buf
}

// Reads at least `EVALUATION_RESULT_POD_BYTE_SIZE` bytes, and no fewer than
// a nonzero declared size.
evaluation_result_pod_from_bytes :: proc(bytes_: []u8) -> (value: Evaluation_Result_Pod, err: Abi_Error) {
	if len(bytes_) < EVALUATION_RESULT_POD_BYTE_SIZE {
		return {}, Abi_Error_Invalid_Pod_Length{expected = EVALUATION_RESULT_POD_BYTE_SIZE, actual = len(bytes_)}
	}
	declared_size := int(read_u32(bytes_, 0))
	if declared_size != 0 && declared_size > len(bytes_) {
		return {}, Abi_Error_Invalid_Pod_Length{expected = declared_size, actual = len(bytes_)}
	}
	solid_color: Maybe([4]f32)
	if bytes_[32] != 0 {
		solid_color = [4]f32{read_f32(bytes_, 16), read_f32(bytes_, 20), read_f32(bytes_, 24), read_f32(bytes_, 28)}
	}
	blend, blend_err := decode_wire(Wire_Layer_Blend, bytes_[38:39])
	if blend_err != nil {
		return {}, Abi_Error_Invalid_Value("unknown layer blend")
	}
	repaint_after_ns: Maybe(u64)
	if bytes_[36] != 0 {
		repaint_after_ns = read_u64(bytes_, 8)
	}
	placement: Maybe(Placement_Params_Pod)
	if bytes_[39] != 0 {
		placement = placement_params_pod_from_bytes(bytes_[48:80]) or_return
	}
	value = {
		passes                 = read_u32(bytes_, 4),
		solid_color            = solid_color,
		drapes_by_bearing      = bytes_[33] != 0,
		drapes_by_zoom         = bytes_[34] != 0,
		needs_repaint          = bytes_[35] != 0,
		repaint_after_ns       = repaint_after_ns,
		reads_collision_shapes = bytes_[37] != 0,
		blend                  = blend,
		casts_shadow           = bytes_[40] != 0,
		placement              = placement,
	}
	return value, nil
}

// Lending of the GPU

// `mln_plugin_lend_frame` (208 bytes).
Lend_Frame_Pod :: struct {
	center_latitude:        f64,
	center_longitude:       f64,
	zoom:                   f64,
	bearing_deg:            f64,
	pitch_deg:              f64,
	// Column-major: `projection_matrix[col][row]`.
	projection_matrix:      [4][4]f64,
	near_distance:          f64,
	far_distance:           f64,
	far_depth:              f64,
	width:                  u32,
	height:                 u32,
	clip_depth_zero_to_one: bool,
	globe:                  bool,
}

LEND_FRAME_POD_BYTE_SIZE :: 208

@(private = "file")
lend_frame_pod_write_into :: proc(self: ^Lend_Frame_Pod, buf: []u8) {
	write_f64(buf, 0, self.center_latitude)
	write_f64(buf, 8, self.center_longitude)
	write_f64(buf, 16, self.zoom)
	write_f64(buf, 24, self.bearing_deg)
	write_f64(buf, 32, self.pitch_deg)
	for column, col in self.projection_matrix {
		for cell, row in column {
			write_f64(buf, 40 + (col * 4 + row) * 8, cell)
		}
	}
	write_f64(buf, 168, self.near_distance)
	write_f64(buf, 176, self.far_distance)
	write_f64(buf, 184, self.far_depth)
	write_u32(buf, 192, self.width)
	write_u32(buf, 196, self.height)
	buf[200] = u8(self.clip_depth_zero_to_one)
	buf[201] = u8(self.globe)
}

@(private = "file")
lend_frame_pod_read_from :: proc(buf: []u8) -> Lend_Frame_Pod {
	projection_matrix: [4][4]f64
	for &column, col in projection_matrix {
		for &cell, row in column {
			cell = read_f64(buf, 40 + (col * 4 + row) * 8)
		}
	}
	return {
		center_latitude = read_f64(buf, 0),
		center_longitude = read_f64(buf, 8),
		zoom = read_f64(buf, 16),
		bearing_deg = read_f64(buf, 24),
		pitch_deg = read_f64(buf, 32),
		projection_matrix = projection_matrix,
		near_distance = read_f64(buf, 168),
		far_distance = read_f64(buf, 176),
		far_depth = read_f64(buf, 184),
		width = read_u32(buf, 192),
		height = read_u32(buf, 196),
		clip_depth_zero_to_one = buf[200] != 0,
		globe = buf[201] != 0,
	}
}

// `mln_plugin_vulkan_context` (56 bytes).
Vulkan_Context_Pod :: struct {
	instance:                    u64,
	physical_device:             u64,
	device:                      u64,
	graphics_queue:              u64,
	get_instance_proc_addr:      u64,
	get_device_proc_addr:        u64,
	graphics_queue_family_index: u32,
}

VULKAN_CONTEXT_POD_BYTE_SIZE :: 56

@(private = "file")
vulkan_context_pod_write_into :: proc(self: ^Vulkan_Context_Pod, buf: []u8) {
	write_u64(buf, 0, self.instance)
	write_u64(buf, 8, self.physical_device)
	write_u64(buf, 16, self.device)
	write_u64(buf, 24, self.graphics_queue)
	write_u64(buf, 32, self.get_instance_proc_addr)
	write_u64(buf, 40, self.get_device_proc_addr)
	write_u32(buf, 48, self.graphics_queue_family_index)
}

@(private = "file")
vulkan_context_pod_read_from :: proc(buf: []u8) -> Vulkan_Context_Pod {
	return {
		instance = read_u64(buf, 0),
		physical_device = read_u64(buf, 8),
		device = read_u64(buf, 16),
		graphics_queue = read_u64(buf, 24),
		get_instance_proc_addr = read_u64(buf, 32),
		get_device_proc_addr = read_u64(buf, 40),
		graphics_queue_family_index = read_u32(buf, 48),
	}
}

// `mln_plugin_metal_encoder`.
Metal_Encoder_Pod :: struct {
	command_buffer: u64,
}

// `mln_plugin_vulkan_encoder`.
Vulkan_Encoder_Pod :: struct {
	context_:       Vulkan_Context_Pod `debug:"context"`,
	command_buffer: u64,
}

// `mln_plugin_d3d12_encoder`.
D3d12_Encoder_Pod :: struct {
	device:       u64,
	command_list: u64,
}

// `mln_plugin_open_gl_encoder`.
Open_Gl_Encoder_Pod :: struct {
	web_context: u32,
}

// `mln_plugin_web_gpu_encoder`.
Web_Gpu_Encoder_Pod :: struct {
	device:  u32,
	encoder: u32,
}

// The encoder lent before the passes. One of the header's structs, whichever
// backends are built.
Lend_Encoder_Pod :: union #no_nil {
	Metal_Encoder_Pod,
	Vulkan_Encoder_Pod,
	Open_Gl_Encoder_Pod,
	Web_Gpu_Encoder_Pod,
	D3d12_Encoder_Pod,
}

@(require_results)
lend_encoder_pod_backend :: proc(self: ^Lend_Encoder_Pod) -> Render_Backend_Pod {
	switch _ in self {
	case Metal_Encoder_Pod:
		return .Metal
	case Vulkan_Encoder_Pod:
		return .Vulkan
	case Open_Gl_Encoder_Pod:
		return .Open_Gl
	case Web_Gpu_Encoder_Pod:
		return .Web_Gpu
	case D3d12_Encoder_Pod:
		return .D3d12
	}
	return {}
}

// `mln_plugin_metal_pass`.
Metal_Pass_Pod :: struct {
	encoder:        u64,
	command_buffer: u64,
	color_format:   u64,
	depth_format:   u64,
	stencil_format: u64,
	sample_count:   u32,
}

// `mln_plugin_vulkan_pass`.
Vulkan_Pass_Pod :: struct {
	context_:             Vulkan_Context_Pod `debug:"context"`,
	command_buffer:       u64,
	render_pass:          u64,
	subpass:              u32,
	sample_count:         u32,
	color_format:         u32,
	depth_stencil_format: u32,
}

// `mln_plugin_d3d12_pass`.
D3d12_Pass_Pod :: struct {
	device:               u64,
	command_list:         u64,
	render_target_view:   u64,
	depth_stencil_view:   u64,
	color_format:         u32,
	depth_stencil_format: u32,
	sample_count:         u32,
}

// `mln_plugin_open_gl_pass`.
Open_Gl_Pass_Pod :: struct {
	framebuffer:     u32,
	web_context:     u32,
	web_framebuffer: u32,
}

// `mln_plugin_web_gpu_pass`. Its strings are owned, by the allocator that the
// pass was cloned or read with; the `_clone` and `_destroy` of the types around
// it pass it on.
Web_Gpu_Pass_Pod :: struct {
	device:               u32,
	encoder:              u32,
	sample_count:         u32,
	color_format:         string, // Owned.
	depth_stencil_format: string, // Owned.
}

web_gpu_pass_pod_clone :: proc(self: ^Web_Gpu_Pass_Pod, allocator := context.allocator) -> Web_Gpu_Pass_Pod {
	return {
		device = self.device,
		encoder = self.encoder,
		sample_count = self.sample_count,
		color_format = strings.clone(self.color_format, allocator),
		depth_stencil_format = strings.clone(self.depth_stencil_format, allocator),
	}
}

web_gpu_pass_pod_destroy :: proc(self: ^Web_Gpu_Pass_Pod, allocator := context.allocator) {
	delete(self.color_format, allocator)
	delete(self.depth_stencil_format, allocator)
	self^ = {}
}

web_gpu_pass_pod_equal :: proc(a, b: ^Web_Gpu_Pass_Pod) -> bool {
	return a^ == b^
}

// The render pass lent. One of the header's structs, whichever backends are
// built.
Lend_Pass_Pod :: union #no_nil {
	Metal_Pass_Pod,
	Vulkan_Pass_Pod,
	Open_Gl_Pass_Pod,
	Web_Gpu_Pass_Pod,
	D3d12_Pass_Pod,
}

lend_pass_pod_clone :: proc(self: ^Lend_Pass_Pod, allocator := context.allocator) -> Lend_Pass_Pod {
	#partial switch &pass in self {
	case Web_Gpu_Pass_Pod:
		return web_gpu_pass_pod_clone(&pass, allocator)
	}
	return self^
}

lend_pass_pod_destroy :: proc(self: ^Lend_Pass_Pod, allocator := context.allocator) {
	#partial switch &pass in self {
	case Web_Gpu_Pass_Pod:
		web_gpu_pass_pod_destroy(&pass, allocator)
	}
}

lend_pass_pod_equal :: proc(a, b: ^Lend_Pass_Pod) -> bool {
	return a^ == b^
}

@(require_results)
lend_pass_pod_backend :: proc(self: ^Lend_Pass_Pod) -> Render_Backend_Pod {
	switch _ in self {
	case Metal_Pass_Pod:
		return .Metal
	case Vulkan_Pass_Pod:
		return .Vulkan
	case Open_Gl_Pass_Pod:
		return .Open_Gl
	case Web_Gpu_Pass_Pod:
		return .Web_Gpu
	case D3d12_Pass_Pod:
		return .D3d12
	}
	return {}
}

// When in the frame a plugin is lent the GPU, and what it is lent.
Lend_Stage_Pod :: union #no_nil {
	Lend_Stage_Pod_Before_Passes,
	Lend_Stage_Pod_Pass,
}

Lend_Stage_Pod_Before_Passes :: struct {
	encoder: Lend_Encoder_Pod,
}

Lend_Stage_Pod_Pass :: struct {
	pass:        Lend_Pass_Pod,
	layer_depth: f64,
}

lend_stage_pod_clone :: proc(self: ^Lend_Stage_Pod, allocator := context.allocator) -> Lend_Stage_Pod {
	#partial switch &v in self {
	case Lend_Stage_Pod_Pass:
		return Lend_Stage_Pod_Pass{pass = lend_pass_pod_clone(&v.pass, allocator), layer_depth = v.layer_depth}
	}
	return self^
}

lend_stage_pod_destroy :: proc(self: ^Lend_Stage_Pod, allocator := context.allocator) {
	switch &v in self {
	case Lend_Stage_Pod_Before_Passes:
	case Lend_Stage_Pod_Pass:
		lend_pass_pod_destroy(&v.pass, allocator)
	}
}

lend_stage_pod_equal :: proc(a, b: ^Lend_Stage_Pod) -> bool {
	return a^ == b^
}

// `mln_plugin_lend_parameters` (328 bytes).
Lend_Parameters_Pod :: struct {
	after_gpu: u64,
	frame:     Lend_Frame_Pod,
	stage:     Lend_Stage_Pod,
}

LEND_PARAMETERS_POD_BYTE_SIZE :: 328

lend_parameters_pod_clone :: proc(self: ^Lend_Parameters_Pod, allocator := context.allocator) -> Lend_Parameters_Pod {
	return {after_gpu = self.after_gpu, frame = self.frame, stage = lend_stage_pod_clone(&self.stage, allocator)}
}

lend_parameters_pod_destroy :: proc(self: ^Lend_Parameters_Pod, allocator := context.allocator) {
	lend_stage_pod_destroy(&self.stage, allocator)
}

lend_parameters_pod_equal :: proc(a, b: ^Lend_Parameters_Pod) -> bool {
	return a^ == b^
}

@(require_results)
lend_parameters_pod_at :: proc(self: ^Lend_Parameters_Pod) -> Lend_At_Pod {
	switch _ in self.stage {
	case Lend_Stage_Pod_Before_Passes:
		return .Before_Passes
	case Lend_Stage_Pod_Pass:
		return .Pass
	}
	return {}
}

// Fails when a WebGPU pass's format text does not fit its fixed C string.
lend_parameters_pod_to_bytes :: proc(
	self: ^Lend_Parameters_Pod,
) -> (
	buf: [LEND_PARAMETERS_POD_BYTE_SIZE]u8,
	err: Abi_Error,
) {
	write_u32(buf[:], 0, LEND_PARAMETERS_POD_BYTE_SIZE)
	write_u32(buf[:], 4, u32(lend_parameters_pod_at(self)))
	write_u64(buf[:], 8, self.after_gpu)
	lend_frame_pod_write_into(&self.frame, buf[16:224])
	switch &stage in self.stage {
	case Lend_Stage_Pod_Before_Passes:
		write_u32(buf[:], 224, u32(lend_encoder_pod_backend(&stage.encoder)))
		u := buf[232:296]
		switch &e in stage.encoder {
		case Metal_Encoder_Pod:
			write_u64(u, 0, e.command_buffer)
		case Vulkan_Encoder_Pod:
			vulkan_context_pod_write_into(&e.context_, u[0:56])
			write_u64(u, 56, e.command_buffer)
		case Open_Gl_Encoder_Pod:
			write_u32(u, 0, e.web_context)
		case Web_Gpu_Encoder_Pod:
			write_u32(u, 0, e.device)
			write_u32(u, 4, e.encoder)
		case D3d12_Encoder_Pod:
			write_u64(u, 0, e.device)
			write_u64(u, 8, e.command_list)
		}
	case Lend_Stage_Pod_Pass:
		write_u32(buf[:], 224, u32(lend_pass_pod_backend(&stage.pass)))
		write_f64(buf[:], 232, stage.layer_depth)
		u := buf[240:328]
		switch &p in stage.pass {
		case Metal_Pass_Pod:
			write_u64(u, 0, p.encoder)
			write_u64(u, 8, p.command_buffer)
			write_u64(u, 16, p.color_format)
			write_u64(u, 24, p.depth_format)
			write_u64(u, 32, p.stencil_format)
			write_u32(u, 40, p.sample_count)
		case Vulkan_Pass_Pod:
			vulkan_context_pod_write_into(&p.context_, u[0:56])
			write_u64(u, 56, p.command_buffer)
			write_u64(u, 64, p.render_pass)
			write_u32(u, 72, p.subpass)
			write_u32(u, 76, p.sample_count)
			write_u32(u, 80, p.color_format)
			write_u32(u, 84, p.depth_stencil_format)
		case Open_Gl_Pass_Pod:
			write_u32(u, 0, p.framebuffer)
			write_u32(u, 4, p.web_context)
			write_u32(u, 8, p.web_framebuffer)
		case Web_Gpu_Pass_Pod:
			write_u32(u, 0, p.device)
			write_u32(u, 4, p.encoder)
			write_u32(u, 8, p.sample_count)
			write_fixed_cstr(u, 16, 32, p.color_format) or_return
			write_fixed_cstr(u, 48, 32, p.depth_stencil_format) or_return
		case D3d12_Pass_Pod:
			write_u64(u, 0, p.device)
			write_u64(u, 8, p.command_list)
			write_u64(u, 16, p.render_target_view)
			write_u64(u, 24, p.depth_stencil_view)
			write_u32(u, 32, p.color_format)
			write_u32(u, 36, p.depth_stencil_format)
			write_u32(u, 40, p.sample_count)
		}
	}
	return buf, nil
}

// Reads at least `LEND_PARAMETERS_POD_BYTE_SIZE` bytes, and no fewer than a
// nonzero declared size. A WebGPU pass's strings are from `allocator`; free
// the value with `lend_parameters_pod_destroy`.
lend_parameters_pod_from_bytes :: proc(
	bytes_: []u8,
	allocator := context.allocator,
) -> (
	value: Lend_Parameters_Pod,
	err: Abi_Error,
) {
	if len(bytes_) < LEND_PARAMETERS_POD_BYTE_SIZE {
		return {}, Abi_Error_Invalid_Pod_Length{expected = LEND_PARAMETERS_POD_BYTE_SIZE, actual = len(bytes_)}
	}
	declared_size := int(read_u32(bytes_, 0))
	if declared_size != 0 && declared_size > len(bytes_) {
		return {}, Abi_Error_Invalid_Pod_Length{expected = declared_size, actual = len(bytes_)}
	}
	at, at_known := lend_at_pod_from_u32(read_u32(bytes_, 4))
	if !at_known {
		return {}, Abi_Error_Invalid_Value("unknown lend_at")
	}
	after_gpu := read_u64(bytes_, 8)
	frame := lend_frame_pod_read_from(bytes_[16:224])
	backend, backend_known := render_backend_pod_from_u32(read_u32(bytes_, 224))
	if !backend_known {
		return {}, Abi_Error_Invalid_Value("unknown render_backend")
	}
	stage: Lend_Stage_Pod
	switch at {
	case .Before_Passes:
		u := bytes_[232:296]
		encoder: Lend_Encoder_Pod
		switch backend {
		case .Metal:
			encoder = Metal_Encoder_Pod {
				command_buffer = read_u64(u, 0),
			}
		case .Vulkan:
			encoder = Vulkan_Encoder_Pod {
				context_       = vulkan_context_pod_read_from(u[0:56]),
				command_buffer = read_u64(u, 56),
			}
		case .Open_Gl:
			encoder = Open_Gl_Encoder_Pod {
				web_context = read_u32(u, 0),
			}
		case .Web_Gpu:
			encoder = Web_Gpu_Encoder_Pod {
				device  = read_u32(u, 0),
				encoder = read_u32(u, 4),
			}
		case .D3d12:
			encoder = D3d12_Encoder_Pod {
				device       = read_u64(u, 0),
				command_list = read_u64(u, 8),
			}
		}
		stage = Lend_Stage_Pod_Before_Passes {
			encoder = encoder,
		}
	case .Pass:
		layer_depth := read_f64(bytes_, 232)
		u := bytes_[240:328]
		pass: Lend_Pass_Pod
		switch backend {
		case .Metal:
			pass = Metal_Pass_Pod {
				encoder        = read_u64(u, 0),
				command_buffer = read_u64(u, 8),
				color_format   = read_u64(u, 16),
				depth_format   = read_u64(u, 24),
				stencil_format = read_u64(u, 32),
				sample_count   = read_u32(u, 40),
			}
		case .Vulkan:
			pass = Vulkan_Pass_Pod {
				context_             = vulkan_context_pod_read_from(u[0:56]),
				command_buffer       = read_u64(u, 56),
				render_pass          = read_u64(u, 64),
				subpass              = read_u32(u, 72),
				sample_count         = read_u32(u, 76),
				color_format         = read_u32(u, 80),
				depth_stencil_format = read_u32(u, 84),
			}
		case .Open_Gl:
			pass = Open_Gl_Pass_Pod {
				framebuffer     = read_u32(u, 0),
				web_context     = read_u32(u, 4),
				web_framebuffer = read_u32(u, 8),
			}
		case .Web_Gpu:
			color_format := read_fixed_cstr(u, 16, 32, allocator) or_return
			depth_stencil_format, format_err := read_fixed_cstr(u, 48, 32, allocator)
			if format_err != nil {
				delete(color_format, allocator)
				return {}, format_err
			}
			pass = Web_Gpu_Pass_Pod {
				device               = read_u32(u, 0),
				encoder              = read_u32(u, 4),
				sample_count         = read_u32(u, 8),
				color_format         = color_format,
				depth_stencil_format = depth_stencil_format,
			}
		case .D3d12:
			pass = D3d12_Pass_Pod {
				device               = read_u64(u, 0),
				command_list         = read_u64(u, 8),
				render_target_view   = read_u64(u, 16),
				depth_stencil_view   = read_u64(u, 24),
				color_format         = read_u32(u, 32),
				depth_stencil_format = read_u32(u, 36),
				sample_count         = read_u32(u, 40),
			}
		}
		stage = Lend_Stage_Pod_Pass {
			pass        = pass,
			layer_depth = layer_depth,
		}
	}
	return {after_gpu = after_gpu, frame = frame, stage = stage}, nil
}

// Requests of the callbacks that a C plugin can write by hand

// `mln_plugin_layer_create_instance_req` (8 bytes).
Layer_Create_Instance_Req_Pod :: struct {
	evaluated: u64,
}

LAYER_CREATE_INSTANCE_REQ_POD_BYTE_SIZE :: 8

@(require_results)
layer_create_instance_req_pod_to_bytes :: proc(
	self: Layer_Create_Instance_Req_Pod,
) -> [LAYER_CREATE_INSTANCE_REQ_POD_BYTE_SIZE]u8 {
	return encode_u64(self.evaluated)
}

// Reads exactly `LAYER_CREATE_INSTANCE_REQ_POD_BYTE_SIZE` bytes.
layer_create_instance_req_pod_from_bytes :: proc(
	bytes_: []u8,
) -> (
	value: Layer_Create_Instance_Req_Pod,
	err: Abi_Error,
) {
	value.evaluated = decode_u64(bytes_) or_return
	return value, nil
}

// `mln_plugin_layer_evaluate_req` (32 bytes).
Layer_Evaluate_Req_Pod :: struct {
	evaluate_cx:   u64,
	evaluated:     u64,
	time_point_ns: Maybe(i64),
}

LAYER_EVALUATE_REQ_POD_BYTE_SIZE :: 32

@(require_results)
layer_evaluate_req_pod_to_bytes :: proc(self: ^Layer_Evaluate_Req_Pod) -> [LAYER_EVALUATE_REQ_POD_BYTE_SIZE]u8 {
	buf: [LAYER_EVALUATE_REQ_POD_BYTE_SIZE]u8
	write_u64(buf[:], 0, self.evaluate_cx)
	write_u64(buf[:], 8, self.evaluated)
	write_i64(buf[:], 16, self.time_point_ns.? or_else 0)
	buf[24] = u8(self.time_point_ns != nil)
	return buf
}

layer_evaluate_req_pod_from_bytes :: proc(bytes_: []u8) -> (value: Layer_Evaluate_Req_Pod, err: Abi_Error) {
	if len(bytes_) < LAYER_EVALUATE_REQ_POD_BYTE_SIZE {
		return {}, Abi_Error_Invalid_Pod_Length{expected = LAYER_EVALUATE_REQ_POD_BYTE_SIZE, actual = len(bytes_)}
	}
	time_point_ns: Maybe(i64)
	if bytes_[24] != 0 {
		time_point_ns = read_i64(bytes_, 16)
	}
	return {evaluate_cx = read_u64(bytes_, 0), evaluated = read_u64(bytes_, 8), time_point_ns = time_point_ns}, nil
}

// `mln_plugin_layer_update_req` (16 bytes).
Layer_Update_Req_Pod :: struct {
	update_cx: u64,
	evaluated: u64,
}

LAYER_UPDATE_REQ_POD_BYTE_SIZE :: 16

@(require_results)
layer_update_req_pod_to_bytes :: proc(self: Layer_Update_Req_Pod) -> [LAYER_UPDATE_REQ_POD_BYTE_SIZE]u8 {
	buf: [LAYER_UPDATE_REQ_POD_BYTE_SIZE]u8
	write_u64(buf[:], 0, self.update_cx)
	write_u64(buf[:], 8, self.evaluated)
	return buf
}

layer_update_req_pod_from_bytes :: proc(bytes_: []u8) -> (value: Layer_Update_Req_Pod, err: Abi_Error) {
	if len(bytes_) < LAYER_UPDATE_REQ_POD_BYTE_SIZE {
		return {}, Abi_Error_Invalid_Pod_Length{expected = LAYER_UPDATE_REQ_POD_BYTE_SIZE, actual = len(bytes_)}
	}
	return {update_cx = read_u64(bytes_, 0), evaluated = read_u64(bytes_, 8)}, nil
}

// `mln_plugin_layer_create_tile_resources_req` (56 bytes).
Layer_Create_Tile_Resources_Req_Pod :: struct {
	tile_cx:                 u64,
	evaluated:               u64,
	frame:                   u64,
	tile:                    u64,
	resources:               u64,
	previous_tile_resources: u64,
	projection_variant:      Projection_Variant_Pod,
}

LAYER_CREATE_TILE_RESOURCES_REQ_POD_BYTE_SIZE :: 56

@(require_results)
layer_create_tile_resources_req_pod_to_bytes :: proc(
	self: ^Layer_Create_Tile_Resources_Req_Pod,
) -> [LAYER_CREATE_TILE_RESOURCES_REQ_POD_BYTE_SIZE]u8 {
	buf: [LAYER_CREATE_TILE_RESOURCES_REQ_POD_BYTE_SIZE]u8
	write_u64(buf[:], 0, self.tile_cx)
	write_u64(buf[:], 8, self.evaluated)
	write_u64(buf[:], 16, self.frame)
	write_u64(buf[:], 24, self.tile)
	write_u64(buf[:], 32, self.resources)
	write_u64(buf[:], 40, self.previous_tile_resources)
	write_u32(buf[:], 48, u32(self.projection_variant))
	return buf
}

layer_create_tile_resources_req_pod_from_bytes :: proc(
	bytes_: []u8,
) -> (
	value: Layer_Create_Tile_Resources_Req_Pod,
	err: Abi_Error,
) {
	if len(bytes_) < LAYER_CREATE_TILE_RESOURCES_REQ_POD_BYTE_SIZE {
		return {}, Abi_Error_Invalid_Pod_Length{expected = LAYER_CREATE_TILE_RESOURCES_REQ_POD_BYTE_SIZE, actual = len(bytes_)}
	}
	projection_variant, known := projection_variant_pod_from_u32(read_u32(bytes_, 48))
	if !known {
		return {}, Abi_Error_Invalid_Value("unknown projection_variant")
	}
	value = {
		tile_cx                 = read_u64(bytes_, 0),
		evaluated               = read_u64(bytes_, 8),
		frame                   = read_u64(bytes_, 16),
		tile                    = read_u64(bytes_, 24),
		resources               = read_u64(bytes_, 32),
		previous_tile_resources = read_u64(bytes_, 40),
		projection_variant      = projection_variant,
	}
	return value, nil
}

// `mln_plugin_layer_prepare_req` (40 bytes).
Layer_Prepare_Req_Pod :: struct {
	prepare_cx:         u64,
	evaluated:          u64,
	frame:              u64,
	draws:              u64,
	projection_variant: Projection_Variant_Pod,
}

LAYER_PREPARE_REQ_POD_BYTE_SIZE :: 40

@(require_results)
layer_prepare_req_pod_to_bytes :: proc(self: ^Layer_Prepare_Req_Pod) -> [LAYER_PREPARE_REQ_POD_BYTE_SIZE]u8 {
	buf: [LAYER_PREPARE_REQ_POD_BYTE_SIZE]u8
	write_u64(buf[:], 0, self.prepare_cx)
	write_u64(buf[:], 8, self.evaluated)
	write_u64(buf[:], 16, self.frame)
	write_u64(buf[:], 24, self.draws)
	write_u32(buf[:], 32, u32(self.projection_variant))
	return buf
}

layer_prepare_req_pod_from_bytes :: proc(bytes_: []u8) -> (value: Layer_Prepare_Req_Pod, err: Abi_Error) {
	if len(bytes_) < LAYER_PREPARE_REQ_POD_BYTE_SIZE {
		return {}, Abi_Error_Invalid_Pod_Length{expected = LAYER_PREPARE_REQ_POD_BYTE_SIZE, actual = len(bytes_)}
	}
	projection_variant, known := projection_variant_pod_from_u32(read_u32(bytes_, 32))
	if !known {
		return {}, Abi_Error_Invalid_Value("unknown projection_variant")
	}
	value = {
		prepare_cx         = read_u64(bytes_, 0),
		evaluated          = read_u64(bytes_, 8),
		frame              = read_u64(bytes_, 16),
		draws              = read_u64(bytes_, 24),
		projection_variant = projection_variant,
	}
	return value, nil
}

// `mln_plugin_layer_build_tile_geometry_req` (16 bytes).
Layer_Build_Tile_Geometry_Req_Pod :: struct {
	build_cx:         u64,
	geometry_builder: u64,
}

LAYER_BUILD_TILE_GEOMETRY_REQ_POD_BYTE_SIZE :: 16

@(require_results)
layer_build_tile_geometry_req_pod_to_bytes :: proc(
	self: Layer_Build_Tile_Geometry_Req_Pod,
) -> [LAYER_BUILD_TILE_GEOMETRY_REQ_POD_BYTE_SIZE]u8 {
	buf: [LAYER_BUILD_TILE_GEOMETRY_REQ_POD_BYTE_SIZE]u8
	write_u64(buf[:], 0, self.build_cx)
	write_u64(buf[:], 8, self.geometry_builder)
	return buf
}

layer_build_tile_geometry_req_pod_from_bytes :: proc(
	bytes_: []u8,
) -> (
	value: Layer_Build_Tile_Geometry_Req_Pod,
	err: Abi_Error,
) {
	if len(bytes_) < LAYER_BUILD_TILE_GEOMETRY_REQ_POD_BYTE_SIZE {
		return {}, Abi_Error_Invalid_Pod_Length{expected = LAYER_BUILD_TILE_GEOMETRY_REQ_POD_BYTE_SIZE, actual = len(bytes_)}
	}
	return {build_cx = read_u64(bytes_, 0), geometry_builder = read_u64(bytes_, 8)}, nil
}

// `mln_plugin_layer_query_radius_req` (16 bytes).
Layer_Query_Radius_Req_Pod :: struct {
	geometry:  u64,
	evaluated: u64,
}

LAYER_QUERY_RADIUS_REQ_POD_BYTE_SIZE :: 16

@(require_results)
layer_query_radius_req_pod_to_bytes :: proc(
	self: Layer_Query_Radius_Req_Pod,
) -> [LAYER_QUERY_RADIUS_REQ_POD_BYTE_SIZE]u8 {
	buf: [LAYER_QUERY_RADIUS_REQ_POD_BYTE_SIZE]u8
	write_u64(buf[:], 0, self.geometry)
	write_u64(buf[:], 8, self.evaluated)
	return buf
}

layer_query_radius_req_pod_from_bytes :: proc(bytes_: []u8) -> (value: Layer_Query_Radius_Req_Pod, err: Abi_Error) {
	if len(bytes_) < LAYER_QUERY_RADIUS_REQ_POD_BYTE_SIZE {
		return {}, Abi_Error_Invalid_Pod_Length{expected = LAYER_QUERY_RADIUS_REQ_POD_BYTE_SIZE, actual = len(bytes_)}
	}
	return {geometry = read_u64(bytes_, 0), evaluated = read_u64(bytes_, 8)}, nil
}

// `mln_plugin_layer_hit_req` (8 bytes).
Layer_Hit_Req_Pod :: struct {
	hit_cx: u64,
}

LAYER_HIT_REQ_POD_BYTE_SIZE :: 8

@(require_results)
layer_hit_req_pod_to_bytes :: proc(self: Layer_Hit_Req_Pod) -> [LAYER_HIT_REQ_POD_BYTE_SIZE]u8 {
	return encode_u64(self.hit_cx)
}

// Reads exactly `LAYER_HIT_REQ_POD_BYTE_SIZE` bytes.
layer_hit_req_pod_from_bytes :: proc(bytes_: []u8) -> (value: Layer_Hit_Req_Pod, err: Abi_Error) {
	value.hit_cx = decode_u64(bytes_) or_return
	return value, nil
}

// `mln_plugin_layer_hit_frame_req` (8 bytes).
Layer_Hit_Frame_Req_Pod :: struct {
	frame_query_cx: u64,
}

LAYER_HIT_FRAME_REQ_POD_BYTE_SIZE :: 8

@(require_results)
layer_hit_frame_req_pod_to_bytes :: proc(self: Layer_Hit_Frame_Req_Pod) -> [LAYER_HIT_FRAME_REQ_POD_BYTE_SIZE]u8 {
	return encode_u64(self.frame_query_cx)
}

// Reads exactly `LAYER_HIT_FRAME_REQ_POD_BYTE_SIZE` bytes.
layer_hit_frame_req_pod_from_bytes :: proc(bytes_: []u8) -> (value: Layer_Hit_Frame_Req_Pod, err: Abi_Error) {
	value.frame_query_cx = decode_u64(bytes_) or_return
	return value, nil
}

// `mln_plugin_member_parse_req` (8 bytes).
Member_Parse_Req_Pod :: struct {
	compile_cx: u64,
}

MEMBER_PARSE_REQ_POD_BYTE_SIZE :: 8

@(require_results)
member_parse_req_pod_to_bytes :: proc(self: Member_Parse_Req_Pod) -> [MEMBER_PARSE_REQ_POD_BYTE_SIZE]u8 {
	return encode_u64(self.compile_cx)
}

// Reads exactly `MEMBER_PARSE_REQ_POD_BYTE_SIZE` bytes.
member_parse_req_pod_from_bytes :: proc(bytes_: []u8) -> (value: Member_Parse_Req_Pod, err: Abi_Error) {
	value.compile_cx = decode_u64(bytes_) or_return
	return value, nil
}

// `mln_plugin_feature_transform_plan_req` (16 bytes).
Feature_Transform_Plan_Req_Pod :: struct {
	style_view: u64,
	plan:       u64,
}

FEATURE_TRANSFORM_PLAN_REQ_POD_BYTE_SIZE :: 16

@(require_results)
feature_transform_plan_req_pod_to_bytes :: proc(
	self: Feature_Transform_Plan_Req_Pod,
) -> [FEATURE_TRANSFORM_PLAN_REQ_POD_BYTE_SIZE]u8 {
	buf: [FEATURE_TRANSFORM_PLAN_REQ_POD_BYTE_SIZE]u8
	write_u64(buf[:], 0, self.style_view)
	write_u64(buf[:], 8, self.plan)
	return buf
}

feature_transform_plan_req_pod_from_bytes :: proc(
	bytes_: []u8,
) -> (
	value: Feature_Transform_Plan_Req_Pod,
	err: Abi_Error,
) {
	if len(bytes_) < FEATURE_TRANSFORM_PLAN_REQ_POD_BYTE_SIZE {
		return {}, Abi_Error_Invalid_Pod_Length{expected = FEATURE_TRANSFORM_PLAN_REQ_POD_BYTE_SIZE, actual = len(bytes_)}
	}
	return {style_view = read_u64(bytes_, 0), plan = read_u64(bytes_, 8)}, nil
}

// `mln_plugin_feature_transform_run_req` (16 bytes).
Feature_Transform_Run_Req_Pod :: struct {
	cx:      u64,
	builder: u64,
}

FEATURE_TRANSFORM_RUN_REQ_POD_BYTE_SIZE :: 16

@(require_results)
feature_transform_run_req_pod_to_bytes :: proc(
	self: Feature_Transform_Run_Req_Pod,
) -> [FEATURE_TRANSFORM_RUN_REQ_POD_BYTE_SIZE]u8 {
	buf: [FEATURE_TRANSFORM_RUN_REQ_POD_BYTE_SIZE]u8
	write_u64(buf[:], 0, self.cx)
	write_u64(buf[:], 8, self.builder)
	return buf
}

feature_transform_run_req_pod_from_bytes :: proc(
	bytes_: []u8,
) -> (
	value: Feature_Transform_Run_Req_Pod,
	err: Abi_Error,
) {
	if len(bytes_) < FEATURE_TRANSFORM_RUN_REQ_POD_BYTE_SIZE {
		return {}, Abi_Error_Invalid_Pod_Length{expected = FEATURE_TRANSFORM_RUN_REQ_POD_BYTE_SIZE, actual = len(bytes_)}
	}
	return {cx = read_u64(bytes_, 0), builder = read_u64(bytes_, 8)}, nil
}

// `mln_plugin_sprite_render_req` (24 bytes).
Sprite_Render_Req_Pod :: struct {
	resources: u64,
	draws:     u64,
	time_ns:   Maybe(i64), // nil crosses as the least `i64`.
}

SPRITE_RENDER_REQ_POD_BYTE_SIZE :: 24

@(require_results)
sprite_render_req_pod_to_bytes :: proc(self: Sprite_Render_Req_Pod) -> [SPRITE_RENDER_REQ_POD_BYTE_SIZE]u8 {
	buf: [SPRITE_RENDER_REQ_POD_BYTE_SIZE]u8
	write_u64(buf[:], 0, self.resources)
	write_u64(buf[:], 8, self.draws)
	write_i64(buf[:], 16, self.time_ns.? or_else min(i64))
	return buf
}

sprite_render_req_pod_from_bytes :: proc(bytes_: []u8) -> (value: Sprite_Render_Req_Pod, err: Abi_Error) {
	if len(bytes_) != SPRITE_RENDER_REQ_POD_BYTE_SIZE {
		return {}, Abi_Error_Invalid_Pod_Length{expected = SPRITE_RENDER_REQ_POD_BYTE_SIZE, actual = len(bytes_)}
	}
	value = {
		resources = read_u64(bytes_, 0),
		draws     = read_u64(bytes_, 8),
	}
	if time_ns := read_i64(bytes_, 16); time_ns != min(i64) {
		value.time_ns = time_ns
	}
	return value, nil
}
