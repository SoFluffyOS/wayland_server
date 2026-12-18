# Agent guide

A pure-Dart library for the protocol side of a Wayland compositor. No Flutter, and no native code.

## Rules

- **Never trust the client.** Check every size, offset, id and interface before using it, and answer a broken request with the protocol's own error (`postError`), which disconnects the client. Close any descriptor you don't keep.
- **Generated code is generated.** Never edit `lib/src/protocol/*.g.dart` by hand: change `tool/generate.dart` and run `dart run tool/generate.dart`. Commit the generated files with the generator change.
- **Protocol XML comes from upstream,** as the submodules in `third_party`, pinned to release tags. Bump them on purpose, in their own commit.
- **The library stops at the protocol.** Rendering, window management and input routing belong to the compositor using it. Helpers that every compositor needs the same way, such as shared-memory buffers, may live here.
- **Behave like libwayland.** When unsure how to answer an edge case, do what libwayland's server does, and test it.

## Conventions

- Conventional commits: `feat(wire): …`, `fix(shm): …`, `test: …`, `docs: …`.
- Every public member has a doc comment; the analyzer enforces it.
- Tests run with a time limit: `timeout 600 dart test --timeout 30s`.
- Tests that need real clients go in `test/linux_test.dart` and skip when the client isn't installed.
- No mention of private projects or internal names in the code, docs or commits.
