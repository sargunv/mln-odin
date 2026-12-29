package mln_backends_gl

// The precision that GL ES reads each block member, attribute and sampler
// at, as the program's GL ES declarations say (`mln_gfx.Glsl_Es_Declarations`):
// what they don't name is `highp`, but a pad, which no shader reads, is
// `lowp`, and a sampler has GL ES's default, `lowp`.

import "core:slice"
import "core:strings"
import mln_gfx "mln:gfx"

// The precision of `member` of `block`, of a program of `declarations`.
@(private)
@(require_results)
precision_member :: proc(
	declarations: ^mln_gfx.Glsl_Es_Declarations,
	block: ^mln_gfx.Block,
	member: mln_gfx.Member,
) -> mln_gfx.Precision {
	// A pad, which fills a gap in its block.
	if strings.has_prefix(member.name, "pad") {
		return .Low
	}
	for of in declarations.members {
		if of.block.name == block.name && slice.contains(of.names, member.name) {
			return of.precision
		}
	}
	return .High
}

// The precision of `attribute`, of a program of `declarations`.
@(private)
@(require_results)
precision_attribute :: proc(
	declarations: ^mln_gfx.Glsl_Es_Declarations,
	attribute: ^mln_gfx.Attribute,
) -> mln_gfx.Precision {
	for of in declarations.attributes {
		if slice.contains(of.names, attribute.name) {
			return of.precision
		}
	}
	return .High
}

// Whether the sampler of `texture`, of a program of `declarations`, is
// `highp` rather than GL ES's default.
@(private)
@(require_results)
precision_highp_sampler :: proc(
	declarations: ^mln_gfx.Glsl_Es_Declarations,
	texture: ^mln_gfx.Program_Texture,
) -> bool {
	return slice.contains(declarations.highp_samplers, texture.name)
}
