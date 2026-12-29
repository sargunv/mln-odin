package mln_third_party_read_fonts

// Blobs of font bytes.

import "mln:support"

// The owner of the bytes behind a shared `Blob`: an interface that an
// implementation embeds, finding itself from it with `container_of`. `owner` is
// the implementation's reference count: retain it with `blob_owner_retain`,
// release it with `blob_owner_release`. Crosses threads: `bytes` may run on any
// thread holding a reference, and its bytes must not change while one does.
Blob_Owner :: struct {
	owner:  ^support.Arc, // the implementation's header
	vtable: ^Blob_Owner_VTable,
}

Blob_Owner_VTable :: struct {
	// The bytes, valid while a reference to the implementation is held.
	bytes: proc(self: ^Blob_Owner) -> []u8,
}

// The bytes, valid while a reference is held.
blob_owner_bytes :: proc(self: ^Blob_Owner) -> []u8 {
	return self.vtable.bytes(self)
}

// Adds a strong reference. Nil is allowed.
blob_owner_retain :: proc(self: ^Blob_Owner) -> ^Blob_Owner {
	return support.arc_clone(self)
}

// Releases a strong reference; the last one destroys the implementation. Nil is
// allowed.
blob_owner_release :: proc(self: ^Blob_Owner) {
	if self != nil {
		support.arc_release(self.owner)
	}
}

// Font data as a blob of bytes. Destroy it with `blob_destroy`.
Blob :: union #no_nil {
	// A slice of bytes.
	//
	// Borrowed: valid for as long as anything holds the blob.
	[]u8,
	// Bytes that are freed with their last blob, such as a buffer or a memory
	// mapped file.
	^Blob_Owner, // Strong.
}

// The blob's bytes, valid while the blob is held.
blob_bytes :: proc(self: Blob) -> []u8 {
	switch v in self {
	case []u8:
		return v
	case ^Blob_Owner:
		return blob_owner_bytes(v)
	}
	return nil
}

// The same bytes, with another strong reference for a shared blob. Destroy the
// result with `blob_destroy`.
blob_clone :: proc(self: Blob) -> Blob {
	switch v in self {
	case []u8:
		return v
	case ^Blob_Owner:
		return blob_owner_retain(v)
	}
	return self
}

// Releases a shared blob's reference and leaves `self` an empty slice.
blob_destroy :: proc(self: ^Blob) {
	if shared, ok := self.(^Blob_Owner); ok {
		blob_owner_release(shared)
	}
	self^ = []u8{}
}

// A shared blob that owns `value`. Takes ownership of `value`, which it frees
// with its own allocator when the last reference is released; the shared header
// comes from `allocator`.
blob_from_dynamic :: proc(value: [dynamic]u8, allocator := context.allocator) -> Blob {
	shared := support.arc_create(
		Owned_Bytes{blob_owner = Blob_Owner{vtable = &owned_bytes_vtable}, bytes = value},
		owned_bytes_destroy,
		allocator,
	)
	shared.blob_owner.owner = &shared.arc
	return &shared.blob_owner
}

// The shared blob of `blob_from_dynamic`.
@(private = "file")
Owned_Bytes :: struct {
	using arc:  support.Arc,
	blob_owner: Blob_Owner,
	bytes:      [dynamic]u8, // Owned.
}

@(private = "file", rodata)
owned_bytes_vtable := Blob_Owner_VTable {
	bytes = owned_bytes_view,
}

@(private = "file")
owned_bytes_view :: proc(self: ^Blob_Owner) -> []u8 {
	return container_of(self, Owned_Bytes, "blob_owner").bytes[:]
}

@(private = "file")
owned_bytes_destroy :: proc(shared: ^Owned_Bytes) {
	delete(shared.bytes)
}
