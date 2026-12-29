package mln_gfx

// The backends the library builds, which a host picks a device of. The
// renderer reads what it needs of one from its `Gpu`'s `Caps`.
// derive(Debug)
Type :: enum u8 {
	Open_GL,
	Metal,
	Vulkan,
	Web_GPU,
	D3_D12,
}

// Which of several GPUs a library device renders on when the host names
// none.
Power_Preference :: enum {
	// The backend's usual GPU.
	Default,
	// The GPU that draws the least power, such as an integrated one: for a
	// host on a battery, or one that would rather not run hot.
	Low_Power,
	// The fastest GPU, such as a discrete one.
	High_Performance,
}
