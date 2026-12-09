# libjpeg-turbo in FilmSim

Version: **3.2.1**, official source release (2026-10-27).

Source: https://github.com/libjpeg-turbo/libjpeg-turbo/releases/download/3.2.1/libjpeg-turbo-3.2.1.tar.gz

Tarball SHA-256: `c27ad72a68da151177929aa969ae773a2da5ac2af9ce946079314fdac8cece7f`

The upstream `src/` and `simd/` files are unmodified. The vendored subset also
keeps the upstream build description, release notes and licence texts. FilmSim
does not build the command-line tools, TurboJPEG, PNG or zlib components.
`filmsim-sources.json` lists the same libjpeg C sources as upstream CMake plus
its arithmetic modules; ARM64 adds upstream Neon sources, while x86_64 uses
the upstream scalar code with SIMD disabled. No assembler or CMake installation is needed.

`config/` contains explicitly generated Apple 64-bit configurations from the
upstream `.in` templates: libjpeg API 8, 8/12/16-bit API implementations,
arithmetic API support, ARM64 Neon enabled, scalar x86_64. The app's writer
uses only 8-bit baseline sequential encoding with Huffman optimization off.
`Tools/build-jpeg.sh` builds a static library for the selected SDK and archives;
no macOS binary is copied into an iOS target.

This software is based in part on the work of the Independent JPEG Group.
See `LICENSE.md`, `README.ijg` and the notices retained in individual sources
(IJG, BSD-style and zlib-style terms). Those notices must accompany distributed
copies and the app's open-source acknowledgement.
