# zigcraft Roadmap

zigcraft aims to become a clean-room voxel client and server written in Zig, compatible with Minecraft Java Edition. This is a long-term open-source journey — milestones are honest about what is built vs. planned.

## Milestone 0 — Foundation (this initial commit)

- [x] Clean-room repository layout, MIT license, contributor rules, and CI public-tree guard
- [x] Protocol wire primitives: VarInt, VarLong, packet framing, handshake packet builder
- [x] Binary NBT reader/writer
- [x] Chunk/region coordinate math
- [x] Local-only asset preparation from a user's own installed `.minecraft` directory (textures + `version.json` metadata), output kept outside the repository
- [x] Minimal local TCP handshake/status test server so protocol framing can be exercised end-to-end

## Milestone 1 — Server list ping & login handshake (next)

- [ ] Status response JSON + ping/pong timing against vanilla servers (user enters server address)
- [ ] Microsoft OAuth device-code login flow (user authorizes in browser; tokens stored locally in OS keyring/config outside repo)
- [ ] Configuration for online-mode / offline-mode LAN testing

## Milestone 2 — Chunk decoding & local world data

- [ ] Registry parsing and block state mapping (from local prepared data)
- [ ] Region file (`.mca`) reader with zlib decompression
- [ ] Paletted container decoding for block states and biomes
- [ ] Heightmap and lighting bit-array unpacking

## Milestone 3 — First rendered world

- [ ] OpenGL / Vulkan (or sokol-zig) window and camera
- [ ] Greedy mesher / culled chunk meshing with face culling
- [ ] Texture atlas built **locally** from the user's `prepare` output (never committed)
- [ ] First-person controls, collision, gravity

## Milestone 4 — Gameplay & multiplayer parity

- [ ] Block break/place packets, inventory state synchronization
- [ ] Entity position updates, interpolation, basic physics
- [ ] Dimension handling, chat, player list
- [ ] Parity harnesses comparing zigcraft and vanilla outputs for given inputs (block breaks, chunk packets, world serialization)

## Milestone 5 — Modding & tooling

- [ ] Data-driven content packs (original or user-local)
- [ ] Dedicated headless server with configurable tick rate
- [ ] Benchmarks and parity reports published transparently
