#+test
#+private file
package mln_engine

import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"

// A context that renders for hours writes more uniform buffers than an
// `i32` counts.
@(test)
draw__buffer__tests__writes_keep_counting_past_i32_max :: proc(t: ^testing.T) {
	testkit.begin(t)
	stats := mln_gfx.Rendering_Stats {
		num_uniform_updates = 0x7fff_ffff,
	}
	count_write(&stats, .Uniform, 4, false)
	testing.expect(t, stats.num_uniform_updates > 0x7fff_ffff)
}

// The release-on-drop contract of a buffer (buffer.rs `impl Drop for Buffer`),
// owned or shared: it goes to the queue once, with the bytes it takes.
@(test)
port__draw__buffer__a_dropped_buffer_is_released_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	released := support.arc_create(release_queue_default(), release_queue_destroy)
	defer support.arc_release(released)
	batch := make([dynamic]Draw_Release)
	defer delete(batch)

	id := mln_gfx.Buffer_Id {
		map_ = 3,
	}
	owned := buffer_make(id, .Uniform, 7, released)
	buffer_destroy(&owned)
	buffer_destroy(&owned)
	release_queue_take_into(released, &batch)
	testing.expect_value(t, len(batch), 1)
	if len(batch) == 1 {
		testing.expect(t, batch[0] == Draw_Release_Buffer{id, .Uniform, 256})
	}
	clear(&batch)

	shared := support.arc_create(buffer_make(id, .Vertex, 7, released), buffer_destroy)
	other := support.arc_clone(shared)
	support.arc_release(shared)
	release_queue_take_into(released, &batch)
	testing.expect_value(t, len(batch), 0)
	support.arc_release(other)
	release_queue_take_into(released, &batch)
	testing.expect_value(t, len(batch), 1)
	if len(batch) == 1 {
		testing.expect(t, batch[0] == Draw_Release_Buffer{id, .Vertex, 8})
	}
}

// The bytes a buffer takes: at least one word, or one uniform block's
// alignment.
@(test)
port__draw__buffer__buffers_take_whole_words_and_blocks :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, allocated_size(.Vertex, 0), 4)
	testing.expect_value(t, allocated_size(.Index, 1), 4)
	testing.expect_value(t, allocated_size(.Vertex, 4), 4)
	testing.expect_value(t, allocated_size(.Index, 5), 8)
	testing.expect_value(t, allocated_size(.Uniform, 0), 256)
	testing.expect_value(t, allocated_size(.Storage, 256), 256)
	testing.expect_value(t, allocated_size(.Uniform, 257), 512)
}

// The live buffers of each kind and of all, with the bytes they take, which
// stop at 0 and at the largest size.
@(test)
port__draw__buffer__live_buffers_count_by_their_usage :: proc(t: ^testing.T) {
	testkit.begin(t)
	stats := mln_gfx.Rendering_Stats{}
	count(&stats, .Vertex, 8, 1)
	count(&stats, .Index, 4, 1)
	count(&stats, .Uniform, 256, 2)
	count(&stats, .Storage, 256, 1)
	testing.expect_value(t, stats.num_buffers, 5)
	testing.expect_value(t, stats.mem_buffers, 780)
	testing.expect_value(t, stats.num_vertex_buffers, 1)
	testing.expect_value(t, stats.mem_vertex_buffers, 8)
	testing.expect_value(t, stats.num_index_buffers, 1)
	testing.expect_value(t, stats.mem_index_buffers, 4)
	testing.expect_value(t, stats.num_uniform_buffers, 3)
	testing.expect_value(t, stats.mem_uniform_buffers, 768)

	count(&stats, .Storage, 256, -1)
	count(&stats, .Vertex, 100, -1)
	testing.expect_value(t, stats.num_buffers, 3)
	testing.expect_value(t, stats.mem_buffers, 424)
	testing.expect_value(t, stats.num_vertex_buffers, 0)
	testing.expect_value(t, stats.mem_vertex_buffers, 0)
	testing.expect_value(t, stats.num_uniform_buffers, 2)
	testing.expect_value(t, stats.mem_uniform_buffers, 512)

	count(&stats, .Index, max(int), 1)
	testing.expect_value(t, stats.mem_index_buffers, max(int))
	testing.expect_value(t, stats.mem_buffers, max(int))
}

// Which writes count, and where: an empty one nowhere, the first of a vertex or
// index buffer nowhere, and a uniform or storage buffer's apart from the
// others.
@(test)
port__draw__buffer__writes_count_by_their_usage :: proc(t: ^testing.T) {
	testkit.begin(t)
	stats := mln_gfx.Rendering_Stats{}
	count_write(&stats, .Uniform, 0, true)
	count_write(&stats, .Vertex, 0, true)
	count_write(&stats, .Vertex, 8, false)
	count_write(&stats, .Index, 6, false)
	testing.expect_value(t, stats, mln_gfx.Rendering_Stats{})

	count_write(&stats, .Vertex, 8, true)
	count_write(&stats, .Index, 6, true)
	count_write(&stats, .Uniform, 16, false)
	count_write(&stats, .Storage, 4, true)
	expected := mln_gfx.Rendering_Stats {
		buffer_updates       = 2,
		buffer_obj_updates   = 2,
		buffer_update_bytes  = 14,
		vertex_update_bytes  = 8,
		index_update_bytes   = 6,
		num_uniform_updates  = 2,
		uniform_update_bytes = 20,
	}
	testing.expect_value(t, stats, expected)
}
