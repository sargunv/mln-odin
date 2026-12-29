package mln_engine

import "core:strings"
import mln_style "mln:style"

// What a source type's loading half returns: how a source's description
// loads, and what an offline download fetches for it.
//
// A `support.Task(R)` is where a job hands its result `R`: run at most once,
// from any thread, while the job runs or later. Discarding it
// (`support.task_discard`) gives up on the result.

// How a source's description loads, as its type says from its data.
//
// Owns the description or the URL, from the allocator that the proc that
// returned it took; free it with `source_loading_load_destroy`.
Source_Loading_Load :: union($D: typeid) #no_nil {
	// Nothing loads: the source is loaded with the description it has.
	Source_Loading_Load_Done,
	// The description, known without a fetch, such as a tileset that the style
	// lists.
	D, // Owned.
	// The description that `Source_Type_Type.describe`
	// makes from the source's options alone, with no data, such as GeoJSON
	// that the style lists.
	Source_Loading_Load_Describe,
	// The resource that `Source_Type_Type.describe`
	// or, for an image, `Source_Type_Type.describe_image`
	// turns into the description.
	Fetch, // Owned.
}

Source_Loading_Load_Done :: struct {}

Source_Loading_Load_Describe :: struct {}

// Destroys the description through `destroy_description`
// (`Source_Type_Type.destroy_description`; nil when `D` owns nothing) or frees
// the fetch's URL, which came from `allocator`.
source_loading_load_destroy :: proc(
	self: ^Source_Loading_Load($D),
	destroy_description: proc(description: ^D),
	allocator := context.allocator,
) {
	switch &load in self {
	case Source_Loading_Load_Done:
	case D:
		if destroy_description != nil {
			destroy_description(&load)
		}
	case Source_Loading_Load_Describe:
	case Fetch:
		fetch_destroy(&load, allocator)
	}
	self^ = Source_Loading_Load_Done{}
}

// A resource that a source loads its description from, by its URL.
//
// Copy one with `fetch_clone`; free one with `fetch_destroy`.
Fetch :: union #no_nil {
	// A document that describes the source, such as TileJSON or GeoJSON.
	Fetch_Source,
	// An image, which the map's loader decodes.
	Fetch_Image,
}

Fetch_Source :: distinct string // Owned.

Fetch_Image :: distinct string // Owned.

// Returns memory from `allocator`; free it with `fetch_destroy`.
@(require_results)
fetch_clone :: proc(self: ^Fetch, allocator := context.allocator) -> Fetch {
	switch url in self {
	case Fetch_Source:
		return Fetch_Source(strings.clone(string(url), allocator))
	case Fetch_Image:
		return Fetch_Image(strings.clone(string(url), allocator))
	}
	return {}
}

// The URL came from `allocator`.
fetch_destroy :: proc(self: ^Fetch, allocator := context.allocator) {
	switch url in self {
	case Fetch_Source:
		delete(string(url), allocator)
	case Fetch_Image:
		delete(string(url), allocator)
	}
	self^ = Fetch_Source("")
}

@(require_results)
fetch_equal :: proc(a, b: ^Fetch) -> bool {
	return a^ == b^
}

// What describing a source found: its description, nil for data that
// describes nothing, or why the source failed to load.
//
// Whoever gets one, as a result or as the argument of a
// `support.Task(Described(D))`, owns `value`; `err` lives in temp memory, which
// for a task's argument lasts for the call: a keeper clones it with
// `mln_style.error_clone`.
Described :: struct($D: typeid) {
	value: Maybe(D), // Owned.
	err:   mln_style.Error, // nil is success.
}

