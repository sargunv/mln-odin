#+test
#+private file
package mln_backends_gl

import "core:slice"
import "core:testing"

import "mln:support/testkit"

// Has the thread's calls queued in a new queue, and those that it runs forgotten.
open_commands :: proc() {
	commands = new(Commands, context.temp_allocator)
	commands.run = forget_commands
}

forget_commands :: proc "c" () {
	commands.active_texture = 0
	commands.word_count = 0
	commands.byte_count = 0
}

queued_words :: proc() -> []u32 {
	return commands.words[:commands.word_count]
}

queued_bytes :: proc() -> []u8 {
	return commands.bytes[:commands.byte_count]
}

bits_of :: proc(value: f32) -> u32 {
	return transmute(u32)value
}

@(test)
web_cmd__tests__fuses_only_adjacent_2d_texture_binds :: proc(t: ^testing.T) {
	testkit.begin(t)
	open_commands()
	defer commands = nil

	queue_active_texture(GL_TEXTURE0 + 2)
	queue_bind_texture(GL_TEXTURE_2D, 7)
	testing.expect(t, slice.equal(queued_words(), []u32{u32(Command.Bind_Texture_2d), GL_TEXTURE0 + 2, 7}))

	run_commands()
	queue_active_texture(GL_TEXTURE0)
	queue_enable(GL_BLEND)
	queue_bind_texture(GL_TEXTURE_2D, 3)
	testing.expect(
		t,
		slice.equal(
			queued_words(),
			[]u32 {
				u32(Command.Active_Texture),
				GL_TEXTURE0,
				u32(Command.Enable),
				GL_BLEND,
				u32(Command.Bind_Texture),
				GL_TEXTURE_2D,
				3,
			},
		),
	)

	run_commands()
	queue_active_texture(GL_TEXTURE0 + 1)
	queue_bind_texture(GL_TEXTURE_EXTERNAL_OES, 9)
	testing.expect(
		t,
		slice.equal(
			queued_words(),
			[]u32{u32(Command.Active_Texture), GL_TEXTURE0 + 1, u32(Command.Bind_Texture), GL_TEXTURE_EXTERNAL_OES, 9},
		),
	)
}

@(test)
web_cmd__tests__encodes_signed_float_bitmask_and_variable_length_commands :: proc(t: ^testing.T) {
	testkit.begin(t)
	open_commands()
	defer commands = nil

	vector := [4]f32{1, 2, 3, 4}
	integers := [4]u32{10, 20, 30, 40}
	matrix_: [16]f32
	slice.fill(matrix_[:], 1)
	attachments := [2]u32{GL_DEPTH_ATTACHMENT, GL_STENCIL_ATTACHMENT}
	queue_uniform_1i(4, -12)
	queue_uniform_1ui(5, 42)
	queue_uniform_1f(6, 1.5)
	queue_uniform_2f(7, 2, -3)
	queue_uniform_3f(8, 0.5, 0.25, 0.75)
	testing.expect(t, queue_uniform_vectors(.Uniform_4fv, 9, 1, cast([^]u32)raw_data(vector[:])))
	testing.expect(t, queue_uniform_vectors(.Uniform_4uiv, 10, 1, raw_data(integers[:])))
	queue_uniform_matrix(11, raw_data(matrix_[:]))
	queue_viewport(-10, -20, 640, 480)
	queue_depth_range(0.125, 0.875)
	queue_color_mask(true, false, true, false)
	queue_invalidate_framebuffer(GL_FRAMEBUFFER, 2, raw_data(attachments[:]))
	queue_draw_elements_instanced(GL_TRIANGLE_STRIP, 6, GL_UNSIGNED_SHORT, nil, 4)

	expected := make([dynamic]u32, context.temp_allocator)
	append(&expected, u32(Command.Uniform_1i), 4, 0xffff_fff4)
	append(&expected, u32(Command.Uniform_1ui), 5, 42)
	append(&expected, u32(Command.Uniform_1f), 6, bits_of(1.5))
	append(&expected, u32(Command.Uniform_2f), 7, bits_of(2), bits_of(-3))
	append(&expected, u32(Command.Uniform_3f), 8, bits_of(0.5), bits_of(0.25), bits_of(0.75))
	append(&expected, u32(Command.Uniform_4fv), 9, 4, bits_of(1), bits_of(2), bits_of(3), bits_of(4))
	append(&expected, u32(Command.Uniform_4uiv), 10, 4, 10, 20, 30, 40)
	append(&expected, u32(Command.Uniform_Matrix_4fv), 11)
	for _ in 0 ..< 16 {
		append(&expected, bits_of(1))
	}
	append(&expected, u32(Command.Viewport), 0xffff_fff6, 0xffff_ffec, 640, 480)
	append(&expected, u32(Command.Depth_Range), bits_of(0.125), bits_of(0.875))
	append(&expected, u32(Command.Color_Mask), 0b0101)
	append(&expected, u32(Command.Invalidate_Framebuffer), GL_FRAMEBUFFER, 2)
	append(&expected, GL_DEPTH_ATTACHMENT, GL_STENCIL_ATTACHMENT)
	append(&expected, u32(Command.Draw_Elements_Instanced), GL_TRIANGLE_STRIP, 6, GL_UNSIGNED_SHORT, 0, 4)
	testing.expect(t, slice.equal(queued_words(), expected[:]))
}

