#+build darwin
#+test
#+private file
package mln_third_party_raw_window_metal

import "core:os"
import "core:strconv"
import "core:strings"
import CG "core:sys/darwin/CoreGraphics"
import NS "core:sys/darwin/Foundation"
import "core:testing"
import "core:thread"
import "mln:support"
import "mln:support/testkit"
import CA "vendor:darwin/QuartzCore"

// A +1 layer.
ca_layer_create :: proc() -> ^CA.Layer {
	return CA.Layer.alloc()->init()
}

@(test)
port__observer__tests__release_order_does_not_matter :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	{
		root_layer := ca_layer_create()
		layer := observer_layer_create(root_layer)
		root_layer->release()
		layer->release()
	}

	{
		root_layer := ca_layer_create()
		layer := observer_layer_create(root_layer)
		layer->release()
		root_layer->release()
	}
}

@(test)
port__observer__tests__scale_factor_propagates :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	root_layer := ca_layer_create()
	defer root_layer->release()
	layer := observer_layer_create(root_layer)
	defer layer->release()

	root_layer->setContentsScale(3.0)
	testing.expect_value(t, layer->contentsScale(), 3.0)
}

@(test)
port__observer__tests__bounds_propagates :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	root_layer := ca_layer_create()
	defer root_layer->release()
	layer := observer_layer_create(root_layer)
	defer layer->release()

	root_layer->setBounds({{10.0, 20.0}, {30.0, 40.0}})
	testing.expect_value(t, layer->position(), CG.Point{25.0, 40.0})
	testing.expect_value(t, layer->bounds(), CG.Rect{{0.0, 0.0}, {30.0, 40.0}})
}

@(test)
port__observer__tests__superlayer_can_remove_all_sublayers :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	root_layer := ca_layer_create()
	defer root_layer->release()
	layer := observer_layer_create(root_layer)
	layer->removeFromSuperlayer()
	layer->release()
	root_layer->setContentsScale(3.0)
}

// `dealloc` takes both observers off
// a root layer that is still alive, whether the layer's last reference was its
// owner's or the root's, and leaves a root that was deallocated first alone.
// Core Animation's implicit transaction keeps the layers it changed until it
// commits, so each case flushes it before the last release.
@(test)
port__observer__dealloc_unregisters_its_observers :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	root_layer := ca_layer_create()
	defer root_layer->release()
	testing.expect(t, root_layer->observationInfo() == nil)

	{
		support.autorelease_scope()
		layer := observer_layer_create(root_layer)
		testing.expect(t, root_layer->observationInfo() != nil)
		layer->removeFromSuperlayer()
		CA.Transaction.flush()
		layer->release()
	}
	testing.expect(t, root_layer->observationInfo() == nil)

	{
		support.autorelease_scope()
		layer := observer_layer_create(root_layer)
		CA.Transaction.flush()
		layer->release()
		testing.expect(t, root_layer->observationInfo() != nil) // the root keeps its sublayer
		layer->removeFromSuperlayer() // the root's reference goes, and the layer with it
	}
	testing.expect(t, root_layer->observationInfo() == nil)

	{
		support.autorelease_scope()
		other_root := ca_layer_create()
		layer := observer_layer_create(other_root)
		CA.Transaction.flush()
		other_root->release()
		layer->release()
	}
}

// The first example of `layer_from_ca_layer`'s documentation.
@(test)
port__lib__layer__from_ca_layer__metal_layer_is_pre_existing :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	metal_layer := CA.MetalLayer.alloc()->init()
	defer metal_layer->release()

	layer := layer_from_ca_layer(metal_layer)
	defer layer_destroy(&layer)
	testing.expect(t, layer.pre_existing)
	testing.expect(t, layer.layer == rawptr(metal_layer))
}

// A `Layer` holds its own reference to a pre-existing `CAMetalLayer`, which
// `layer_destroy` releases.
@(test)
port__lib__layer__from_ca_layer__metal_layer_is_retained :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	metal_layer := CA.MetalLayer.alloc()->init()
	defer metal_layer->release()

	before := metal_layer->retainCount()
	layer := layer_from_ca_layer(metal_layer)
	testing.expect_value(t, metal_layer->retainCount(), before + 1)
	layer_destroy(&layer)
	testing.expect_value(t, metal_layer->retainCount(), before)
}

