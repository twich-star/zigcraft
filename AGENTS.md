# AGENTS.md

Guidance for AI coding agents (OpenCode, Claude Code, etc.) working in this repository.

## Rules

- **Clean-room only.** Never commit Mojang files (game jars, assets, decompiled source). They are rejected by `tools/check_public_tree.ps1`.
- This is a **Zig 0.17.1** project. Build with `zig build`, test with `zig build test`.
- Keep changes consistent with the existing code style; run `zig fmt` before finishing.
- Do not modify the user's Minecraft installation; `prepare` is read-only on the install.
- Users must own Minecraft: Java Edition + Microsoft account; assets are prepared locally from their own install.

## Workflow

- Run `zig build test` before considering work done.
- The public-tree guard must pass: `powershell -ExecutionPolicy Bypass -File tools/check_public_tree.ps1` (or `pwsh -File tools/check_public_tree.ps1`).

## Docs

Read [README.md](README.md) and [CONTRIBUTING.md](CONTRIBUTING.md) first.
