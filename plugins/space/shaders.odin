package mln_plugins_space

// Shaders for both layers. Star positions are uniform in longitude and sine of
// latitude. A separate random draw thins that population by the band profile
// and density image, keeping the stars in place as the profile changes.
//
// Each disc fills a screen-aligned square. For antialiasing, measure a pixel
// along the linear U axis. Coarse and fine derivatives of the distance from the
// center can disagree across a 2×2 group of fragments on a small star.

@(private)
BACKDROP_MSL :: #load("../../upstream/crates/plugins/space/src/backdrop.metal", string)

@(private)
STARS_MSL :: #load("../../upstream/crates/plugins/space/src/stars.metal", string)