// What an offline download of a source fetches.
//
// Copy one with `offline_resources_clone`. Its URLs are from the allocator that
// the proc that returned it took; free it with `offline_resources_destroy`.
Offline_Resources :: union #no_nil {
	// Nothing: the host gives the source's data.
	Offline_Resources_None,
	// The tiles of a tileset that's known without a fetch.
	Offline_Resources_Tiles,
	// The TileJSON at `url`, then the tiles.
	Offline_Resources_Tile_Json,
	// The source's data at `url`: GeoJSON.
	Offline_Resources_Source,
	// The source's image at `url`, which is nothing to fetch if empty.
	Offline_Resources_Image,
}

Offline_Resources_None :: struct {}

// The tiles of a tileset that's known without a fetch, of tiles
// `tile_size` pixels wide, which cover a view at the zoom level
// nearest its own if `round_zoom` (see `Cover.round_zoom`).
Offline_Resources_Tiles :: struct {
	tileset:    mln_style.Tileset, // Owned.
	tile_size:  u16,
	round_zoom: bool,
}

// The TileJSON at `url`, then the tiles, as `Offline_Resources_Tiles`'s,
// of the tileset that `Source_Type_Type.offline_tileset` makes of it.
Offline_Resources_Tile_Json :: struct {
	url:        string, // Owned.
	tile_size:  u16,
	round_zoom: bool,
}

// The source's data at `url`: GeoJSON.
Offline_Resources_Source :: struct {
	url: string, // Owned.
}

// The source's image at `url`, which is nothing to fetch if empty.
Offline_Resources_Image :: struct {
	url: string, // Owned.
}

// Returns memory from `allocator`; free it with `offline_resources_destroy`.
@(require_results)
offline_resources_clone :: proc(self: ^Offline_Resources, allocator := context.allocator) -> Offline_Resources {
	switch &v in self {
	case Offline_Resources_None:
		return Offline_Resources_None{}
	case Offline_Resources_Tiles:
		return Offline_Resources_Tiles {
			tileset = mln_style.tileset_clone(&v.tileset, allocator),
			tile_size = v.tile_size,
			round_zoom = v.round_zoom,
		}
	case Offline_Resources_Tile_Json:
		return Offline_Resources_Tile_Json {
			url = strings.clone(v.url, allocator),
			tile_size = v.tile_size,
			round_zoom = v.round_zoom,
		}
	case Offline_Resources_Source:
		return Offline_Resources_Source{strings.clone(v.url, allocator)}
	case Offline_Resources_Image:
		return Offline_Resources_Image{strings.clone(v.url, allocator)}
	}
	return {}
}

// The URL came from `allocator`; the tileset knows its own.
offline_resources_destroy :: proc(self: ^Offline_Resources, allocator := context.allocator) {
	switch &v in self {
	case Offline_Resources_None:
	case Offline_Resources_Tiles:
		mln_style.tileset_destroy(&v.tileset)
	case Offline_Resources_Tile_Json:
		delete(v.url, allocator)
	case Offline_Resources_Source:
		delete(v.url, allocator)
	case Offline_Resources_Image:
		delete(v.url, allocator)
	}
	self^ = Offline_Resources_None{}
}

@(require_results)
offline_resources_equal :: proc(a, b: ^Offline_Resources) -> bool {
	switch &v in a {
	case Offline_Resources_None:
		_, ok := b.(Offline_Resources_None)
		return ok
	case Offline_Resources_Tiles:
		other, ok := &b.(Offline_Resources_Tiles)
		return(
			ok &&
			mln_style.tileset_equal(&v.tileset, &other.tileset) &&
			v.tile_size == other.tile_size &&
			v.round_zoom == other.round_zoom \
		)
	case Offline_Resources_Tile_Json:
		other, ok := &b.(Offline_Resources_Tile_Json)
		return ok && v.url == other.url && v.tile_size == other.tile_size && v.round_zoom == other.round_zoom
	case Offline_Resources_Source:
		other, ok := &b.(Offline_Resources_Source)
		return ok && v.url == other.url
	case Offline_Resources_Image:
		other, ok := &b.(Offline_Resources_Image)
		return ok && v.url == other.url
	}
	return false
}
