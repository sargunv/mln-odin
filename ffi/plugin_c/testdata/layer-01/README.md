# replay.txt

What a layer, a style member, a feature transform, expression and projection plugins of the Rust `mln-rs-plugin-c` say
to their host, and what they read of its replies, when they call every method the SDK gives them. The host answers with
canned replies in six modes, each from a `# <mode>` line on: with every field set, with `None`, false or an empty list,
with property values of another type, with an error, with success but no reply, and with a reply and then an error.

The Rust program that wrote the file is not in this tree. Bytes 38 to 41 of the answers to callback 259, an evaluation,
were edited to the header's `mln_plugin_evaluation_result`: the blend of the n-th evaluation is n modulo 6.
Bytes 280 to 283 of a lent Direct3D 12 pass were edited to its sample count, 45.
The third value of a frame's shadow was taken out of the answers and of what the plugin saw, and a tile's `shadow_only`
was put into both: true where the host answers.

Lines, whose tokens are separated by spaces; bytes are hexadecimal, `-` for none, `<Hn>` for the little-endian `u64`
handle n that the guest gave the host and `<Vn>` for its `Wire` encoding:

- `> <op> <handle> <request> <payload> = <status> <reply> <reply payload> <diagnostic>`: a call to the host and its
  answer. A reply of `~` is not written. A request or payload of `*` holds the process's own pointers or ids.
- `: <label> <value>`: what the plugin saw. A float is its bits after `f`, an enum its number, a struct its fields in
  braces, a union's variant `#<index>` and its value, `None` is `none` and an error `error <status> <message>`.
- `@ <callbacks> <op> <handle> <request> <payload>`: a call to the guest through the callbacks of the n-th registration
  or after-GPU push, whose lines follow until its answer, `= <status> <reply> <reply payload> <diagnostic>`.
- `x <callbacks>`: the host releases those callbacks.
