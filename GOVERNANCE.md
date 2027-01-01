# GOVERNANCE

Decisions about policy, licences, releases, and contributor attribution for zigcraft are recorded here.

## Current decisions

- Licence: MIT (see [LICENSE](LICENSE) and [LICENSES/MIT.txt](LICENSES/MIT.txt)).
- Project name: zigcraft. The repository is `twich-star/zigcraft`.
- CI: GitHub Actions on ubuntu-latest and windows-latest with Zig 0.17.1; the public-tree guard runs first.
- Releases: tagged `v*` builds produce binaries attached to a GitHub release (see `.github/workflows/release.yml`).

## How decisions are made

- Small, well-scoped changes are merged via PR with review.
- Policy and licence decisions are documented in this file.
- The public-tree guard must pass before merge; CI must pass on both ubuntu and windows.

## Transparency

- Every commit includes a `Co-authored-by:` trailer for co-authors when multiple people/agents contributed.
- AI-assisted work is labelled in PR/issue bodies with `🤖 Agent:`.
