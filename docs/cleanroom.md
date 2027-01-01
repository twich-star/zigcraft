# Clean-Room and Code Provenance Rules

These rules protect the project, its contributors, and users. They apply to **everyone** (humans and AI agents) and to **every commit**.

## 1. Never commit proprietary material

Never add, commit, or paste into this repository:

- Minecraft jars, `.class` files, decompiled `.java` files, CFR/FernFlower/Vineflower output, or mappings derived by decompiling and distributing source;
- textures, models, sounds, fonts, or language files from Minecraft (unless it is original fan art / original work created by us);
- OpenJDK source code or code translated from GPL-licensed Java runtime libraries (OpenJDK is GPL — incompatible with our MIT license and a clean provenance boundary).

CI runs `zig run tools/check_public_tree.zig` to catch common violations automatically, but passing CI does not override these rules.

## 2. What we MAY read and use

- Public protocol documentation and wikis describing packet layouts and network formats;
- Public specifications of open formats (NBT, gzip/deflate, Anvil region file container layout, UUIDs, JSON);
- Mathematical algorithms and algorithms described in textbooks, research papers, or public standards;
- Standard libraries with MIT/BSD/Apache-2.0 compatible licenses (respecting attribution requirements and recording them in `THIRD_PARTY_NOTICES.md`).

## 3. How we achieve compatibility

Compatibility is achieved through **clean-room specification and behavioral parity testing**, not by copying or translating source:

1. **Black-box observation:** run two compatible processes (a vanilla server we are authorized to run and our zigcraft client, or vice versa) and record the network packets or world files they exchange. Observing network bytes sent to us by a server we connect to is protocol observation, not copying source code.
2. **Document first:** write down the specification in `docs/protocol/` or `docs/spec/` (packet IDs, field order, endianness, scaling factors) in our own words.
3. **Implement from the spec:** write Zig code from the spec document. If the same person/agent writes both the spec and the code, the spec must cite only protocol observations or public format docs — never decompiled Java lines.

## 4. Local-only asset preparation

`zigcraft prepare` runs **only on a player's own computer** and reads **only that player's own installed game** to populate a **local, non-git-tracked cache**.

- Output default location on Windows: `%APPDATA%\zigcraft\prepared\assets` (never inside this repo).
- The `.gitignore` and `check_public_tree` tool block `assets/minecraft/` and `*.jar` from being committed.
- We never ship a pre-populated asset pack in Releases. Users run `zigcraft prepare` themselves.

## 5. AI and agent contributions

- Agents must label pull requests and issues with `🤖 Agent:` and name the model and tool.
- Agents must never be pointed at decompiled Minecraft `.java` files as input for "translating" them into Zig. Doing so violates our clean-room rules even if variable names are changed.
