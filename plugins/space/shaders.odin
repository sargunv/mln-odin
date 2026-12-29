package mln_plugins_space

// Shaders for both layers. Star positions are uniform in longitude and sine of
// latitude. A separate random draw thins that population by the band profile
// and density image, keeping the stars in place as the profile changes.
//
// Each disc fills a screen-aligned square. For antialiasing, measure a pixel
// along the linear U axis. Coarse and fine derivatives of the distance from the
// center can disagree across a 2×2 group of fragments on a small star.

import mln_plugin "mln:plugin_sdk"

// A program's shaders in every language. Borrowed: static.
@(private)
Shaders :: struct {
	wgsl:    mln_plugin.Wgsl_Source,
	msl:     string,
	hlsl:    mln_plugin.Hlsl_Source,
	glsl_es: mln_plugin.Glsl_Es_Source,
	// The Vulkan modules, compiled from the GLSL; nil in a build without them.
	spirv:   []u8,
}

@(private, rodata)
BACKDROP := Shaders {
	wgsl = {
		vertex = #load("../../upstream/crates/plugins/space/src/backdrop.vert.wgsl", string),
		fragment = #load("../../upstream/crates/plugins/space/src/backdrop.frag.wgsl", string),
	},
	msl = #load("../../upstream/crates/plugins/space/src/backdrop.metal", string),
	hlsl = {
		shared = #load("../../upstream/crates/plugins/space/src/backdrop.shared.hlsl", string),
		vertex = #load("../../upstream/crates/plugins/space/src/backdrop.vert.hlsl", string),
		fragment = #load("../../upstream/crates/plugins/space/src/backdrop.frag.hlsl", string),
	},
	glsl_es = {
		vertex = #load("../../upstream/crates/plugins/space/src/backdrop.vert.glsl", string),
		fragment = #load("../../upstream/crates/plugins/space/src/backdrop.frag.glsl", string),
	},
	spirv = #load("backdrop.br") when mln_plugin.FEATURE_SPIRV else nil,
}

@(private, rodata)
STARS := Shaders {
	wgsl = {
		vertex = #load("../../upstream/crates/plugins/space/src/stars.vert.wgsl", string),
		fragment = #load("../../upstream/crates/plugins/space/src/stars.frag.wgsl", string),
	},
	msl = #load("../../upstream/crates/plugins/space/src/stars.metal", string),
	hlsl = {
		shared = #load("../../upstream/crates/plugins/space/src/stars.shared.hlsl", string),
		vertex = #load("../../upstream/crates/plugins/space/src/stars.vert.hlsl", string),
		fragment = #load("../../upstream/crates/plugins/space/src/stars.frag.hlsl", string),
	},
	glsl_es = {
		vertex = #load("../../upstream/crates/plugins/space/src/stars.vert.glsl", string),
		fragment = #load("../../upstream/crates/plugins/space/src/stars.frag.glsl", string),
	},
	spirv = #load("starfield.br") when mln_plugin.FEATURE_SPIRV else nil,
}
