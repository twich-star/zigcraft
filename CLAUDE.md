# CLAUDE.md

Guidance for Claude Code when working in this repository.

## Project

zigcraft is a clean-room, unofficial voxel game client and server written from scratch in Zig, compatible with Minecraft Java Edition.

## Commands

- Build: `zig build`
- Tests: `zig build test`
- Format: `zig fmt src build.zig`
- Public-tree guard: `powershell -ExecutionPolicy Bypass -File tools/check_public_tree.ps1` (or `pwsh -File tools/check_public_tree.ps1`)

## Rules

- Never commit Mojang files (jars, assets, decompiled source).
- Keep changes consistent with existing code style.
- Do not modify the user's Minecraft installation.