@(test)
web_cmd__tests__buffer_sub_data_tracks_offsets_skips_empty_and_rejects_oversized :: proc(t: ^testing.T) {
	testkit.begin(t)
	open_commands()
	defer commands = nil

	testing.expect(t, queue_buffer_sub_data(GL_UNIFORM_BUFFER, 0, nil))
	testing.expect_value(t, commands.word_count, 0)

	testing.expect(t, queue_buffer_sub_data(GL_UNIFORM_BUFFER, 16, []u8{1, 2, 3, 4}))
	testing.expect(t, queue_buffer_sub_data(GL_ARRAY_BUFFER, 32, []u8{5, 6}))
	Write :: u32(Command.Buffer_Sub_Data)
	testing.expect(
		t,
		slice.equal(queued_words(), []u32{Write, GL_UNIFORM_BUFFER, 16, 0, 4, Write, GL_ARRAY_BUFFER, 32, 4, 2}),
	)
	testing.expect(t, slice.equal(queued_bytes(), []u8{1, 2, 3, 4, 5, 6}))

	oversized := make([]u8, MAX_QUEUED_WRITE + 1, context.temp_allocator)
	testing.expect(t, !queue_buffer_sub_data(GL_ARRAY_BUFFER, 0, oversized))
	testing.expect(t, slice.equal(queued_bytes(), []u8{1, 2, 3, 4, 5, 6}))

	run_commands()
	chunk := oversized[:MAX_QUEUED_WRITE]
	for _ in 0 ..< COMMAND_BYTES / MAX_QUEUED_WRITE {
		testing.expect(t, queue_buffer_sub_data(GL_UNIFORM_BUFFER, 0, chunk))
	}
	testing.expect_value(t, commands.byte_count, COMMAND_BYTES)
	// A write with no room left has the queue run, and starts the next one.
	testing.expect(t, queue_buffer_sub_data(GL_UNIFORM_BUFFER, 0, []u8{1}))
	testing.expect(t, slice.equal(queued_words(), []u32{Write, GL_UNIFORM_BUFFER, 0, 0, 1}))
	testing.expect(t, slice.equal(queued_bytes(), []u8{1}))
}

@(test)
web_cmd__tests__buffer_data_handles_empty_inline_and_oversized_payloads :: proc(t: ^testing.T) {
	testkit.begin(t)
	open_commands()
	defer commands = nil

	testing.expect(t, queue_buffer_data(GL_ARRAY_BUFFER, nil, GL_STATIC_DRAW))
	testing.expect(
		t,
		slice.equal(queued_words(), []u32{u32(Command.Buffer_Data_Size), GL_ARRAY_BUFFER, 0, GL_STATIC_DRAW}),
	)
	testing.expect_value(t, commands.byte_count, 0)

	run_commands()
	testing.expect(t, queue_buffer_data(GL_ARRAY_BUFFER, []u8{1, 2, 3, 4}, GL_STATIC_DRAW))
	testing.expect(t, queue_buffer_data(GL_ELEMENT_ARRAY_BUFFER, []u8{5, 6}, GL_STATIC_DRAW))
	Fill :: u32(Command.Buffer_Data)
	testing.expect(
		t,
		slice.equal(
			queued_words(),
			[]u32{Fill, GL_ARRAY_BUFFER, GL_STATIC_DRAW, 0, 4, Fill, GL_ELEMENT_ARRAY_BUFFER, GL_STATIC_DRAW, 4, 2},
		),
	)
	testing.expect(t, slice.equal(queued_bytes(), []u8{1, 2, 3, 4, 5, 6}))

	oversized := make([]u8, MAX_QUEUED_WRITE + 1, context.temp_allocator)
	testing.expect(t, !queue_buffer_data(GL_ARRAY_BUFFER, oversized, GL_STATIC_DRAW))
	testing.expect(t, slice.equal(queued_bytes(), []u8{1, 2, 3, 4, 5, 6}))
}

@(test)
port__a_full_queue_runs_before_the_next_call :: proc(t: ^testing.T) {
	testkit.begin(t)
	open_commands()
	defer commands = nil

	for _ in 0 ..< COMMAND_WORDS / 2 {
		queue_enable(GL_BLEND)
	}
	testing.expect_value(t, commands.word_count, COMMAND_WORDS)
	queue_disable(GL_BLEND)
	testing.expect(t, slice.equal(queued_words(), []u32{u32(Command.Disable), GL_BLEND}))

	// More than the queue ever has room for is the caller's to send.
	values := make([]u32, COMMAND_WORDS, context.temp_allocator)
	testing.expect(t, !queue_uniform_vectors(.Uniform_4uiv, 0, COMMAND_WORDS / 4, raw_data(values)))
}
