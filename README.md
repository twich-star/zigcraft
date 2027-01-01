# zigcraft

**A clean-room voxel game client and server written from scratch in Zig — compatible with Minecraft Java Edition.**

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Zig](https://img.shields.io/badge/Zig-0.17.1-f7a41d?logo=zig)](https://ziglang.org/)

> **Unofficial fan project.** zigcraft is not affiliated with, endorsed by, or sponsored by Mojang Studios or Microsoft. Minecraft is a trademark of Mojang Synergies AB / Microsoft Corporation.

---

## Why zigcraft?

- **Written in Zig** — fast startup, predictable performance, minimal memory overhead, and zero hidden runtime dependencies.
- **Clean-room & legal-first.** **No Mojang code or assets are in this repository.** Every line of Zig is written from public specifications and black-box protocol observation. (Unlike code translation, clean-room code does not create derivative works of Mojang's source.)
- **Bring your own game.** Players must own a legitimate copy of **Minecraft: Java Edition** and sign in with their own Microsoft account. Textures, sounds, and version metadata are prepared **locally on each player's PC** from their own installation — never downloaded from us and never uploaded to GitHub.

For full details, read [docs/legal.md](docs/legal.md) and [docs/cleanroom.md](docs/cleanroom.md).

---

## Project status (honest snapshot)

**Early-stage foundation (Milestone 0).** This repository currently contains:

- Protocol wire primitives: **VarInt / VarLong**, big-endian packet framing, and a handshake packet builder
- **NBT (Named Binary Tag)** binary reader and writer
- Chunk / region coordinate math
- **`zigcraft prepare`** — a local-only asset preparation tool that reads **your own installed** `.minecraft` files and extracts textures and `version.json` metadata into **your local zigcraft data folder** (outside this repository)
- A **local test TCP server** (`zigcraft test-server`) that implements handshake + status ping so protocol framing can be tested end-to-end

**Not yet built:** a 3D renderer, full gameplay, mob AI, or Microsoft OAuth sign-in UI. Those are planned in [docs/roadmap.md](docs/roadmap.md).

---

## Quick start

### Prerequisites

- **Zig 0.17.1** (matching CI)
- For `prepare`: **Minecraft: Java Edition** installed and run at least once on your computer (latest version recommended).

### Build and test

```sh
zig build
zig build test
```

### CLI commands

```sh
# Show help and version
zig build run -- help
zig build run -- version

# Check your local Minecraft installation (read-only check)
zig build run -- status

# Show wire-protocol summary and locally prepared protocol version
zig build run -- protocol

# Prepare local assets from YOUR OWN Minecraft install into a local cache OUTSIDE the repo
# (default output: %APPDATA%\zigcraft\prepared on Windows, ~/.local/share/zigcraft/prepared on Linux)
zig build run -- prepare

# Specify a version and/or custom paths explicitly
zig build run -- prepare --version 1.21.4 --minecraft-dir "C:\Users\you\AppData\Roaming\.minecraft" --out-dir "C:\zigcraft-local"

# Start a tiny local status-ping test server (binds 127.0.0.1 by default; use --bind 0.0.0.0 for LAN)
zig build run -- test-server --port 25565
```

### How local asset preparation works

1. `zigcraft status` / `zigcraft prepare` locate your Minecraft folder (`%APPDATA%\.minecraft` on Windows, `~/.minecraft` on Linux, `~/Library/Application Support/minecraft` on macOS) or use `--minecraft-dir`.
2. If `--version` is omitted, it picks the most recently used installed profile from `launcher_profiles.json`, falling back to the most recently modified version folder in `versions/`.
3. It reads `<version>.json` (for the jar name) and your local `<version>.jar` to extract **textures** (`assets/minecraft/textures/...`) and **`version.json`** (containing `protocol_version`, `data_version`, and version id) into your local zigcraft data folder.
4. It writes a local `zigcraft-local-manifest.json` recording what was prepared, **outside** the git working tree.

Your official `.minecraft` files are **never modified**.

### Launcher

The repository also contains a separate `launcher/` directory (mirroring the layout of the Horizon launcher) which builds the `zigcraft-launcher` executable:

```sh
zig build
./zig-out/bin/zigcraft-launcher help
```

It is currently a placeholder; the planned launcher will install zigcraft builds and prepare resources from your own Minecraft copy. See [launcher/README.md](launcher/README.md).

---

## Clean-room guard

Before opening a pull request, run the repository guard (works on Windows, macOS, and Linux with PowerShell):

```sh
# Windows
powershell -ExecutionPolicy Bypass -File tools/check_public_tree.ps1

# macOS / Linux (or Windows with PowerShell 7)
pwsh -File tools/check_public_tree.ps1
```

CI runs this check plus `zig build` and `zig build test` on every PR.

---

## Downloads

Prebuilt release binaries (Windows, Linux, macOS) are attached to each [release](https://github.com/twich-star/zigcraft/releases):

- https://github.com/twich-star/zigcraft/releases

Tags matching `v*` also trigger the [release workflow](.github/workflows/release.yml), which builds `ReleaseFast` binaries for `x86_64-windows`, `x86_64-linux-gnu`, and `x86_64-macos` and uploads them to the release.

---

## Contributing

We welcome human and AI contributors! See:

- [CONTRIBUTING.md](CONTRIBUTING.md) — contribution workflow and PR rules
- [CONTRIBUTORS.md](CONTRIBUTORS.md) — project contributors (founding contributors: **twich-star** and **Big Pickle (OpenCode)**)
- [docs/cleanroom.md](docs/cleanroom.md) — clean-room rules (never translate decompiled code)
- [docs/architecture.md](docs/architecture.md) — codebase layout
- [docs/roadmap.md](docs/roadmap.md) — milestone plan

---

## License

[MIT License](LICENSE) — Copyright (c) 2027 twich-star and zigcraft contributors.