// The second example of `layer_from_ca_layer`'s documentation.
@(test)
port__lib__layer__from_ca_layer__ca_layer_gets_a_sublayer :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	ca_layer := ca_layer_create()
	defer ca_layer->release()

	layer := layer_from_ca_layer(ca_layer)
	defer layer_destroy(&layer)
	testing.expect(t, !layer.pre_existing)
}

// `Layer.layer` is the `Layer`'s +1 reference, and `layer_clone`,
// `layer_equal` and `layer_hash` see one layer.
@(test)
port__lib__layer__clone_into_raw_equal_and_hash_share_the_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	ca_layer := ca_layer_create()
	defer ca_layer->release()

	layer := layer_from_ca_layer(ca_layer)
	clone := layer_clone(layer)
	testing.expect(t, layer_equal(layer, clone))
	a, b := support.hasher_make(), support.hasher_make()
	layer_hash(layer, &a)
	layer_hash(clone, &b)
	testing.expect_value(t, support.hasher_finish(&a), support.hasher_finish(&b))

	other := layer_from_ca_layer(ca_layer)
	defer layer_destroy(&other)
	testing.expect(t, !layer_equal(layer, other))

	raw := (^CA.MetalLayer)(layer.layer)
	layer = {}
	testing.expect(t, raw == clone.layer)
	before := raw->retainCount()
	layer_destroy(&clone)
	testing.expect_value(t, raw->retainCount(), before - 1)
	testing.expect(t, clone.layer == nil)
	layer_destroy(&clone)
	raw->release()
}

// Off the main thread both view constructors return a `Layer` without a layer
// and touch no view.
@(test)
port__lib__layer__from_views_off_the_main_thread_give_no_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	Off_Main :: struct {
		view:    ^NS.Object,
		ns_view: Layer,
		ui_view: Layer,
		main:    bool,
	}
	r := Off_Main {
		view = NS.Object.alloc()->init(),
	}
	defer r.view->release()
	th := thread.create_and_start_with_data(&r, proc(data: rawptr) {
		r := (^Off_Main)(data)
		r.main = NS.Thread.isMainThreadStatic()
		r.ns_view = layer_from_ns_view(r.view)
		r.ui_view = layer_from_ui_view(r.view)
	})
	thread.join(th)
	thread.destroy(th)
	testing.expect(t, !r.main)
	testing.expect(t, r.ns_view.layer == nil)
	testing.expect(t, r.ui_view.layer == nil)
}

// One golden line: `<case>\t<step>\t<state>`.
Golden_Line :: struct {
	case_: string,
	step:  string,
	state: string,
}

read_golden :: proc(t: ^testing.T) -> (lines: []Golden_Line, ok: bool) {
	path := testkit.package_file("testdata/layers.tsv")
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return
	}
	list := make([dynamic]Golden_Line, context.temp_allocator)
	rest := string(data)
	for line in strings.split_lines_iterator(&rest) {
		fields := strings.split(line, "\t", context.temp_allocator)
		if !testing.expectf(t, len(fields) == 3, "a golden line without three fields: %q", line) {
			return
		}
		append(&list, Golden_Line{fields[0], fields[1], fields[2]})
	}
	return list[:], true
}

// The oracle's root layer and stack of `Layer`s.
Golden_Case :: struct {
	root:   ^CA.Layer, // Strong (+1).
	layers: [dynamic]Layer,
}

golden_case_destroy :: proc(c_: ^Golden_Case) {
	// Drop the layers before the root, as a host would.
	support.destroy_list(&c_.layers, layer_destroy)
	if c_.root != nil {
		c_.root->release()
	}
	c_^ = {}
}

golden_numbers :: proc(t: ^testing.T, words: []string) -> (out: [4]f64) {
	for w, i in words {
		v, ok := strconv.parse_f64(w)
		testing.expectf(t, ok, "not a number: %q", w)
		out[i] = v
	}
	return
}

