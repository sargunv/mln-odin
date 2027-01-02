#+test
#+private file
package mln_builtins

// The programs of layers_fill_extrusion_programs.odin, with the blocks and the
// MSL text they hold, against the oracle's (the README of
// testdata/layers_fill_extrusion_programs).

import "core:fmt"
import "core:hash"
import "core:os"
import "core:reflect"
import "core:strings"
import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support/testkit"

// A name as the golden file writes it: in lower case without underscores.
plain :: proc(name: string) -> string {
	plain, _ := strings.remove_all(strings.to_lower(name, context.temp_allocator), "_", context.temp_allocator)
	return plain
}

variants_text :: proc(variants: mln_gfx.Variants) -> string {
	switch v in variants {
	case mln_gfx.Variants_All:
		return "All"
	case mln_gfx.Variants_Standing:
		return "Standing"
	case mln_gfx.Variants_Per_Vertex:
		return "PerVertex"
	case string:
		return fmt.tprintf("Defined(%s)", v)
	}
	return ""
}

write_buffer :: proc(out: ^strings.Builder, buffer: ^mln_gfx.Program_Buffer) {
	id: int
	vertices := false
	switch binding in buffer.id {
	case mln_gfx.Block_Binding:
		id = int(binding)
	case mln_gfx.Vertices_Binding:
		id = int(binding)
		vertices = true
	}
	stages := plain(fmt.tprint(buffer.stages))
	fmt.sbprintfln(out, "buffer %d %v %s %s %s", id, vertices, buffer.name, stages, variants_text(buffer.variants))
	block: ^mln_gfx.Block
	switch kind in buffer.kind {
	case mln_gfx.Buffer_Kind_Uniform:
		block = (^mln_gfx.Block)(kind)
		fmt.sbprint(out, " uniform 0")
	case mln_gfx.Buffer_Kind_Draw_Uniform:
		block = (^mln_gfx.Block)(kind)
		fmt.sbprint(out, " draw 0")
	case mln_gfx.Buffer_Kind_Storage:
		block = kind.block
		fmt.sbprintf(out, " storage %d", kind.stride)
	case mln_gfx.Vertex_Word:
		fmt.sbprintfln(out, " vertices %s", plain(fmt.tprint(kind)))
		return
	}
	fmt.sbprintfln(out, " %s %d", block.name, block.size)
	for member in block.members {
		type := plain(fmt.tprint(reflect.union_variant_typeid(member.ty)))
		if at := strings.index(type, "membertype"); at >= 0 {
			type = type[at + len("membertype"):]
		}
		fmt.sbprintfln(out, "  %s %s %d", member.name, type, member.offset)
	}
}

write_program :: proc(out: ^strings.Builder, program: ^mln_gfx.Program) {
	fmt.sbprintfln(out, "PROGRAM %s", program.name)
	for &buffer in program.buffers {
		write_buffer(out, &buffer)
	}
	if stage, ok := program.paint_params.?; ok {
		fmt.sbprintfln(out, "paint_params %s", plain(fmt.tprint(stage)))
	} else {
		fmt.sbprintln(out, "paint_params none")
	}
	fmt.sbprintfln(out, "projection %s %v", plain(fmt.tprint(program.projection)), program.clip_layer_depth)
	for attribute in program.attributes {
		format := plain(fmt.tprint(attribute.format))
		fmt.sbprintfln(out, "attribute %s %s %s", attribute.name, format, variants_text(attribute.variants))
	}
	for attribute in program.instance_attributes {
		format := plain(fmt.tprint(attribute.format))
		fmt.sbprintfln(out, "instance_attribute %s %s %s", attribute.name, format, variants_text(attribute.variants))
	}
	for texture in program.textures {
		read, stages := plain(fmt.tprint(texture.read)), plain(fmt.tprint(texture.stages))
		fmt.sbprintfln(out, "texture %s %s %s %s", texture.name, read, stages, variants_text(texture.variants))
	}
	for property in program.properties {
		fmt.sbprintfln(out, "property %s", string(property))
	}
	for define in program.defines {
		fmt.sbprintfln(out, "define %s", define)
	}
	for define in program.sources.defines {
		fmt.sbprintfln(out, "source define %s", define)
	}
	if msl := program.sources.msl; msl != nil {
		fmt.sbprintfln(
			out,
			"msl %s %s %v %d %016x",
			msl.vertex_main_function,
			msl.fragment_main_function,
			msl.fast_math,
			len(msl.source),
			hash.fnv64a(transmute([]u8)msl.source),
		)
	} else {
		fmt.sbprintln(out, "no msl")
	}
}

@(test)
port__layers__fill_extrusion__programs__hold_what_rust_programs_hold :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := strings.builder_make(context.temp_allocator)
	for program in ([?]^mln_gfx.Program{&programs_fill_extrusion, &programs_fill_extrusion_buffer, &programs_fill_extrusion_instanced, &programs_fill_extrusion_instanced_buffer, &programs_fill_extrusion_wall, &programs_fill_extrusion_wall_buffer, &programs_fill_extrusion_pulled, &programs_fill_extrusion_unified, &programs_fill_extrusion_pattern, &programs_fill_extrusion_pattern_buffer, &programs_fill_extrusion_pattern_instanced, &programs_fill_extrusion_pattern_instanced_buffer, &programs_fill_extrusion_pattern_wall, &programs_fill_extrusion_pattern_wall_buffer, &programs_fill_extrusion_ground_occlusion, &programs_fill_extrusion_ground_occlusion_buffer}) {
		write_program(&out, program)
	}
	path := testkit.package_file("testdata/layers_fill_extrusion_programs/programs.txt")
	file, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.fail_now(t, path)
	}
	want, got := string(file), strings.to_string(out)
	program := ""
	for line in strings.split_lines_iterator(&want) {
		if strings.has_prefix(line, "PROGRAM ") {
			program = line
		}
		found, _ := strings.split_lines_iterator(&got)
		if !testing.expectf(t, found == line, "%s: %q, in Rust %q", program, found, line) {
			return
		}
	}
	testing.expect_value(t, got, "")
}
