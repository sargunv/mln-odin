// The forms of `derive(Json)`: every kind of field, option, enum and union.
package mln_json

import "base:runtime"
import "core:time"

import serde_json "mln:third_party/serde_json"

// derive(Json)
Shade :: enum {
	Light,
	Very_Dark,
	Other, // json:"??"
}

DEFAULT_WEIGHT :: 1.5

// Every kind of field.
// derive(Json)
Part :: struct {
	name:      string,
	count:     int,
	weight:    f32 `json:"weightKg" default:"DEFAULT_WEIGHT"`,
	shade:     Shade `json:",optional"`,
	origin:    [2]f64,
	size:      [3]u32,
	note:      Maybe(string),
	hint:      Maybe(string) `json:",optional"`,
	parent:    Maybe(^Part) `json:",omitempty"`,
	next:      ^Part,
	tags:      [dynamic]string `json:",optional"`,
	parts:     [dynamic]Part,
	samples:   [dynamic]Maybe(u8),
	aliases:   Maybe([dynamic]string),
	file:      string `json:",path"`,
	timeout:   time.Duration `json:",with=duration"`,
	pinned:    bool `json:",optional,omitempty"`,
	extra:     serde_json.Value `json:",optional"`,
	extras:    [dynamic]serde_json.Value `json:",optional"`,
	uses:      int `json:"-"`,
	allocator: runtime.Allocator,
}

part_destroy :: proc(self: ^Part) {
	self^ = {}
}

duration_to_json :: proc(self: ^time.Duration, s: ^serde_json.Serializer) {
	serde_json.serializer_i64(s, i64(self^))
}

duration_from_json :: proc(
	source: serde_json.Source,
	allocator := context.allocator,
) -> (
	result: time.Duration,
	err: serde_json.Error,
) {
	return time.Duration(serde_json.read_i64(source) or_return), nil
}

// An object of its variant's name, or that name alone.
// derive(Json)
Shape :: union #no_nil {
	Shape_Empty,
	Shape_Circle,
	Shape_Outline,
	string, // json:"named"
	[dynamic]Shape, // json:"group"
}
Shape_Empty :: struct {}
Shape_Circle :: struct {
	radius: f64,
	shade:  Maybe(Shade),
}
Shape_Outline :: distinct [2]f64

shape_destroy :: proc(self: ^Shape, allocator := context.allocator) {
	self^ = {}
}

// An object that says its variant in `kind`.
// derive(Json(tag = kind))
Step :: union #no_nil {
	Step_Move,
	Step_Wait, // json:"pause"
}
Step_Move :: struct {
	to:    [2]f64,
	label: Maybe(string) `json:",omitempty"`,
}
Step_Wait :: struct {
	seconds: f64,
}

// The members of its step are among its own.
// derive(Json)
Task :: struct {
	id:   u64,
	step: Step `json:",flatten"`,
}

// derive(Json(deny_unknown))
@(private)
Job :: struct {
	tasks: []Task,
	names: []string `json:",optional,omitempty"`,
	shape: Shape,
}
