package mln_plugins_space

// Shaders for both layers. Star positions are uniform in longitude and sine of
// latitude. A separate random draw thins that population by the band profile
// and density image, keeping the stars in place as the profile changes.
//
// Each disc fills a screen-aligned square. For antialiasing, measure a pixel
// along the linear U axis. Coarse and fine derivatives of the distance from the
// center can disagree across a 2×2 group of fragments on a small star.

import mln_plugin "mln:plugin_sdk"

@(private)
BACKDROP_MSL :: #load("../../upstream/crates/plugins/space/src/backdrop.metal", string)

@(private)
BACKDROP_WGSL :: mln_plugin.Wgsl_Source {
	vertex   = #load("../../upstream/crates/plugins/space/src/backdrop.vert.wgsl", string),
	fragment = #load("../../upstream/crates/plugins/space/src/backdrop.frag.wgsl", string),
}

@(private)
STARS_MSL :: #load("../../upstream/crates/plugins/space/src/stars.metal", string)

@(private)
STARS_WGSL :: mln_plugin.Wgsl_Source {
	vertex   = #load("../../upstream/crates/plugins/space/src/stars.vert.wgsl", string),
	fragment = #load("../../upstream/crates/plugins/space/src/stars.frag.wgsl", string),
}

@(private)
BACKDROP_HLSL :: mln_plugin.Hlsl_Source {
	shared   = #load("../../upstream/crates/plugins/space/src/backdrop.shared.hlsl", string),
	vertex   = #load("../../upstream/crates/plugins/space/src/backdrop.vert.hlsl", string),
	fragment = #load("../../upstream/crates/plugins/space/src/backdrop.frag.hlsl", string),
}

@(private)
STARS_HLSL :: mln_plugin.Hlsl_Source {
	shared   = #load("../../upstream/crates/plugins/space/src/stars.shared.hlsl", string),
	vertex   = #load("../../upstream/crates/plugins/space/src/stars.vert.hlsl", string),
	fragment = #load("../../upstream/crates/plugins/space/src/stars.frag.hlsl", string),
}
