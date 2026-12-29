#+test
#+private file
package mln_backends_gl_tests_unit

import "core:testing"

import mln_gfx "mln:gfx"
import "mln:support/testkit"

// Every member, attribute and texture a program's declarations name is
// one of the program's, so that none of them goes stale.
@(test)
shaders__precision__tests__the_declarations_name_what_their_programs_have :: proc(t: ^testing.T) {
	testkit.begin(t)
	programs := glsl_es_programs()
	testing.expect(t, len(programs) > 0)
	for program in programs {
		declarations := program.sources.glsl_es.declarations
		for of in declarations.members {
			read := of.block == mln_gfx.program_buffer_block(&mln_gfx.paint_params_buffer)
			for &buffer in program.buffers {
				read ||= of.block == mln_gfx.program_buffer_block(&buffer)
			}
			testing.expectf(t, read, "%s: %s is none of its blocks", program.name, of.block.name)
			for name in of.names {
				found := false
				for member in of.block.members {
					found ||= member.name == name
				}
				testing.expectf(t, found, "%s::%s", of.block.name, name)
			}
		}
		for of in declarations.attributes {
			for name in of.names {
				found := false
				locations := mln_gfx.program_locations(program)
				for _, _, attribute in mln_gfx.program_locations_next(&locations) {
					found ||= attribute.name == name
				}
				testing.expectf(t, found, "%s: %s", program.name, name)
			}
		}
		for name in declarations.highp_samplers {
			found := false
			for texture in program.textures {
				found ||= texture.name == name
			}
			testing.expectf(t, found, "%s: %s", program.name, name)
		}
	}
}
