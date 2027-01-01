# Legal and Trademark Information

zigcraft is an **unofficial, independent fan project**. It is **not affiliated with, endorsed by, sponsored by, or connected to Mojang Studios or Microsoft**.

"Minecraft" is a trademark of Mojang Synergies AB / Microsoft Corporation. We use the name "Minecraft" only to describe **interoperability** (e.g., "compatible with Minecraft Java Edition servers/worlds"), not as the name or branding of this project.

## What zigcraft is

- An original game engine, client, and server written from scratch in **Zig**.
- Licensed under the **MIT License** (see [LICENSE](../LICENSE)).

## What zigcraft does NOT do

- **Never distributes Mojang/Microsoft code or assets.** Our Git repository, releases, and source archives contain zero Mojang code, textures, sounds, or jars.
- **Never asks users to pirate Minecraft.** Players must own a legitimate copy of **Minecraft: Java Edition** and sign in with their own Microsoft account.
- **Never modifies your official Minecraft installation.** The `prepare` command only **reads** from your local Minecraft directory and writes to a separate local zigcraft data directory outside the repository.

## How local asset preparation works

When a user runs `zigcraft prepare`:

1. The tool reads the user's own installed Minecraft Java files from their local machine (for example `%APPDATA%\.minecraft` on Windows).
2. It extracts PNG textures (`assets/minecraft/textures/**.png`) and the client's `version.json` metadata (which contains `protocol_version` and `data_version`) into the user's **own local zigcraft data folder** (outside the git repo, e.g. `%APPDATA%\zigcraft\prepared`).
3. Nothing is uploaded to GitHub. Every user prepares their own local copy from their own purchased game, the same way a personal resource-pack converter or local datapack works for personal use.

## Why we do not translate or decompile Minecraft's Java code

- Decompiling or translating Minecraft's Java code creates **derivative works** of Mojang's copyrighted source code, and distributing those translations is not permitted by Mojang's EULA/Terms.
- Even running a decompiler/translator on a user's machine and then uploading the translated code to GitHub is copyright infringement of the resulting derivative code.
- Therefore **every line of Zig code in zigcraft is written from scratch** by our contributors, based on:
  - publicly documented protocols, file formats, and mathematics (e.g., VarInt, NBT format, chunk storage concepts);
  - publicly observable protocol behavior;
  - clean-room specification notes.

See [cleanroom.md](cleanroom.md) for the exact rules contributors must follow.