// The oracle's `apply`.
golden_apply :: proc(t: ^testing.T, c_: ^Golden_Case, step: string) -> bool {
	words := strings.split(step, " ", context.temp_allocator)
	v: [4]f64
	switch words[0] {
	case "scale", "bounds", "frame", "position", "anchor":
		v = golden_numbers(t, words[1:])
	}
	switch words[0] {
	case "root":
		switch words[1] {
		case "calayer":
			c_.root = ca_layer_create()
		case "metal":
			c_.root = CA.MetalLayer.alloc()->init()
		case:
			return testing.expectf(t, false, "unknown root %q", words[1])
		}
	case "adopt":
		append(&c_.layers, layer_from_ca_layer(c_.root))
	case "adopt_top":
		append(&c_.layers, layer_from_ca_layer(c_.layers[len(c_.layers) - 1].layer))
	case "clone":
		append(&c_.layers, layer_clone(c_.layers[len(c_.layers) - 1]))
	case "drop":
		layer := pop(&c_.layers)
		layer_destroy(&layer)
	case "remove":
		c_.layers[len(c_.layers) - 1].layer->removeFromSuperlayer()
	case "scale":
		c_.root->setContentsScale(v[0])
	case "bounds":
		c_.root->setBounds({{v[0], v[1]}, {v[2], v[3]}})
	case "frame":
		c_.root->setFrame({{v[0], v[1]}, {v[2], v[3]}})
	case "position":
		c_.root->setPosition({v[0], v[1]})
	case "anchor":
		c_.root->setAnchorPoint({v[0], v[1]})
	case:
		return testing.expectf(t, false, "unknown step %q", step)
	}
	return true
}

// The oracle's `state`.
golden_state :: proc(c_: ^Golden_Case) -> string {
	b := strings.builder_make(context.temp_allocator)
	if c_.root == nil {
		strings.write_string(&b, "none sublayers=0")
		return strings.to_string(b)
	}
	sublayers := c_.root->sublayers()
	count := sublayers->count() if sublayers != nil else 0
	target: ^CA.Layer
	pre_existing: string
	if len(c_.layers) > 0 {
		layer := &c_.layers[len(c_.layers) - 1]
		target = layer.layer
		pre_existing = "true" if layer.pre_existing else "false"
	} else if count > 0 {
		target = (^CA.Layer)(sublayers->firstObject())
		pre_existing = "-"
	} else {
		strings.write_string(&b, "none sublayers=")
		strings.write_uint(&b, uint(count))
		return strings.to_string(b)
	}
	same := target == c_.root
	attached := target->superlayer() == c_.root
	bounds := target->bounds()
	position := target->position()
	frame := target->frame()
	strings.write_string(&b, "pre_existing=")
	strings.write_string(&b, pre_existing)
	strings.write_string(&b, " same=")
	strings.write_string(&b, "true" if same else "false")
	strings.write_string(&b, " sublayers=")
	strings.write_uint(&b, uint(count))
	strings.write_string(&b, " attached=")
	strings.write_string(&b, "true" if attached else "false")
	write_numbers(&b, " bounds=", {bounds.origin.x, bounds.origin.y, bounds.size.width, bounds.size.height})
	write_numbers(&b, " position=", {position.x, position.y})
	write_numbers(&b, " frame=", {frame.origin.x, frame.origin.y, frame.size.width, frame.size.height})
	write_numbers(&b, " scale=", {target->contentsScale()})
	return strings.to_string(b)
}

write_numbers :: proc(b: ^strings.Builder, label: string, values: []f64) {
	strings.write_string(b, label)
	for v, i in values {
		if i > 0 {
			strings.write_byte(b, ',')
		}
		support.write_rust_debug_f64(b, v)
	}
}

// Replays each case of testdata/layers.tsv, whose steps and states
// raw-window-metal 1.1.0 wrote, and compares the state after each step.
@(test)
port__observer__layers_follow_their_root_as_raw_window_metal :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	lines, ok := read_golden(t)
	if !ok {
		return
	}
	testing.expect(t, len(lines) > 0)
	c: Golden_Case
	defer golden_case_destroy(&c)
	for line, i in lines {
		if i == 0 || lines[i - 1].case_ != line.case_ {
			golden_case_destroy(&c)
			c.layers = make([dynamic]Layer)
		}
		if !golden_apply(t, &c, line.step) {
			return
		}
		got := golden_state(&c)
		testing.expectf(
			t,
			got == line.state,
			"%s, after %q:\n got  %s\n want %s",
			line.case_,
			line.step,
			got,
			line.state,
		)
	}
}
