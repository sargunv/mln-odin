package mln_gfx

// Vulkan shader pack format shared by the offline compiler and the renderer.
//
// A pack is `SPIRV_MAGIC`, the 32-byte fingerprint of the GLSL that it was
// compiled from, the 32-byte `spirv_checksum`, and a Brotli stream of the
// modules.

import "core:crypto/sha2"

// Bump when changing the table, descriptor layout or specialization convention.
SPIRV_MAGIC :: "MLN\x01"

// The bytes of a pack before its Brotli stream.
SPIRV_HEADER_SIZE :: len(SPIRV_MAGIC) + 2 * sha2.DIGEST_SIZE_256

// Whether a program has other modules for the variant that reads every paint
// property from its uniform. A descriptor used by a shader must be bound even
// when a specialization disables every branch that reads it, so a separate pair
// of modules is compiled where uniform paint removes resources from the
// pipeline layout.
@(require_results)
spirv_has_uniform_variant :: proc(program: ^Program) -> bool {
	if len(program.properties) == 0 {
		return false
	}
	per_vertex :: proc(variants: Variants) -> bool {
		_, ok := variants.(Variants_Per_Vertex)
		return ok
	}
	for buffer in program.buffers {
		if per_vertex(buffer.variants) {
			return true
		}
	}
	for texture in program.textures {
		if per_vertex(texture.variants) {
			return true
		}
	}
	locations := program_locations(program)
	for _, _, attribute in program_locations_next(&locations) {
		if per_vertex(attribute.variants) {
			return true
		}
	}
	return false
}

// Whether the pipeline selects its paint sources with specialization constant 0.
@(require_results)
spirv_specializes_paint :: proc(key: ^Shader_Key) -> bool {
	return(
		len(key.program.properties) > 0 &&
		(shader_key_includes(key, Variants_Per_Vertex{}) || !spirv_has_uniform_variant(key.program)) \
	)
}

// Include define values as well as names, in canonical order.
@(require_results)
spirv_variant :: proc(key: ^Shader_Key) -> (id: [16]u8) {
	digest: sha2.Context_256
	sha2.init_256(&digest)
	defines := shader_key_define_values(key, context.temp_allocator)
	for define in defines {
		sha2.update(&digest, transmute([]u8)define.name)
		sha2.update(&digest, {'='})
		sha2.update(&digest, transmute([]u8)define.value)
		sha2.update(&digest, {'\n'})
	}
	hash: [sha2.DIGEST_SIZE_256]u8
	sha2.final(&digest, hash[:])
	copy(id[:], hash[:])
	return id
}

// The Brotli stream of `pack`, once its version, layout and checksum are
// checked: a pack that fails must not be decompressed. The fingerprint is
// checked separately during development. Borrowed: valid as long as `pack`; the
// error is static.
@(require_results)
spirv_payload :: proc(program: ^Program, pack: []u8) -> (compressed: []u8, err: Maybe(string)) {
	if len(pack) < len(SPIRV_MAGIC) || string(pack[:len(SPIRV_MAGIC)]) != SPIRV_MAGIC {
		return nil, "unsupported Vulkan shader pack version"
	}
	body := pack[len(SPIRV_MAGIC):]
	if len(body) < sha2.DIGEST_SIZE_256 {
		return nil, "missing shader fingerprint"
	}
	body = body[sha2.DIGEST_SIZE_256:]
	if len(body) < sha2.DIGEST_SIZE_256 {
		return nil, "missing shader checksum"
	}
	stamp: [sha2.DIGEST_SIZE_256]u8
	copy(stamp[:], body)
	compressed = body[sha2.DIGEST_SIZE_256:]
	if stamp != spirv_checksum(program, compressed) {
		return nil, "Vulkan shader pack is corrupt or its layout differs from the program"
	}
	return compressed, nil
}

// Tie the compressed modules to the host's resource layout. Use fixed-width
// little-endian fields so a pack can be generated on a different machine.
@(require_results)
spirv_checksum :: proc(program: ^Program, compressed: []u8) -> (checksum: [sha2.DIGEST_SIZE_256]u8) {
	number :: proc(digest: ^sha2.Context_256, n: int) {
		bytes_ := transmute([8]u8)u64le(n)
		sha2.update(digest, bytes_[:])
	}
	text :: proc(digest: ^sha2.Context_256, s: string) {
		number(digest, len(s))
		sha2.update(digest, transmute([]u8)s)
	}
	guard :: proc(digest: ^sha2.Context_256, variants: Variants) {
		switch name in variants {
		case Variants_All:
			sha2.update(digest, {0})
		case Variants_Standing:
			sha2.update(digest, {1})
		case Variants_Per_Vertex:
			sha2.update(digest, {2})
		case string:
			sha2.update(digest, {3})
			text(digest, name)
		}
	}
	digest: sha2.Context_256
	sha2.init_256(&digest)
	sha2.update(&digest, transmute([]u8)string(SPIRV_MAGIC))
	sha2.update(&digest, {u8(program.projection), u8(program.clip_layer_depth)})
	buffers := program_all_buffers(program)
	for read in program_all_buffers_next(&buffers) {
		buffer := read
		sha2.update(&digest, {1, u8(buffer.stages)})
		number(&digest, buffer_binding_index(buffer.id))
		text(&digest, buffer.name)
		guard(&digest, buffer.variants)
		switch kind in buffer.kind {
		case Buffer_Kind_Uniform:
			sha2.update(&digest, {0})
		case Buffer_Kind_Draw_Uniform:
			sha2.update(&digest, {1})
		case Buffer_Kind_Storage:
			sha2.update(&digest, {2})
		case Vertex_Word:
			sha2.update(&digest, {3, u8(kind)})
			continue
		}
		number(&digest, program_buffer_stride(&buffer).? or_else 0)
		block := program_buffer_block(&buffer)
		number(&digest, block.size)
		number(&digest, len(block.members))
		for member in block.members {
			text(&digest, member.name)
			number(&digest, member.offset)
			switch count in member.ty {
			case Member_Type_Float:
				sha2.update(&digest, {0})
			case Member_Type_Int:
				sha2.update(&digest, {1})
			case Member_Type_Uint:
				sha2.update(&digest, {2})
			case Member_Type_Vec2:
				sha2.update(&digest, {3})
			case Member_Type_Vec3:
				sha2.update(&digest, {4})
			case Member_Type_Vec4:
				sha2.update(&digest, {5})
			case Member_Type_Mat4:
				sha2.update(&digest, {6})
			case int:
				sha2.update(&digest, {7})
				number(&digest, count)
			case Member_Type_Uvec4:
				sha2.update(&digest, {8})
			}
		}
	}
	sha2.update(&digest, {0})
	// Input rate belongs to pipeline state. Instanced and non-instanced
	// draws with the same locations can share the shader.
	number(&digest, len(program.attributes) + len(program.instance_attributes))
	locations := program_locations(program)
	for location, _, attribute in program_locations_next(&locations) {
		number(&digest, location)
		sha2.update(&digest, {u8(attribute.format)})
		text(&digest, attribute.name)
		guard(&digest, attribute.variants)
	}
	number(&digest, len(program.textures))
	for texture in program.textures {
		text(&digest, texture.name)
		sha2.update(&digest, {u8(texture.read), u8(texture.stages)})
		guard(&digest, texture.variants)
	}
	number(&digest, len(program.properties))
	for property in program.properties {
		text(&digest, string(property))
	}
	sha2.update(&digest, compressed)
	sha2.final(&digest, checksum[:])
	return checksum
}
