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
	gl.Uniform4fv = proc "c" (location, count: i32, values: [^]f32) {
		record(location, values, int(count) * 4)
	}
	gl.Uniform4uiv = proc "c" (location, count: i32, values: [^]u32) {
		record(location, values, int(count) * 4)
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
	MATRIX, COLOR, OFFSET, OPACITY, FLAGS :: 1, 2, 3, 4, 5
	block := Block {
		size = 96,
	}
	defer delete(block.values)
	defer delete(block.uniforms)
	append(&block.uniforms, Block_Uniform{MATRIX, 0, .Mat4, 1})
	append(&block.uniforms, Block_Uniform{COLOR, 64, .Vec4, 1})
	append(&block.uniforms, Block_Uniform{OFFSET, 80, .Vec2, 1})
	append(&block.uniforms, Block_Uniform{OPACITY, 88, .Float, 1})
	append(&block.uniforms, Block_Uniform{FLAGS, 92, .Int, 1})
	bits :: proc(value: f32) -> u32 {return transmute(u32)value}
	data := [24]u32 {
		0  = bits(1),
		16 = bits(0.5),
		20 = bits(2),
		22 = bits(0.75),
		23 = 3,
	}

	testing.expect(t, slice.equal(set(&block, &gl, data[:]), []i32{MATRIX, COLOR, OFFSET, OPACITY, FLAGS}))
	testing.expect_value(t, len(set(&block, &gl, data[:])), 0)
	data[15] = bits(4)
	testing.expect(t, slice.equal(set(&block, &gl, data[:]), []i32{MATRIX}))
	testing.expect_value(t, recorded.words[0][15], bits(4))
	data[22] = bits(0)
	testing.expect(t, slice.equal(set(&block, &gl, data[:]), []i32{OPACITY}))
	data[22] = bits(-0.0)
	testing.expect(t, slice.equal(set(&block, &gl, data[:]), []i32{OPACITY}))
}
