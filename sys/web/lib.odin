// Package mln_sys_web names the JavaScript values that a WebAssembly module's
// Odin code holds, such as a canvas or an `ImageBitmap`. The values are in the
// `objects` of the module's `Module` (module.js), and Odin has their numbers.
//
// The type is there on every system, for the interfaces that name one; only a
// browser's module has any values.
package mln_sys_web

// The number of a JavaScript value: an index into `Module.objects`. The zero
// value names none.
//
// `Module.store` gives one out, which holds the value until `object_destroy`.
// Whoever has the number of a value then borrows it, as a field's or a
// parameter's comment says.
Object :: distinct u32
