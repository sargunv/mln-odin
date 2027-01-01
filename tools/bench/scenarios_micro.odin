package mln_tools_bench

import "base:intrinsics"
import "base:runtime"

import "core:fmt"
import "core:strings"

import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"
import mln_bench_workload "mln:tools/bench/workload"
import mln_wire "mln:wire"

// One scenario per pipeline stage, alone: a function over data, with no map,
// GPU or threads, or for drawing, one layer type over loaded data.
//
// The registry (scenarios.odin) lists every scenario in every build, so a
// scenario's `run` proc stands outside `when`; what it needs of the libraries'
// `bench` files guards its body, and a helper whose signature names such an
// item as a whole.
//
// A failure crashes, which fails the scenario's process (`Scenario`).

// A tile's zoom, x and y.
@(private)
Street_Tile_Id :: struct {
	z:    u8,
	x, y: u32,
}

// A street tile that the scenarios of tiles work on, and how many times a
// run works on it: enough that a run counts closely, as a sparse tile
// takes little work.
@(private)
Street_Tile :: struct {
	id:      Street_Tile_Id,
	repeats: u64,
}

// The street tile with the most features: 14/2621/6332, San Francisco's
// South of Market, 6,919 features, most of them points of interest, with
// a thousand road segments and a hundred and fifty buildings.
@(private)
DENSE :: Street_Tile {
	id      = {14, 2621, 6332},
	repeats = 10,
}

// A street tile of the same zoom with every kind of feature, but few:
// 14/2622/6336, Candlestick Point on the bay's shore, 186 features.
@(private)
SPARSE :: Street_Tile {
	id      = {14, 2622, 6336},
	repeats = 100,
}

// `DENSE` for scenarios_micro_text.odin, whose own `DENSE` hides this one
// there.
@(private)
STREET_DENSE :: DENSE

// Gives `value` back, and keeps the compiler from dropping the work that made
// it or what the program does with it. A value that owns memory is lent by its
// address: `black_box(&style)`.
@(private)
black_box :: #force_no_inline proc(value: $T) -> T {
	value := value
	return intrinsics.volatile_load(&value)
}

// Ends the scenario, which fails it, with `message` and the error's own, unless
// `err` is nil.
@(private)
micro_expect :: proc(err: mln_style.Error, message: string, loc := #caller_location) {
	if err != nil {
		fmt.panicf("%s: %s", message, err.message, loc = loc)
	}
}

// Ends the scenario, which fails it, with the error's message, unless `err` is
// nil.
@(private)
micro_ensure :: proc(err: mln_style.Error, loc := #caller_location) {
	if err != nil {
		panic(err.message, loc)
	}
}

// A file of the snapshot; crashes for one that it lacks. Returns memory from
// `allocator`.
@(private, require_results)
micro_read :: proc(fixtures: ^Fixtures, path: string, allocator := context.allocator) -> [dynamic]u8 {
	bytes_, err := mln_bench_workload.snapshot_read(fixtures, path, allocator)
	if message, failed := err.?; failed {
		panic(message)
	}
	return bytes_
}

// What a layout loads.
@(private)
micro_load :: proc(url: string, allocator: runtime.Allocator, fixtures: ^Fixtures) -> (pbf: [dynamic]u8, ok: bool) {
	return micro_read(fixtures, asset_path(url, context.temp_allocator), allocator), true
}

// Liberty over `tiles`, to change. Returns memory from `allocator`; free it
// with `serde_json.value_destroy`.
@(private, require_results)
micro_style_value :: proc(
	fixtures: ^Fixtures,
	tiles: mln_bench_workload.Tiles,
	allocator := context.allocator,
) -> serde_json.Value {
	style, err := mln_bench_workload.snapshot_style_value(fixtures, tiles, allocator)
	if message, failed := err.?; failed {
		panic(message)
	}
	return style
}

// The array of the style's layers. Borrowed: valid until the style changes.
@(private, require_results)
micro_layers :: proc(style: ^serde_json.Value) -> ^serde_json.Array {
	layers, ok := &serde_json.value_member(style, "layers").(serde_json.Array)
	ensure(ok, "a style's layers")
	return layers
}

// Sets the member `key` of `object`, which must be a JSON object. Takes
// ownership of `value`; it and the member it replaces come from `allocator`, as
// does the object.
@(private)
micro_set :: proc(object: ^serde_json.Value, key: string, value: serde_json.Value, allocator := context.allocator) {
	members, ok := &object.(serde_json.Object)
	ensure(ok, "a member of a JSON object")
	old, _ := serde_json.object_insert(members, strings.clone(key, allocator), value)
	serde_json.value_destroy(&old, allocator)
}

