#+test
#+private file
package mln_backends_gl

import "base:intrinsics"
import "core:slice"
import "core:testing"

import "mln:support/testkit"

// The locations of the uniforms that `block_set` set, and the words it set them to.
Recorded :: struct {
	locations: [8]i32,
	words:     [8][16]u32,
	count:     int,
}

@(thread_local)
recorded: Recorded

record :: proc "contextless" (location: i32, values: rawptr, count: int) {
	recorded.locations[recorded.count] = location
	intrinsics.mem_copy(&recorded.words[recorded.count], values, count * size_of(u32))
	recorded.count += 1
}

// A GL whose uniforms `recorded` takes.
recording_gl :: proc() -> (gl: Gl) {
	gl.Uniform1f = proc "c" (location: i32, value: f32) {
		value := value
		record(location, &value, 1)
	}
	gl.Uniform1i = proc "c" (location, value: i32) {
		value := value
		record(location, &value, 1)
	}
	gl.Uniform1ui = proc "c" (location: i32, value: u32) {
		value := value
		record(location, &value, 1)
	}
	gl.Uniform2f = proc "c" (location: i32, x, y: f32) {
		value := [2]f32{x, y}
		record(location, &value, 2)
	}
	gl.Uniform3f = proc "c" (location: i32, x, y, z: f32) {
		value := [3]f32{x, y, z}
		record(location, &value, 3)
	}
	gl.Uniform4f = proc "c" (location: i32, x, y, z, w: f32) {
		value := [4]f32{x, y, z, w}
		record(location, &value, 4)
	}
	gl.Uniform4fv = proc "c" (location, count: i32, values: [^]f32) {
		record(location, values, int(count) * 4)
	}
	gl.Uniform4ui = proc "c" (location: i32, x, y, z, w: u32) {
		value := [4]u32{x, y, z, w}
		record(location, &value, 4)
	}
	gl.UniformMatrix4fv = proc "c" (location, count: i32, transpose: bool, values: [^]f32) {
		record(location, values, int(count) * 16)
	}
	return gl
}

// Sets `block` to another version of `data`, and returns the locations of the uniforms that
// that set, until the next call.
set :: proc(block: ^Block, gl: ^Gl, data: []u32) -> []i32 {
	recorded = {}
	block_set(block, gl, {version = block.source.version + 1}, slice.to_bytes(data))
	return recorded.locations[:recorded.count]
}

// A block's uniforms are set again only where their bits changed, as those of a zero of the
// other sign did.
@(test)
gpu__uniform_dedup_tests__struct_upload_only_emits_fields_whose_words_changed :: proc(t: ^testing.T) {
	testkit.begin(t)
	gl := recording_gl()
	MATRIX, COLOR, OFFSET, OPACITY, FLAGS, BITS :: 1, 2, 3, 4, 5, 6
	block := Block {
		size = 112,
	}
	defer delete(block.values)
	defer delete(block.uniforms)
	append(&block.uniforms, Block_Uniform{MATRIX, 0, .Mat4, 1})
	append(&block.uniforms, Block_Uniform{COLOR, 64, .Vec4, 1})
	append(&block.uniforms, Block_Uniform{OFFSET, 80, .Vec2, 1})
	append(&block.uniforms, Block_Uniform{OPACITY, 88, .Float, 1})
	append(&block.uniforms, Block_Uniform{FLAGS, 92, .Int, 1})
	append(&block.uniforms, Block_Uniform{BITS, 96, .Uvec4, 1})
	bits :: proc(value: f32) -> u32 {return transmute(u32)value}
	data := [28]u32 {
		0  = bits(1),
		16 = bits(0.5),
		20 = bits(2),
		22 = bits(0.75),
		23 = 3,
		24 = 0x1234_5678,
	}

	testing.expect(t, slice.equal(set(&block, &gl, data[:]), []i32{MATRIX, COLOR, OFFSET, OPACITY, FLAGS, BITS}))
	testing.expect_value(t, len(set(&block, &gl, data[:])), 0)
	data[15] = bits(4)
	testing.expect(t, slice.equal(set(&block, &gl, data[:]), []i32{MATRIX}))
	testing.expect_value(t, recorded.words[0][15], bits(4))
	data[27] = 99
	testing.expect(t, slice.equal(set(&block, &gl, data[:]), []i32{BITS}))
	testing.expect(t, slice.equal(recorded.words[0][:4], []u32{0x1234_5678, 0, 0, 99}))
	data[22] = bits(0)
	testing.expect(t, slice.equal(set(&block, &gl, data[:]), []i32{OPACITY}))
	data[22] = bits(-0.0)
	testing.expect(t, slice.equal(set(&block, &gl, data[:]), []i32{OPACITY}))
}

// So is the matrix of a flat projection, all that its programs read of it, from bytes at any
// address, and of 0 where there are none.
@(test)
gpu__uniform_dedup_tests__single_mat4_at_zero_deduplicates_and_handles_unaligned_and_short_bytes :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	gl := recording_gl()
	block := Block {
		size = 64,
	}
	defer delete(block.values)
	defer delete(block.uniforms)
	append(&block.uniforms, Block_Uniform{1, 0, .Mat4, 1})
	matrix_ := [16]f32 {
		0  = 1,
		5  = 2,
		10 = 3,
		15 = 1,
	}
	set_bytes :: proc(block: ^Block, gl: ^Gl, data: []u8) -> int {
		recorded = {}
		block_set(block, gl, {version = block.source.version + 1}, data)
		return recorded.count
	}

	testing.expect_value(t, set_bytes(&block, &gl, slice.to_bytes(matrix_[:])), 1)
	testing.expect_value(t, recorded.words[0][5], transmute(u32)f32(2))
	testing.expect_value(t, set_bytes(&block, &gl, slice.to_bytes(matrix_[:])), 0)

	matrix_[12] = -7.5
	unaligned: [65]u8
	copy(unaligned[1:], slice.to_bytes(matrix_[:]))
	testing.expect_value(t, set_bytes(&block, &gl, unaligned[1:]), 1)
	testing.expect_value(t, recorded.words[0][12], transmute(u32)f32(-7.5))

	short: [16]u8
	testing.expect_value(t, set_bytes(&block, &gl, short[:]), 1)
	testing.expect(t, recorded.words[0] == {})
}
