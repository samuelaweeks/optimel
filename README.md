# Optimel

Optimel is a Mac image optimizer for designers, photographers and illustrators. It is a fork of [ImageOptim](https://github.com/ImageOptim/ImageOptim) by Kornel Lesiński and contributors.

It's a GUI for these tools: [OxiPNG](https://github.com/shssoichiro/oxipng) (including its Zopfli mode), AdvPNG, PNGCrush, [pngquant](https://pngquant.org), [JPEGOptim](https://github.com/tjko/jpegoptim), Jpegtran, [Jpegli](https://github.com/google/jpegli), [Gifsicle](https://www.lcdf.org/gifsicle/), [SVGO](https://github.com/svg/svgo), [libwebp](https://chromium.googlesource.com/webm/libwebp), [libavif](https://github.com/AOMediaCodec/libavif) and [libjxl](https://github.com/libjxl/libjxl). Every bundled tool is open source and built as a universal binary (arm64 + x86_64).

See [PLAN.md](PLAN.md) for the roadmap.

## Building

Requires:

* macOS 14 or later, Xcode 27
* [Rust](https://rust-lang.org/) via [rustup](https://www.rustup.rs/), with both Mac targets:
  `rustup target add aarch64-apple-darwin x86_64-apple-darwin`
* [CMake](https://cmake.org/), [Ninja](https://ninja-build.org/) and [NASM](https://nasm.us/) (for the Intel build of AVIF's libaom): `brew install cmake ninja nasm`
* Node.js, for the bundled SVGO

```sh
git clone https://github.com/samuelaweeks/optimel.git
cd optimel
git submodule update --init
scripts/build.sh
```

The app is built to `DerivedData/Build/Products/Release/Optimel.app`.

Don't clone recursively. libjxl's own submodules include a large test-data repository, and `libjxl/Makefile` initialises only the ones it needs. `scripts/build.sh` fetches the other nested submodules and downloads the vendored sources before it builds. Building everything at once in Xcode can fail the first time because the downloads race the compile, so if you build in Xcode, run `scripts/build.sh` once first.

`scripts/build.sh` signs with the `82RHDZC5H3` team by default. Override this with `DEVELOPMENT_TEAM=… scripts/build.sh`.

## Tests

```sh
tests/codec-corpus.sh
```

This runs each bundled codec against real sample files and checks that the output still decodes, that dimensions and animation frames are kept, and that corrupt input is rejected.

## Website

`website/` is deployed to [optimel.netlify.app](https://optimel.netlify.app) on every push to `main`. It also serves the Sparkle update feed, `appcast.xml`.

## Licence

GNU General Public License version 2 or later, like ImageOptim.