// Parses a style against `registry`, and crashes with `message` if it doesn't
// parse. Returns memory from `allocator`; free it with
// `mln_style.style_destroy`.
@(private, require_results)
micro_parse_style :: proc(json_: string, message: string, allocator := context.allocator) -> mln_style.Style {
	registry_ := registry()
	defer support.arc_release(registry_)
	style, err := mln_style.style_from_json(registry_, json_, allocator)
	micro_expect(err, message)
	return style
}

// Tile `z`/`x`/`y` of `tiles`: MVT bytes, or MLT for `Tiles.Street_Mlt`.
// Crashes for a tile the fixtures lack.
//
// A new strong reference to memory from `allocator`; release it with
// `support.arc_release`.
@(private, require_results)
tile_bytes :: proc(
	fixtures: ^Fixtures,
	tiles: mln_bench_workload.Tiles,
	z: u8,
	x, y: u32,
	allocator := context.allocator,
) -> ^mln_wire.Shared_Bytes {
	bytes_, ok := fixtures_tile(fixtures, tiles, z, x, y, allocator)
	if !ok {
		fmt.panicf("the fixtures have no tile %d/%d/%d", z, x, y)
	}
	return mln_wire.shared_bytes_create(bytes_, allocator)
}

// Tile data of `bytes_`, read as a map's tile loader reads them. Crashes for
// `Tiles.Terrain`, whose tiles are images.
//
// Borrows `bytes_` and takes a reference of its own. Returns memory from
// `allocator`; free it with `mln_engine.tile_tile_data_destroy`.
@(private, require_results)
tile_data :: proc(
	tiles: mln_bench_workload.Tiles,
	bytes_: ^mln_wire.Shared_Bytes,
	allocator := context.allocator,
) -> mln_engine.Tile_Tile_Data {
	switch tiles {
	case .Street_Mlt:
		return mln_engine.mlt_tile_create(support.arc_clone(bytes_), allocator)
	case .Street, .World, .Cjk, .Flight:
		return mln_engine.mvt_tile_create(support.arc_clone(bytes_), allocator)
	case .Terrain:
	}
	panic("the terrain tiles are images, not vector tiles")
}

// What a map's styles parse against.
//
// A new strong reference; release it with `support.arc_release`.
@(private, require_results)
registry :: proc() -> ^mln_style.Style_Registry {
	registry_ := mln_builtins.registry()
	defer support.arc_release(registry_)
	return support.arc_clone(registry_.style)
}

// The Liberty style over the street tiles, as JSON, with its layers
// `copies` times over: each copy after the first has the layers' ids with
// `-<copy>` after them, in the same order above the ones before. Each copy
// draws what the first does, as a style of many layers does.
//
// Returns memory from `allocator`.
@(private, require_results)
liberty :: proc(fixtures: ^Fixtures, copies: int, allocator := context.allocator) -> string {
	context.allocator = allocator // what the JSON below is made from
	style := micro_style_value(fixtures, .Street)
	defer serde_json.value_destroy(&style)
	layers := micro_layers(&style)
	// Only the first `count` are copied, though the list grows meanwhile.
	count := len(layers)
	for copy_ in 1 ..< copies {
		for i in 0 ..< count {
			layer := serde_json.value_clone(layers[i])
			id, ok := serde_json.value_index(layer, "id").(string)
			ensure(ok, "a layer's id")
			micro_set(&layer, "id", fmt.aprintf("%s-%d", id, copy_))
			append(layers, layer)
		}
	}
	return serde_json.to_string(style)
}

// `liberty`, parsed.
//
// Returns memory from `allocator`; free it with `mln_style.style_destroy`.
@(private, require_results)
parse_liberty :: proc(fixtures: ^Fixtures, copies: int, allocator := context.allocator) -> mln_style.Style {
	json_ := liberty(fixtures, copies, allocator)
	defer delete(json_, allocator)
	return micro_parse_style(json_, "Liberty parses", allocator)
}

// Liberty as a map holds it once it has loaded: `parse_liberty`, with
// the images of its sprite.
//
// Returns memory from `allocator`; free it with `mln_style.style_destroy`.
@(private, require_results)
loaded_liberty :: proc(fixtures: ^Fixtures, allocator := context.allocator) -> mln_style.Style {
	return with_sprite(fixtures, parse_liberty(fixtures, 1, allocator), allocator)
}

// `style` with the images of its sprite, as a map's style loader adds them.
//
// Takes ownership of `style`, and gives it back changed. The images come from
// `allocator`; free the style with `mln_style.style_destroy`.
@(private, require_results)
with_sprite :: proc(fixtures: ^Fixtures, style: mln_style.Style, allocator := context.allocator) -> mln_style.Style {
	style := style
	sprites := mln_style.style_sprites(&style)
	ensure(len(sprites) > 0, "Liberty has a sprite")
	path := asset_path(sprites[0].source.(string) or_else "", allocator)
	defer delete(path, allocator)
	sheet := micro_read(fixtures, fmt.tprintf("%s.png", path), allocator)
	png, png_err := mln_engine.decode_png(sheet[:], allocator)
	delete(sheet)
	micro_expect(png_err, "the sprite's image")
	defer mln_style.bitmap_image_destroy(&png)
	index_ := micro_read(fixtures, fmt.tprintf("%s.json", path), allocator)
	defer delete(index_)
	images, images_err := mln_engine.parse_sprite("default", &png, index_[:], allocator)
	micro_expect(images_err, "the sprite's index")
	micro_expect(mln_style.style_apply(&style, images), "the sprite's images")
	return style
}

