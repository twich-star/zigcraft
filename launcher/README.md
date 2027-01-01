# zigcraft launcher

Mirror of the launcher layout from the Horizon repository, implemented in Zig.

The launcher is planned to install zigcraft builds, prepare resources from your own copy of Minecraft: Java Edition, and provide a desktop entry point. It is currently a placeholder: the `zigcraft-launcher` executable is built by the root `zig build` and prints usage.

## Build

The launcher is built by the root project:

```sh
zig build
# the launcher binary lands in zig-out/bin/zigcraft-launcher
```

## Usage

```sh
zigcraft-launcher help
```
