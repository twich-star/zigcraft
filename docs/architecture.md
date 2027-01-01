# zigcraft Architecture

zigcraft is structured as a small set of focused Zig modules so client, server, and tooling can share core logic.

```
src/
  main.zig               # CLI entry point: help, version, status, protocol, prepare, test-server (alias: server)
  root.zig               # Library root re-exporting public modules for tests and external use
  core/
    protocol.zig         # VarInt / VarLong, length-prefixed packet framing, handshake & ping builders
    nbt.zig              # NBT binary reader/writer (named tags, lists, compounds, arrays)
    uuid.zig             # UUID formatting, parsing, and byte/integer conversion
    chunk.zig            # Block/chunk/region coordinate math (floor-div, local coords, packed keys)
    zip.zig              # Clean-room ZIP reader (central directory, store/deflate, CRC-32, Zip-Slip guard)
  prepare/
    assets.zig           # Local-only extraction from user's own .minecraft jar into local cache
  net/
    server.zig           # Minimal local TCP server (handshake + status request + ping/pong for testing)
tools/
  check_public_tree.ps1  # PowerShell repo guard run in CI to block proprietary files and local caches
launcher/
  src/main.zig          # Placeholder launcher entry point (planned: install builds, prepare resources)
tests/
  README.md             # Cross-module/CLI-level tests (unit tests live next to the code)
benchmarks/
  README.md             # Planned benchmarks (protocol, chunk math, ZIP)
```

`tools/check_public_tree.ps1` is a repository script (not a Zig source module) so it can run in CI
before Zig is even installed. `src/core/zip.zig` exists so `prepare` can read the user's own local
client jar directly in Zig without shelling out to external unzip tools or adding C dependencies.

## Design principles

1. **Clean-room first.** Every module is implemented from public specifications and observed wire behavior.
2. **Zero dependency on Mojang binaries in source control.** Dependencies in `build.zig.zon` (if any are added later) must be permissive open source.
3. **Offline-friendly core tests.** All unit tests run without a Minecraft account or network access. Any test that connects to a server must be opt-in.
4. **Explicit protocol versioning.** Protocol version numbers are read from the user's own installed `version.json` during `prepare` (or passed explicitly on the CLI), so zigcraft never guesses wrong version numbers for new Minecraft releases.

## Roadmap summary

See [roadmap.md](roadmap.md) for milestone planning.
