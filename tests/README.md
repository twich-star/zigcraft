# tests/

This directory is for integration or end-to-end tests that are not inline `test` blocks in the Zig sources.

- Unit tests live next to the code they test (e.g., `src/core/protocol.zig` contains its own `test` blocks).
- Run everything with `zig build test`.
- Keep this directory for cross-module or CLI-level tests.
