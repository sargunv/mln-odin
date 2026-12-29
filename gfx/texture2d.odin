package mln_gfx

// How the renderer's textures are sampled, and the formats they have.

MAX_ACTIVE_TEXTURE_UNITS :: i32(8)

// How a sampler reads a texture.
Sampler_State :: struct {
	// How it filters within a mip level.
	filter:         Texture_Filter_Type,
	wrap_u:         Texture_Wrap_Type,
	wrap_v:         Texture_Wrap_Type,
	// The most samples that a `Linear`, `mipmapped` sampler takes along
	// the longer axis of a pixel's footprint, up to what the device
	// allows: 1 filters isotropically. Other samplers ignore it.
	max_anisotropy: u8,
	// Whether it blends the two mip levels nearest a pixel's footprint, of
	// a texture with mips. Without, it reads level 0 only.
	mipmapped:      bool,
	// Depth comparison function for shadow-map sampling (nil for ordinary
	// color samplers).
	compare:        Maybe(Compare_Function),
}

// Nearest, clamped, isotropic, without mips or comparison.
SAMPLER_STATE_DEFAULT :: Sampler_State {
	filter         = .Nearest,
	wrap_u         = .Clamp,
	wrap_v         = .Clamp,
	max_anisotropy = 1,
}

// Whether the sampler blends mip levels: `mipmapped`, and never for a
// comparison sampler (depth textures cannot be mipmapped).
@(require_results)
sampler_state_uses_mipmaps :: proc(s: Sampler_State) -> bool {
	return s.mipmapped && s.compare == nil
}

// The anisotropy it filters with, as `max_anisotropy` says: at least 1,
// and 1 unless the sampler is `Linear`, `mipmapped`, and not a comparison
// sampler.
@(require_results)
sampler_state_anisotropy :: proc(s: Sampler_State) -> u8 {
	if s.filter == .Linear && sampler_state_uses_mipmaps(s) {
		return max(s.max_anisotropy, 1)
	}
	return 1
}

// The texture format of `pixel` pixels of `channel` channels that a shader
// samples.
@(require_results)
texture_format :: proc(pixel: Texture_Pixel_Type, channel: Texture_Channel_Data_Type) -> Texture_Format {
	switch pixel {
	case .Alpha, .Luminance:
		switch channel {
		case .Unsigned_Byte:
			return .R8_Unorm
		case .Half_Float:
			return .R16_Float
		case .Float:
			return .R32_Float
		}
	case .Depth:
		return .Depth32_Float
	case .Stencil:
		return .Depth24_Plus_Stencil8
	case .Rgba:
		switch channel {
		case .Unsigned_Byte:
			return .Rgba8_Unorm
		case .Half_Float:
			return .Rgba16_Float
		case .Float:
			return .Rgba32_Float
		}
	}
	return {}
}
