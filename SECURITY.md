# Security Policy

## Reporting a vulnerability

Please open a private security advisory on GitHub for this repository, or open an issue with minimal details if it does not involve sensitive exploit information. Do not post account tokens, Microsoft refresh tokens, or Minecraft session tokens in public issues.

## Proprietary files in the repository

zigcraft is a clean-room project. If you ever find Mojang/Microsoft code, textures, sounds, jars, or decompiled classes in this repository or its git history, **open a high-priority issue immediately** so it can be removed (including from git history if needed).

Automated protection:
- CI runs `tools/check_public_tree.zig` on every pull request.
- `.gitignore` blocks jars, classes, region files, and extracted `assets/minecraft` directories.