when mln_engine.FEATURE_BENCH {
	// A street tile's layout job, as a tile worker gets it, and the tile's
	// bytes, which each run of the job reads afresh. Free it with
	// `street_layout_destroy`.
	@(private)
	Street_Layout :: struct {
		job:   mln_engine.Tile_Layout, // Owned.
		bytes: ^mln_wire.Shared_Bytes, // Strong.
	}

	@(private)
	street_layout_destroy :: proc(self: ^Street_Layout) {
		mln_engine.tile_layout_destroy(&self.job)
		support.arc_release(self.bytes)
		self^ = {}
	}

	// The layout of the street tile `z`/`x`/`y` by those of `style`'s layers on
	// its vector source whose type `include` accepts, with the glyphs and
	// images it needs resolved from the snapshot.
	//
	// Returns memory from `allocator`; free it with `street_layout_destroy`.
	@(private, require_results)
	street_layout_make :: proc(
		fixtures: ^Fixtures,
		style: ^mln_style.Style,
		include: proc(type_name: string) -> bool,
		z: u8,
		x, y: u32,
		allocator := context.allocator,
	) -> Street_Layout {
		return street_layout_shown_at(fixtures, style, include, z, x, y, z, allocator)
	}

	// `street_layout_make` for the tile shown at zoom `zoom`, at or above
	// its own, as a map shows the street tiles' highest zoom when it zooms
	// in further.
	@(private, require_results)
	street_layout_shown_at :: proc(
		fixtures: ^Fixtures,
		style: ^mln_style.Style,
		include: proc(type_name: string) -> bool,
		z: u8,
		x, y: u32,
		zoom: u8,
		allocator := context.allocator,
	) -> Street_Layout {
		bytes_ := tile_bytes(fixtures, .Street, z, x, y, allocator)
		registry_ := mln_builtins.registry()
		defer support.arc_release(registry_)
		data := tile_data(.Street, bytes_, allocator)
		defer mln_engine.tile_tile_data_destroy(&data)
		job, err := mln_engine.tile_layout_overscaled(
			registry_,
			style,
			"openmaptiles",
			include,
			z,
			x,
			y,
			zoom,
			&data,
			micro_load,
			fixtures,
			allocator,
		)
		micro_ensure(err)
		return {job = job, bytes = bytes_}
	}

	// The tile's data, not yet decoded. Returns memory from `allocator`; free it
	// with `mln_engine.tile_tile_data_destroy`, or give it to a run of the job.
	@(private, require_results)
	street_layout_data :: proc(self: ^Street_Layout, allocator := context.allocator) -> mln_engine.Tile_Tile_Data {
		return tile_data(.Street, self.bytes, allocator)
	}

	// The tile, laid out. Returns memory from `allocator`; free it with
	// `mln_engine.laid_out_destroy`.
	@(private, require_results)
	street_layout_run :: proc(self: ^Street_Layout, allocator := context.allocator) -> mln_engine.Laid_Out {
		laid_out, err := mln_engine.tile_layout_run(&self.job, street_layout_data(self, allocator), allocator)
		micro_ensure(err)
		return laid_out
	}
}

// The snapshot's path of an `asset://` URL of the style; crashes for a URL of
// another scheme.
//
// Returns memory from `allocator`.
@(private, require_results)
asset_path :: proc(url: string, allocator := context.allocator) -> string {
	path, ok := support.strip_prefix(url, "asset://")
	if !ok {
		fmt.panicf("%s isn't in the snapshot", url)
	}
	return percent_decode(path, allocator)
}

// `text` with each `%XX` turned into the byte it stands for, which must give
// UTF-8.
//
// Returns memory from `allocator`.
@(private = "file", require_results)
percent_decode :: proc(text: string, allocator := context.allocator) -> string {
	decoded := make([dynamic]u8, 0, len(text), allocator)
	index_ := 0
	for index_ < len(text) {
		hex: u8
		is_hex: bool
		if index_ + 3 <= len(text) {
			hex, is_hex = support.parse_int_radix(u8, text[index_ + 1:index_ + 3], 16)
		}
		if text[index_] == '%' && is_hex {
			append(&decoded, hex)
			index_ += 3
		} else {
			append(&decoded, text[index_])
			index_ += 1
		}
	}
	_, valid := support.utf8_validate(decoded[:])
	ensure(valid, "a URL of UTF-8")
	return string(decoded[:])
}
