#+test
#+private file
package mln_engine

import "core:fmt"
import "core:hash"
import "core:os"
import "core:strings"
import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support/testkit"
import mln_wire "mln:wire"

@(test)
render__pass__tests__passes_read_back_what_they_wrote_and_reject_unknown_bits :: proc(t: ^testing.T) {
	testkit.begin(t)
	for passes in ([?]Passes{{}, {.Opaque}, {.Translucent}, PASSES_ALL}) {
		passes := passes
		w := mln_wire.writer_make()
		passes_write(&passes, &w)
		bytes_, err := mln_wire.writer_finish(w)
		defer delete(bytes_)
		testing.expect(t, err == nil)
		r := mln_wire.Reader {
			bytes = bytes_[:],
		}
		value, ok := passes_read(Passes, &r)
		testing.expect(t, ok)
		testing.expect_value(t, value, passes)
	}
	for bits in ([?]u8{1 << 2, 0xFF}) {
		bits := bits
		w := mln_wire.writer_make()
		mln_wire.u8_write(&bits, &w)
		bytes_, err := mln_wire.writer_finish(w)
		defer delete(bytes_)
		testing.expect(t, err == nil)
		r := mln_wire.Reader {
			bytes = bytes_[:],
		}
		_, ok := passes_read(Passes, &r)
		testing.expectf(t, !ok, "%#x", bits)
	}
}

// The oracle's text of a `Variants`, of those that the engine's programs name.
variants_text :: proc(variants: mln_gfx.Variants) -> string {
	#partial switch v in variants {
	case mln_gfx.Variants_All:
		return "All"
	case string:
		return fmt.tprintf("Defined(%q)", v)
	}
	return "?"
}

// The oracle's text of a `Member_Type`.
member_type_text :: proc(ty: mln_gfx.Member_Type) -> string {
	switch v in ty {
	case mln_gfx.Member_Type_Float:
		return "Float"
	case mln_gfx.Member_Type_Int:
		return "Int"
	case mln_gfx.Member_Type_Uint:
		return "Uint"
	case mln_gfx.Member_Type_Vec2:
		return "Vec2"
	case mln_gfx.Member_Type_Vec3:
		return "Vec3"
	case mln_gfx.Member_Type_Vec4:
		return "Vec4"
	case mln_gfx.Member_Type_Uvec4:
		return "UVec4"
	case mln_gfx.Member_Type_Mat4:
		return "Mat4"
	case int:
		return fmt.tprintf("Vec4Array(%d)", v)
	}
	return ""
}

// The engine's own programs against the oracle's: what each reads and its MSL
// (testdata/engine-shaders-01/README.md).
@(test)
port__shaders__programs_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	stages, formats := mln_gfx.stages_debug_names, mln_gfx.attribute_data_type_debug_names
	reads, projections := mln_gfx.texture_read_debug_names, mln_gfx.projection_debug_names
	variant_names, blends := mln_gfx.projection_variant_debug_names, layer_composite_blend_mode_debug_names
	b := strings.builder_make(context.temp_allocator)
	for stands in ([2]bool{false, true}) {
		names := make([dynamic]string, context.temp_allocator)
		for variant in projection_variants(stands) {
			append(&names, variant_names[variant])
		}
		fmt.sbprintf(&b, "variants %v [%s]\n", stands, strings.join(names[:], ", ", context.temp_allocator))
	}
	for mode in Layer_Composite_Blend_Mode {
		fmt.sbprintf(&b, "blend %s %d\n", blends[mode], i32(mode))
	}
	for program, index in programs[:] {
		fmt.sbprintf(&b, "program %s\n", program.name)
		if index >= 6 {
			continue // the terrain's and the shadow's
		}
		paint_params := "None" if program.paint_params == nil else "Some"
		fmt.sbprintf(&b, "reads %s %s %v\n", projections[program.projection], paint_params, program.clip_layer_depth)
		for a in program.attributes {
			fmt.sbprintf(&b, "attribute %s %s %s\n", a.name, formats[a.format], variants_text(a.variants))
		}
		testing.expect_value(t, len(program.instance_attributes), 0)
		for x in program.textures {
			fmt.sbprintf(
				&b,
				"texture %s %s %s %s\n",
				x.name,
				reads[x.read],
				stages[x.stages],
				variants_text(x.variants),
			)
		}
		for buffer in program.buffers {
			id, is_block := buffer.id.(mln_gfx.Block_Binding)
			uniform, is_uniform := buffer.kind.(mln_gfx.Buffer_Kind_Uniform)
			testing.expect(t, is_block && is_uniform)
			block := (^mln_gfx.Block)(uniform)
			fmt.sbprintf(&b, "uniform %s Block(BlockBinding(%d)) %s ", buffer.name, u8(id), stages[buffer.stages])
			fmt.sbprintf(&b, "%s %s %d\n", variants_text(buffer.variants), block.name, block.size)
			for m in block.members {
				fmt.sbprintf(&b, "member %s %s %d\n", m.name, member_type_text(m.ty), m.offset)
			}
		}
		fmt.sbprintf(&b, "properties %d\n", len(program.properties))
		defines := make([dynamic]string, context.temp_allocator)
		for define in program.defines {
			append(&defines, fmt.tprintf("%q", define))
		}
		fmt.sbprintf(&b, "defines [%s]\n", strings.join(defines[:], ", ", context.temp_allocator))
		msl := program.sources.msl
		fmt.sbprintf(&b, "msl %s %s %v ", msl.vertex_main_function, msl.fragment_main_function, msl.fast_math)
		fmt.sbprintf(&b, "%d %016x\n", len(msl.source), hash.fnv64a(transmute([]u8)msl.source))
	}

	path := testkit.package_file("testdata/engine-shaders-01/programs.txt")
	want, err := os.read_entire_file(path, context.temp_allocator)
	testing.expectf(t, err == nil, "%s: %v", path, err)
	got, want_text := strings.to_string(b), string(want)
	for {
		got_line, got_ok := strings.split_lines_iterator(&got)
		want_line, want_ok := strings.split_lines_iterator(&want_text)
		if !got_ok && !want_ok {
			break
		}
		testing.expect_value(t, got_line, want_line)
	}
}
