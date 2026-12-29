#+test
#+private file
package mln_tools_wgsl_test

import "core:fmt"
import "core:hash"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

import mln_gfx "mln:gfx"
import "mln:support/testkit"

// `<length>:<FNV-1a 64>` of `text`, in temp memory.
digest :: proc(text: string) -> string {
	return fmt.tprintf("%d:%016x", len(text), hash.fnv64a(transmute([]u8)text))
}

// The names after the `HAS_UNIFORM_u_` that `source` tests: sorted, each once,
// in temp memory.
uniforms :: proc(source: ^mln_gfx.Wgsl_Source) -> []string {
	names := make([dynamic]string, context.temp_allocator)
	for text in ([?]Maybe(string){source.prelude, source.vertex, source.fragment}) {
		rest := text.? or_else ""
		for {
			start := strings.index(rest, mln_gfx.UNIFORM_DEFINE_PREFIX)
			if start < 0 {
				break
			}
			rest = rest[start + len(mln_gfx.UNIFORM_DEFINE_PREFIX):]
			end := 0
			for end < len(rest) {
				switch rest[end] {
				case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_':
					end += 1
					continue
				}
				break
			}
			append(&names, rest[:end])
			rest = rest[end:]
		}
	}
	slice.sort(names[:])
	return slice.unique(names[:])
}

// A variant's defines read a property from its uniform only where the
// program declares it.
@(test)
port__lib__every_program_declares_the_properties_its_wgsl_reads_from_uniforms :: proc(t: ^testing.T) {
	testkit.begin(t)
	all, err := programs(context.temp_allocator)
	if !testing.expectf(t, err == nil, "%v", err) do return
	for program in all {
		declared := make([dynamic]string, context.temp_allocator)
		for property in program.program.properties {
			append(&declared, string(property))
		}
		slice.sort(declared[:])
		read := uniforms(program.source)
		testing.expectf(t, slice.equal(read, declared[:]), "%s: %v, not %v", program.program.name, read, declared)
	}
}

// Every variant's text and bindings are what the oracle's are
// (testdata/README.md).
@(test)
port__lib__the_shaders_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden, read_err := os.read_entire_file(testkit.package_file("testdata/shaders.txt"), context.temp_allocator)
	if !testing.expectf(t, read_err == nil, "shaders.txt: %v", read_err) do return
	all, err := programs(context.temp_allocator)
	if !testing.expectf(t, err == nil, "%v", err) do return
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintfln(&b, "mipmaps render %s", digest(mln_gfx.WEBGPU_MIPMAP_SHADER))
	fmt.sbprintfln(&b, "mipmaps compute %s", digest(mln_gfx.WEBGPU_MIPMAP_COMPUTE_SHADER))
	for &program in all {
		fmt.sbprintfln(&b, "program %s", program.program.name)
		for projection in program.variants {
			for &key in variant_keys(&program, projection, context.temp_allocator) {
				if !write_variant(t, &b, &program, &key) do return
			}
		}
	}
	made, rusts := strings.to_string(b), string(golden)
	line := 1
	for made != rusts {
		ours, _, our_rest := strings.partition(made, "\n")
		theirs, _, their_rest := strings.partition(rusts, "\n")
		if ours != theirs {
			testing.expectf(t, false, "shaders.txt:%d:\n%s, not\n%s", line, ours, theirs)
			return
		}
		made, rusts = our_rest, their_rest
		line += 1
	}
}

// Writes the lines of a variant as shaders.txt has them.
write_variant :: proc(t: ^testing.T, b: ^strings.Builder, program: ^Wgsl_Program, key: ^mln_gfx.Shader_Key) -> bool {
	name := mln_gfx.projection_variant_debug_names[key.projection]
	for immediates in ([2]bool{false, true}) {
		shader, err := mln_gfx.webgpu_specialize(key, program.source, immediates, context.temp_allocator)
		if !testing.expectf(t, err == nil, "%s: %v", variant_name(key), err) do return false
		vertex, fragment := digest(shader.vertex), digest(shader.fragment)
		declaration := &shader.declaration
		if immediates {
			if _, immediate := declaration.index.(mln_gfx.Webgpu_Draw_Index_Immediate); immediate {
				fmt.sbprintfln(b, "    immediate %s %s", vertex, fragment)
			}
			continue
		}
		index := "-"
		if group, uniform := declaration.index.(mln_gfx.Webgpu_Draw_Index_Uniform); uniform {
			index = fmt.tprint(u32(group))
		}
		fmt.sbprintf(b, "  %s [%s] %s %s index=%s buffers=", name, variant_defines(key), vertex, fragment, index)
		write_bindings(b, declaration.buffers)
		strings.write_string(b, " textures=")
		write_bindings(b, declaration.textures)
		strings.write_byte(b, '\n')
	}
	return true
}

write_bindings :: proc(b: ^strings.Builder, entries: []mln_gfx.Webgpu_Layout_Entry) {
	visibilities := [mln_gfx.Stages]string {
		.Vertex   = "vertex",
		.Fragment = "fragment",
		.Both     = "both",
	}
	kinds := [mln_gfx.Webgpu_Binding_Kind]string {
		.Uniform            = "uniform",
		.Storage            = "storage",
		.Filtering          = "filtering",
		.Non_Filtering      = "non-filtering",
		.Comparison         = "comparison",
		.Depth              = "depth",
		.Float              = "float",
		.Unfilterable_Float = "unfilterable-float",
	}
	for entry, i in entries {
		if i > 0 {
			strings.write_byte(b, ',')
		}
		fmt.sbprintf(b, "%d:%s:%s", entry.binding, visibilities[entry.visibility], kinds[entry.kind])
	}
}
