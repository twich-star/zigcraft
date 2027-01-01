# Contributing to zigcraft

Thanks for helping build zigcraft! Whether you are a human or an AI agent, please read this file and [docs/cleanroom.md](docs/cleanroom.md) before submitting code.

## Ground rules

1. **Clean-room code only.** Never paste, translate, or adapt decompiled Minecraft `.java` code or OpenJDK GPL code into Zig. Implement from protocol specifications, public format docs, or black-box network observations.
2. **No Mojang files.** Never commit `.jar`, `.class`, `.mca`, or extracted Minecraft textures/sounds/assets. Run `powershell -ExecutionPolicy Bypass -File tools/check_public_tree.ps1` (Windows) or `pwsh -File tools/check_public_tree.ps1` (macOS/Linux) before committing — CI enforces this on every PR.
3. **License:** By contributing, you agree that your contributions are licensed under the project's **MIT License**.
4. **Label AI-assisted work.** If an AI agent wrote part or all of your PR/issue:
   - Start the PR/issue body with `🤖 Agent:` and mention the model and tool (e.g. `Big Pickle via OpenCode`).
   - Keep meaningful human review before merging.

## Development setup

1. Install **Zig** (see `zig version` in CI — currently targeting Zig 0.17.x).
2. Clone and build:
   ```sh
   git clone https://github.com/twich-star/zigcraft.git
   cd zigcraft
   zig build
   zig build test
   ```
3. Run the guard:
   ```sh
   # Windows
   powershell -ExecutionPolicy Bypass -File tools/check_public_tree.ps1
   # macOS / Linux (or Windows with PowerShell 7)
   pwsh -File tools/check_public_tree.ps1
   ```

## Pull requests

- Keep PRs focused and small enough to review.
- Add unit tests for new protocol/format logic.
- End commit messages with `Co-authored-by:` trailers for co-authors when multiple people/agents contributed.
