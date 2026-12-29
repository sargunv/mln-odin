package mln_ffi_runtime

import "core:slice"

import mln_engine "mln:engine"

// The changes that `offline_update_region` makes to an offline region.

// Changes to an offline region. Each nil keeps the region's current setting.
// Crosses threads.
Offline_Region_Update :: struct {
	// Replaces the region's metadata.
	metadata:        Maybe(mln_engine.Offline_Region_Metadata), // Owned.
	// Starts or pauses the region's download. A download fetches the
	// resources the region lacks, and revalidates those that are stale.
	download_state:  Maybe(mln_engine.Offline_Region_Download_State),
	// Selects the events that the runtime reports about the region's
	// download, from `EVENT_MASK_ALL_RUNTIME_EVENTS`. It replaces the
	// region's earlier selection, and the empty mask stops them.
	observed_events: Maybe(Event_Mask),
}

// Returns memory from `allocator`; free it with
// `offline_region_update_destroy`.
@(require_results)
offline_region_update_clone :: proc(
	self: ^Offline_Region_Update,
	allocator := context.allocator,
) -> Offline_Region_Update {
	clone := self^
	if metadata, ok := self.metadata.?; ok {
		clone.metadata = slice.clone_to_dynamic(metadata[:], allocator)
	}
	return clone
}

offline_region_update_destroy :: proc(self: ^Offline_Region_Update) {
	if metadata, ok := self.metadata.?; ok {
		delete(metadata)
	}
	self^ = {}
}

@(require_results)
offline_region_update_equal :: proc(a, b: ^Offline_Region_Update) -> bool {
	a_metadata, a_ok := a.metadata.?
	b_metadata, b_ok := b.metadata.?
	return(
		a_ok == b_ok &&
		slice.equal(a_metadata[:], b_metadata[:]) &&
		a.download_state == b.download_state &&
		a.observed_events == b.observed_events \
	)
}
