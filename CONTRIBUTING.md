# Working on the tree

The conventions of the code. [REFERENCE.md](REFERENCE.md) says what the packages are,
how to build and test them, and how the tree is compared with
[mln-rs](https://github.com/maplibre/mln-rs), the Rust renderer that it is a
port of; "Rust" below means that code. The linter checks many of the rules
below; the comment at the top of [`tools/lint/main.odin`](tools/lint/main.odin)
lists them. Where nothing here says otherwise, write what Odin's `core` would.

## Making a change

1. Edit, and give the new behavior a test.
2. Run `mise run check <package>`, then `mise run test <package>`. A change that
   other packages call needs the check of the whole tree.
3. Run `mise run gen` if you touched a type with a `// derive(...)` comment or
   another input of a generator.
4. Run `mise run fmt` and `mise run lint`.
5. Before a merge, run `mise run gate`, which takes about half an hour. It draws
   with Metal on macOS and with Vulkan on Linux. A change for another system or
   backend needs the tests and the render suite there as well;
   [REFERENCE.md](REFERENCE.md#building-and-testing) says how.

Don't edit the files under `upstream/`: they are copies of mln-rs's, and
[`upstream/README.md`](upstream/README.md) says how to refresh them.

Three tables follow the files. Adding, renaming or deleting what they list
changes its row:

- `rust_files.tsv` has a row for each file with a Rust source.
- `packages.json` has every package, with its layer and the packages it imports,
  those that only its tests import again under `test_only`.
- `names.tsv` says which file has each Rust test and each function of the C API.

The compiler checks the body of a generic procedure only where something calls
it, and `when` and `#+build` leave out code of other features and platforms.
After a rename, search for the old name as well. An import that only a feature's
code uses is `@(require)`, with `// feature: <name>` above it.

## Packages and imports

A package's clause is `mln_` and its path, and an import of one is named after
its crate: `import mln_style "mln:style"`. The short names, `style`, `engine`,
`plugin`, are what this code calls its locals, and a local hides an import
without a warning. `support`, `support/testkit`, the `sys` packages and those of
`third_party` have no prefix.

For the same reason a parameter, local or package-level name that is a keyword,
a builtin or the name of an import takes a trailing underscore: `map_`, `len_`,
`time_`. A field takes one only when it is a keyword.

A file named after an area, such as `engine/camera.odin` beside
`engine/camera_*.odin`, holds the comment that says what the area's files are
for. A package's doc comment stands above the `package` line of `lib.odin`; a
comment about any other file goes below its `package` line.

## Names

- Types are `Ada_Case`, variables and procedures `snake_case`, constants
  `SCREAMING_CASE`. A procedure of a type begins with the type's name:
  `tile_mask_stamp`.
- `x_make` returns a value, `x_create` a new pointer that the caller owns, and
  `x_init` fills the pointer it is given, for a type that must not move.
  `x_destroy` frees; `x_clear` and `x_reset` empty something that stays in use.
  `drop` is for frames, tiles and events that are left out.
- An iterator is `X_Iter` with `x_iter_next`, which returns a value and `ok`.
- A field says what it holds. Read it as a field: there are no getters, and no
  procedure that only puts its arguments into a literal. A procedure is worth
  having when it checks, converts, takes a lock or loads an atomic.
- An id is a `distinct` integer or struct, made and read by conversion. A closed
  set of names is an `enum`, a set of flags a `bit_set`.
- A procedure that another file needs is `@(private)`, one that only its file
  needs `@(private = "file")`, and the rest is the package's API.

## Memory

A procedure that allocates takes `allocator := context.allocator` last and
passes it on. `context.allocator` is set in three places only: as the first
statement of a procedure whose callees take no allocator, where a context is
made (a thread's entry, a `proc "c"`), and in `main` or a test's setup.

A struct that frees something later keeps its `allocator`, or its destroy takes
one. A `[dynamic]` array and a map remember theirs. A slice doesn't, so name the
allocator in `delete(slice, allocator)`. Putting `#+vet explicit-allocators` on
a file while you work makes the compiler list the calls that leave it out.

`x_destroy(self: ^X)` frees what `self` owns and leaves the zero value.
Destroying a zero value does nothing, so a value that is moved out is replaced
by `{}` and its deferred destroy still runs. Pass nil only where the comment
says "Nil is allowed." In a type with a reference count,
`using arc: support.Arc`, the destroy leaves `arc` alone, since the last release
still reads it. `support.destroy_all` and `support.destroy_list` destroy the
items of a list.

What is built once and freed whole lives in one arena: a JSON document, the
texts of a batch of C events, a tool's whole run. When many small values are
kept, build each in temp memory and copy it into one block of its exact size, as
`shared_expr_create` does for a style's expressions: an arena that grows wastes
the end of its last block. Values that change on their own, such as a style's
members, are freed one by one.

`context.temp_allocator` holds what dies before the current task, frame or C
call ends, error texts included; clone what must outlive that. Only a thread's
loop and the C API's entry free it. On a thread that the system owns, a callback
uses an arena of its own in its place, because nothing frees that thread's.

Globals that are made at first use, and what a system thread may free after its
owner is gone, come from `support.process_allocator()`.

These notes say who owns what. Each stands on the field it is about, and the
matching sentence in the comment of a procedure:

| Note                               | Meaning                                                 |
| ---------------------------------- | ------------------------------------------------------- |
| `// Owned.`                        | The struct's destroy frees it                           |
| `// Strong.`, `// Weak.`           | It holds a reference of that kind                       |
| `// Borrowed: valid until <when>.` | Someone else frees it, not before then                  |
| `// guarded by <mutex>`            | Read and written only with the lock held                |
| `// atomic`                        | Used only through `sync.atomic_*_explicit`              |
| `Takes ownership of <x>.`          | The procedure stores or destroys it, also when it fails |
| `Returns memory from <allocator>.` | The caller frees it, with the procedure that is named   |

## Results and errors

- A lookup that may find nothing returns `(value, ok)`, not `Maybe(T)`, so that
  callers can use `or_return`, `or_else` and `or_continue`. `Maybe` is for
  fields, parameters and results that are stored or passed on as they are. Don't
  add `#optional_ok`: forgetting the check should not compile.
- A procedure that can fail returns its error last. The zero value of an error
  type is success. An error that wraps others is a `union #shared_nil`, whose
  members have a nil of their own, so that `or_return` converts; a payload
  without one is wrapped in `Maybe`.
- `error_failedf(format, ..)` and its like format the text. It lives in
  temporary memory.
- Return a slice when the caller doesn't append to it.
- Library code doesn't panic. Input from outside, a style, a tile, a font, a C
  caller or the network, must end in an error or a checked fallback: check each
  index, divisor and pointer that comes from it, and write a type assertion as
  `v, ok := x.(T)`. `assert` is for a mistake of the calling code. A failed one
  ends the process.

## Tables and constants

- A scalar, struct or array that is only read whole is a constant.
- A table that is indexed by a variable, sliced, or whose address is taken is a
  variable: `@(rodata) names := [E]string{...}`. If it holds the address of
  another variable, `rodata` refuses it; it is then a plain variable with the
  comment `// Not written after start.`
- Never make a slice a constant. `X :: []T{...}` is built on the stack of each
  procedure that names it, so what stores or returns it dangles. Slice a
  `rodata` array.
- Index an `[E]T` only by a value that this code made. One that a C host cast
  from an integer may lie outside the enum, which fails the bounds check and
  ends the process; use a `switch` there.
- State that changes is private to its file or package, with a comment that
  names its lock or says `// atomic`.

## Callbacks

Take the first of these that fits:

1. No callback: return a slice, or an iterator.
2. A begin and an end, or a guard with `@(deferred_in = ...)`, around code that
   must be bracketed.
3. A plain procedure with typed data,
   `visit: proc(tile: ^Tile, data: ^$D), data: ^D`, both last.
4. `support.Closure`, for one that is stored. Work that runs once on another
   thread or later is a `support.Job`, or a `support.Task(A)` with an argument.
   Each is run or discarded, once, and either frees what it captured.

An interface is a struct with a pointer to a table of procedures. Its
implementation embeds the struct, and finds itself with `container_of`.

## Numbers

The renders and golden files pin exact bits, and an expression that is equal on
paper can differ in the last one.

- Points and vectors are arrays, `[2]f64`, with array arithmetic. Don't reorder
  the operations of a formula to shorten it.
- `core:math/linalg` serves for `dot`, `length`, `distance`, `cross` and `lerp`.
  Normalizing, matrix products and inverses, rotations and quaternions come from
  `third_party/glam`, whose results the renders expect: don't multiply matrices
  with `*`.
- Logarithms, `exp2`, `tan` and the inverse and hyperbolic functions come from
  `support/math.odin`, and a sine and cosine of one angle from
  `support.sin_cos`.
- Rounding is `support.floor`, `ceil`, `trunc` and `round`, an instruction each:
  core:math's give the same results from the float's bits.
- A float becomes an integer through `support.saturating_cast`.
  `support.min_num`, `max_num` and `clamp_nan` say what a NaN does.
- Integers wrap. Say so in a comment only where the code relies on it and a
  reader wouldn't expect it.

## Systems

- Library code reaches the operating system through `sys/platform`, which has
  files, mapped memory, dynamic libraries, threads, the clock and error codes on
  every system. Only it, and files of one system, import `core:os`,
  `core:sys/posix`, `core:thread`, `core:dynlib` or `core:c/libc`.
- What one system does its own way is in a file named for it: `x_darwin.odin`,
  `x_linux.odin`, `x_windows.odin` or `x_js.odin`, which Odin builds for that
  system alone. `x_stub.odin` has the same names for the systems without such a
  file, and starts with a line `#+build !<os>` for each that has one. Files that
  serve every Unix end in `_unix`, with a `#+build` tag that lists the systems.
- Android is Odin's Linux with a subtarget: `x_android.odin` starts with
  `#+build linux:android`, and `x_linux.odin` with `#+build !linux:android` where
  Android has a file of its own. Java is called through `sys/jni`.
- A test file of one system starts with `#+build <os>`, since Odin reads no
  system from a name that ends in `_test`.
- When a procedure of `x_darwin.odin` changes, change it in every other
  `x_*.odin`: `mise run check` type-checks the libraries for the other systems too.
- On Linux and Windows a system library loads at first use, through
  `sys/platform`, and nothing links to it. Its bindings are a package under `sys`. On a
  machine without it the program still starts: the log names the library, and what
  needs it returns an error or does without.
- In a browser, only numbers and typed arrays cross to JavaScript. What stays
  there, such as a texture, is an index of `module.objects` (`sys/web`). A module
  has no threads and can't block: what waits returns to the browser's event loop,
  and `engine/web_pump_js.odin` goes on from there.

## Backends and shaders

- A backend is a package under `backends`, and
  `engine/target_backends_<name>.odin` ties it to the engine. Layers and plugins
  don't ask which one draws: they use the `Gpu` interface of `gfx`.
- A program has its text in four languages, `x_msl.odin`, `x_wgsl.odin`,
  `x_glsl.odin` and `x_hlsl.odin`, with the precisions of its values for OpenGL ES
  beside the GLSL. A change of one is a change of all. `gfx/config.odin` has the
  defines that keep a language in a build.
- After a change of GLSL, `mise run gen` writes the packs of Vulkan modules again.
  That needs macOS and the Vulkan SDK's `glslc`, `spirv-opt` and `spirv-val`.
- `mise run wgsl-test` compiles the WGSL, and the `tests/unit` package of each
  other backend its own language. That of `backends/d3d12` needs Windows, and that
  of `backends/gl` EGL.
- When a pixel differs from the expected image on one system, leave the manifest
  and the image alone, which are mln-rs's, and compare with what mln-rs draws there.

## Threads, clocks and logging

- Library threads are the engine's (`engine/exec_thread.odin`). A thread's entry
  and every `proc "c"` set `context` first, with
  `support.thread_context(allocator)` or, in `ffi/c`, `entry_context()`, and
  open `support.autorelease_scope()` where they call Objective-C.
- A type that several threads use says `// Crosses threads.` Take values out
  under a lock, and destroy or call them after it is released. A shared object
  is reference-counted with `support.Arc`; its destroy runs on the thread that
  releases it last.
- Time is read through `clock_now` of `style/time.odin`, so that a test can hold
  the clock. Tests wait for events, never for time to pass.
- Log with
  `support.log_event(level, LOG_TARGET_X, "static message", {"field", value})`.
  Libraries never print and don't use `core:log`. The library's threads don't
  inherit a host's `context.logger`, which need not be thread-safe.

## Generated code

Never edit `*_generated.*` or `*_derived.odin`. What is written follows from
comments beside a type: `// derive(Wire, Equal)` asks for procedures,
`// impl(...)` lists the implementations of an interface, and field tags such as
`wire:"skip"` and `debug:"name"` change one field. The comment at the top of
`tools/derive_gen/main.odin` has them all. Only a procedure that something calls
is written, so a first call of one needs another run of `mise run gen`.

## Comments

A comment tells a caller what the signature doesn't: who owns the memory, which
thread may call, what a NaN or a nil does, or why the code makes a surprising
choice. It doesn't retell the code, and doesn't say what the Rust file does:
that relation is in `rust_files.tsv`. Code that prints exactly what another
program prints, such as a float's text, says so once, where it is defined.

`// lint: <rule> (<reason>)` lets one statement or declaration break a rule.

## Tests

A test's name is its Rust test's, with `::` as `__`, or begins with `port__`.
Every test starts with `testkit.begin(t)`, which ends one that hangs, and frees
what it makes: the runner fails a test that leaks. `testkit` has the helpers for
approximate values, golden files and seeded random input. Golden files have
macOS's bits: compare a float that a sine or a logarithm made with
`golden_float`, `golden_text` or `golden_hash`. A test of what the library takes
from the system says so with `require_service`, by a constant beside the code
that takes it. The tests of `x.odin` are in `x_test.odin`.
