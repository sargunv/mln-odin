What the Rust plugin host (ffi/c/src/plugin_host) answers to a plugin's entry
and to the loads of plugins, one case a line as `<case>\t<answer>`.
`plugin_host_loader_test.odin` replays it. An answer is a status and either the
diagnostic's message or, for 0, the hexadecimal bytes of the reply and its
payload. `*` stands for what differs between runs or systems.

- `call <opcode> <handle> <request>[+<payload size>]`: a call with bytes that
  aren't meant for it (`empty`, `zeros<n>`, `ones<n>`), for every opcode and its
  unknown neighbours.
- `program <json>`: creates a program, which the `PROGRAM_BUFFER_ID` and
  `PROGRAM_TEXTURE_SLOT` lines after it ask for a name, unless they say that the
  handle is 0.
- `live <opcode>`: a call on the last program with the request `abc`, or an
  empty one to release it. `released` is a call after its release.
- `raw`: null views and writers.
- `entry <status>[ said]`: an entry that returns the status, with a message.
- `library`, `kind`: modules that don't load.

A script that calls the Rust library wrote the file, on macOS.
