package mln_gfx

Depth_Mode :: struct {
	func:  Compare_Function,
	mask:  Depth_Mask_Type,
	// The depths that 0 and 1 map to: near and far.
	range: Depth_Range,
}

// The depths of a viewport that 0 and 1 in clip space map to.
Depth_Range :: struct {
	near: f32,
	far:  f32,
}

DEPTH_MODE_DISABLED :: Depth_Mode {
	func  = .Always,
	mask  = .Read_Only,
	range = {0.0, 1.0},
}
