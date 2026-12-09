# Engine provenance

`engine/` holds FilmSim's C++ render engine and its resources. It is part of this
repository and is compiled into the app, so FilmSim can be opened, built and
shipped as a standalone project.

The engine is an independent C++/Metal implementation of the **spektrafilm**
model by Andrea Volpato (<https://github.com/andreavolpato/spektrafilm>,
GPL-3.0-or-later). The film simulation, the measured film and paper profiles and
the print+scan model are spektrafilm's; the C++/Metal implementation, the C ABI
and the product layer are FilmSim's. FilmSim is not affiliated with or endorsed
by spektrafilm's author.

## What is here

- `include/` — the public `spk_*` C ABI header.
- `src/` — the complete engine source tree (108 files). The iOS target
  compiles `core/*.cpp`, `gpu/metal_gpu.cpp`, `gpu/metal_impl.cpp` and
  `pipeline/*.cpp` except `windows_unported.cpp`; `shaders/*.metal` is
  compiled separately by `Tools/prepare-resources.sh`.
- `third_party/metal-cpp/` — Apple's C++ Metal bindings.
- `third_party/libjpeg-turbo/` — the pinned JPEG sources compiled by
  `Tools/build-jpeg.py`.
- `resources/` — baked constants, film and paper profiles, print LUTs and
  the sRGB ICC profile.
- `resources_product/` — the product's black-and-white profiles and their
  attribution notice.

## What is intentionally left behind

`build/`, `tests/`, `host/`, `tools/`, `CMakeLists.txt`,
`third_party/stb` and `third_party/volk` are not needed by the iOS build.
`src/desktop/`, `src/io/`, `src/gpu/vulkan_gpu.cpp` and
`src/pipeline/windows_unported.cpp` are present because the source tree is
copied whole, but they are not compiled by the iOS target.

`resources/spektrafilm.metallib` is the macOS engine library. It is kept only
for `Tools/check-full-export.py --platform mac`; the iOS build compiles its
own `SpektraResources/engine/spektrafilm.metallib` from `src/shaders/*.metal`
and never copies the macOS file into the app.

## Shared app data

| File | SHA-256 |
|---|---|
| `Resources/StockCatalog.json` | `06df0239df5f7a6af57a0eee3ea383999bf03fbc39be3746c401ae6940889db3` |
| `design/film-icons/manifest.json` | `b7bb42ca443f72a0d89a552aa3703e30b604ef0c362ef72ad5225ff5e837d75c` |
| `APP icon.icon/icon.json` | `7c5c14b5ff65a737305d0df64ad0cc7f078bb03aada5c52b2ebbe6259cb2ce1d` |
| `APP icon.icon/Assets/filmsim-canister.svg` | `0ee901e229998c4d919a3e5d41fcccfe22b0d44f9e7b06acf7acaef2bd8c8179` |

The app icon is the uncommitted FilmSim canister version from the design working
tree, not from a committed revision.

## Additions made for the iOS app

The iOS app extends the engine in the following ways. All of them are part of
`engine/` in this repository:

- `spk_reprint_rows_progress` and `spk_progress_callback` (additive, declared in
  `include/spektrafilm/spk_engine.h`) report node-level stage names and
  per-segment completion on the render thread. `spk_reprint_rows` forwards to
  the new entry point with a null callback.
- `Progress` gained `segment_total_nodes`/`segment_fired`/callback fields;
  `run_stages_export` computes an exact denominator for banded export stages
  (two Timer fires per slab), and `run_film`/`run_print` emit
  `filming.complete`/`printing.complete` so a segment ends at 100%.
- The app maps those segments monotonically (preprocess 0-0.05, filming
  0.05-0.65, printing 0.65-1.0) and shows a Chinese sub-stage label.
- `spk_set_export_slab_rows` (additive C ABI) lets the app choose the banded
  export slab. The app uses 512 rows on export; measured 48 MP iPhone 12
  142→85 s and 102 MP iPhone 18 Pro Max 64→43 s with no peak increase. The
  default stays 128 when the app does not call it.
- Grain banding: in export memory mode `spk_grain_layers`, `spk_grain_simple`
  and `spk_grain_layer_one` are submitted as contiguous 512-row bands instead
  of one full-frame dispatch. The stochastic draw is keyed on the global pixel
  index, so the picture is unchanged (verified byte-identical with a fixed
  seed). Measured on an iPhone 12 A14 at 48 MP: the single grain submission
  fell from 822 ms to 91.5 ms; the macOS engine library in
  `resources/spektrafilm.metallib` was regenerated from `src/shaders` for the
  `--platform mac` harness.
- `SPEKTRAFILM_FIXED_SEEDS` (test seam) pins the grain and print-glare seeds so
  two builds can be compared pixel for pixel. Unset, the product's stochastic
  seeds are unchanged.
- `spk_set_gpu_submission_allowed` (additive C ABI) closes GPU submission at
  the commit point: Metal discards the encoded-but-uncommitted batch and reports
  a "GPU submission paused" error instead of letting the driver answer
  `BackgroundExecutionNotPermitted`. Work already committed is unaffected; the
  engine already waits for it before `flush` returns. `spk_set_gpu_submit_callback`
  reports one record per committed or refused submission (first kernel label,
  dispatch count and threads, host commit time on the `CLOCK_UPTIME_RAW`
  timeline, wait time, Metal GPU start/end, and the `NSError` domain, code and
  description on failure). The observer is installed once at engine creation;
  registering or clearing the app's callback costs two atomics and never
  touches the backend mid-render. Neither entry point changes pixels, profiles
  or any existing call's result.

- `film_exposure_ev` (additive wire field, `camera.film_exposure_ev`; float,
  SHOOT layer, default 0.0, range -16…16) is the explicit pre-film exposure in
  stops the app states for every develop. The auto-exposure node applies
  `meter EV + film_exposure_ev` with auto exposure on and `film_exposure_ev`
  alone with it off; `0.0` with auto exposure off is the identity, so a request
  that does not name the field renders exactly as before. `spk_progress.
  auto_exposure_ev` still reports the total EV the node applied; `spk_solve`
  keeps reporting only the meter's seven EVs, and the field is deliberately not
  in `kMeterKeyFields` because it cannot move the meter. Scene Latitude's scene
  sample uses the same total and its medium probe stays on the metered axis,
  so the mapping axis remains the film's placement. The desktop service's
  `service/schema.py` carries the same row next to
  `exposure_compensation_ev`.
