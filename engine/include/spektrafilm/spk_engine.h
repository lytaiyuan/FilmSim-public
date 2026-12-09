/*  spk_engine.h -- the whole surface of the Spektrafilm render engine.
 *
 *  RFC-014 §2.1. A hand-written C ABI, not Swift's C++ interop, for three
 *  reasons that all still hold on Xcode 26.6 / Swift 6.3:
 *
 *    - It is ABI-stable. C++ name mangling, std:: layouts and Swift's
 *      interop rules all move between toolchains; this does not.
 *    - It is drivable from three languages. Swift links it, the C++ tests
 *      call it, and `ctypes` loads the *shipping* dylib -- which is what
 *      keeps the numba parity oracle pointed at the code that ships rather
 *      than at a copy of it (RFC-014 §3).
 *    - It forces the boundary to stay narrow. Direct interop makes it easy
 *      to leak a std::vector<Node> across the line and rebuild the transport
 *      problem in a new form.
 *
 *  Three rules hold everywhere below:
 *
 *  1. **Nothing throws.** Every entry point is noexcept. Failure is a
 *     negative `spk_status` plus a message from `spk_last_error`. A C++
 *     exception unwinding into Swift is undefined behaviour.
 *  2. **Ownership never crosses.** The caller owns the device, the input
 *     pixels and the strings it passes in. The engine owns everything it
 *     allocates and frees it in the matching `_release`/`_free`. No buffer
 *     is freed by the side that did not allocate it.
 *  3. **Parameters are JSON.** They are small, the schema already exists
 *     (`service/schema.py`), and a struct-per-parameter surface would break
 *     every time a slider is added -- the thing contract §1 exists to
 *     prevent.
 */
#ifndef SPEKTRAFILM_SPK_ENGINE_H
#define SPEKTRAFILM_SPK_ENGINE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* --- versions ---------------------------------------------------------
 * These are the same two numbers `service/capabilities` reports, and they
 * mean the same thing: the frontend refuses a transport it does not speak
 * and warns on a schema it does not speak (contract §2). Keeping the values
 * identical to the Python service is deliberate -- the wire did not change
 * when the engine did.
 */
#define SPK_TRANSPORT_VERSION 1
#define SPK_SCHEMA_VERSION    1

typedef int32_t spk_status;
enum {
    SPK_OK                 =  0,
    SPK_ERR_INVALID_ARG    = -1,   /* a null pointer, a bad tier, a bad enum   */
    SPK_ERR_USER           = -2,   /* the caller asked for something wrong     */
    SPK_ERR_RESOURCE       = -3,   /* out of memory, image too large           */
    SPK_ERR_UNSUPPORTED    = -4,   /* a configuration this build cannot render */
    SPK_ERR_GPU            = -5,   /* device, library or dispatch failed       */
    SPK_ERR_IO             = -6,   /* a resource file is missing or corrupt    */
    SPK_ERR_CANCELLED      = -7,
    SPK_ERR_INTERNAL       = -8    /* a bug here, not out there                */
};

typedef struct spk_engine  spk_engine;
typedef struct spk_session spk_session;

/* A caller-owned, tightly packed float32 image. `data` stays valid for the
 * duration of the call it is passed to; the engine copies what it keeps. */
typedef struct {
    const float* data;
    uint32_t     width;
    uint32_t     height;
    uint32_t     channels;   /* 3 or 4; a 4th channel is dropped at the door */
} spk_image;

/* Metal path only. The same image, already in GPU-visible memory: `buffer` is an
 * `id<MTLBuffer>` **on the engine's own device**, holding tightly packed
 * float32 pixels, top row first. Borrowed exactly as `spk_image.data` is --
 * valid for the duration of the call, not retained after it -- so the
 * caller may reuse or free it the moment the call returns.
 *
 * It exists so a caller that renders its frame into shared memory does not
 * pay a host copy the engine would immediately repeat: `spk_open` copies the
 * pixels into a Metal buffer before its first kernel, which at 45 MP is
 * 727 MB and ~235 ms. Refused, with a message, when the buffer belongs to
 * another device or is shorter than `width * height * channels * 4` bytes.
 * The first Vulkan backend refuses this entry point; use `spk_open` there. */
typedef struct {
    void*    buffer;
    uint32_t width;
    uint32_t height;
    uint32_t channels;   /* 3 or 4; a 4th channel is dropped at the door */
} spk_device_image;

/* One rendered tier.
 *
 * **This struct is the one exception to rule 2 above**, and it is worth
 * reading before using it. On macOS, `texture` is an `id<MTLTexture>` over
 * the rendered pixels, returned **+1: the caller owns it**. In Swift that means
 * `takeRetainedValue()` and ARC; in C it means `spk_result_free` when done.
 *
 * The exception exists because the caller caches these. The frontend keeps the
 * last eight frames' live textures resident so switching frames is instant, so
 * a texture whose pixels the engine reuses on the next render of the same tier
 * would silently become a different photograph. Each render therefore gets its
 * own buffer, and handing over the only reference is what ties that buffer's
 * lifetime to the caller's use of it rather than to the engine's next frame.
 * The Windows headless path makes a separate CPU copy for the same lifetime.
 *
 * On the Windows headless Vulkan path, `texture` is an opaque handle owning a
 * CPU copy of the RGBA16 pixels. It is not a drawable VkImage. Release it with
 * `spk_result_free`, even if the session and engine have already been freed.
 *
 * On iOS, `texture` is also an opaque owning handle, not an `MTLTexture`: iOS
 * Metal refuses a linear texture over the shared buffer that makes `rgba16` a
 * host pointer. The handle owns that shared buffer and `rgba16` points into
 * it; release it with `spk_result_free` **before** `spk_engine_destroy`, since
 * the release returns the buffer through the engine's pool. The macOS path is
 * unchanged (+1 `id<MTLTexture>`); a caller that draws the result keeps using
 * `texture`, a caller that only reads pixels uses `rgba16` and frees the
 * result.
 *
 * `rgba16` points into the result handle's own memory, so it is valid for
 * exactly as long as `texture` is retained. It is there for callers that want
 * the pixels rather than something to draw -- the parity harness reads it, and it is the
 * same rows `service._write_rgba16` used to put in a file.
 */
typedef struct {
    const uint16_t* rgba16;
    void*           texture;
    uint32_t        width;
    uint32_t        height;
    /* Row pitch of `rgba16`, in pixels, which is `width` rounded up to the
     * device's linear-texture alignment. It is reported rather than left for
     * the caller to re-derive: the alignment is queried from the device
     * (`minimumLinearTextureAlignmentForPixelFormat`), not a constant, and a
     * caller that assumed 256 bytes read past the end of the buffer. */
    uint32_t        row_stride_px;
    double          elapsed_ms;
    int32_t         reprint;              /* 1 if the negative was reused   */
    int32_t         negative_was_cached;
    char            progress_id[40];
} spk_result;

/* --- engine ----------------------------------------------------------- */

/* `resources_dir` holds the baked engine resources and backend shaders.
 * On macOS, `device` is the caller's `MTLDevice` (retained by the engine);
 * pass NULL to create one. The first Windows Vulkan backend currently accepts
 * only NULL and loads SPIR-V from `resources_dir/vulkan`. */
spk_engine* spk_engine_create(const char* resources_dir, void* device);
void        spk_engine_destroy(spk_engine* engine);

/* JSON, engine-owned, valid until the next call on this engine:
 *   capabilities  -> the `capabilities` reply, verbatim
 *   params_schema -> the `params_schema` reply, verbatim
 * Both exist so the frontend keeps asking the same two questions it asked
 * the Python service, and gets the same two answers.
 */
const char* spk_capabilities(spk_engine* engine);
const char* spk_params_schema(spk_engine* engine);

/* What this engine holds, in bytes. Engine-owned and valid until the next
 * call on this engine, exactly as the two above.
 *
 * RFC-020 §3.3. `pool` is the render buffer pool, and its total splits into
 * `live_bytes` (a node or an Image is holding it), `free_bytes` (reusable by
 * the next allocation right now) and `pending_bytes` (freed, but an encoded
 * command buffer still names it). `persistent` is everything allocated
 * outside the pool: a session's source and its cached negatives, the baked
 * tables, a render's rgba16 result.
 *
 * **`persistent.source_bytes`, `persistent.cached_negative_bytes` and
 * `persistent.file_backed_bytes` are a breakdown *of* `persistent.bytes`, not
 * additions to it**, and `persistent.sessions` is that breakdown per open
 * session. So the engine's whole holding is
 * `pool.total_bytes + persistent.bytes`, which is the top-level
 * `total_bytes`; registering a per-session entry and a pool entry means
 * splitting `persistent.sessions`, not adding it to the pool.
 *
 * `file_backed_bytes` is the part of the holding whose pages live in a file
 * rather than in the process's ledger (RFC-020 §4.7) -- the source and the
 * cached negatives. It is reported separately because a consumer weighing the
 * engine against a footprint should weigh it differently: measured, a 1.22 GB
 * plane costs 1,362 MB of `phys_footprint` as an ordinary buffer and 137 MB
 * this way.
 *
 * It does not include the caller's own memory -- the frame passed to
 * `spk_open_device`, or a Core Image decode -- which the caller accounts for
 * (RFC-019 `DecodeResidency`).
 *
 * Cheap enough for a UI timer: a sum over a few dozen handles under one lock,
 * with no Metal object walked or queried. Cannot fail.
 */
const char* spk_memory_report(spk_engine* engine);

/* Pay the fixed per-stock-pair setup before the user is looking (RFC-013 §3).
 * Idempotent. `out_json` receives the `warm_up` reply. */
spk_status spk_warm_up(spk_engine* engine, const char* film_stock,
                       const char* print_stock, char** out_json);

/* --- session ---------------------------------------------------------- */

/* Open one frame. `params_delta_json` may be NULL. `out_json` receives the
 * `open` reply (session id, meta, detected input, resolved params). */
spk_session* spk_open(spk_engine* engine, const spk_image* input,
                      const char* params_delta_json, char** out_json);

/* `spk_open` with the pixels already on the device (see `spk_device_image`).
 * Same reply, same session, same source: the two differ only in how the
 * frame reaches the GPU, and share every line after that. */
spk_session* spk_open_device(spk_engine* engine, const spk_device_image* input,
                             const char* params_delta_json, char** out_json);

/* `out_json` receives `{"invalidated": ..., "params": {...}}`. */
spk_status spk_set_params(spk_session* session, const char* params_delta_json,
                          char** out_json);
spk_status spk_get_params(spk_session* session, char** out_json);

/* `target` is "exposure", "filter_pack" or "both". */
spk_status spk_solve(spk_session* session, const char* target, char** out_json);

/* RFC-024's mask, as a picture: the delta in stops (positive raises the
 * print's highlights, negative lowers its shadows) at each cell of the
 * analysis grid, row-major, `grid_w` x `grid_h` in the frame's own aspect --
 * after the gain bound, exactly what the next print of `tier` would apply.
 * Needs the tier's negative (render the tier first). With the mask off it
 * returns SPK_OK, a NULL field and a 0 x 0 grid. The floats are
 * engine-owned and valid until the next call on this session. */
spk_status spk_contrast_mask_field(spk_session* session, const char* tier, const float** out_delta,
                                   uint32_t* out_grid_w, uint32_t* out_grid_h);

/* RFC-023's Scene Latitude: measure, suggest and solve -- never render.
 * `request_json` may be NULL or an object with any of `highlight_pull_back`,
 * `shadow_pull_back` (stops; 0 turns a side off; absent = the suggestion),
 * `rolloff`, `max_lift`, `norm` (absent = the session's), `margin`
 * (default 0.25), `shadow_percentile` (0.1 or 1) and `highlight_percentile`
 * (99.9 or 99) -- which robust extreme each side is fitted to. `out_json` receives the measured medium, the scene
 * statistic, the suggested pull-backs and the solved fit, whose
 * `params_delta` -- present only when the fit is valid -- is what a client
 * sends to `spk_set_params` to commit it (API-SPEC §12).
 * Windows supports this analysis, but currently refuses enabling the mapping;
 * see `backend.unsupported_features` in capabilities. */
spk_status spk_scene_latitude(spk_session* session, const char* request_json, char** out_json);

/* RFC-032: where the gates are on the film canvas the session's last render
 * laid out (API-SPEC §13). `out_json`: `{"valid": false}` with overscan off or
 * before a render; else `canvas_w`, `canvas_h`, `mm_per_px`, `vertical`,
 * `format`, `gate_mm`, `penumbra_mm` and `gates` -- one quad per gate (two for
 * a pair), eight numbers each: its corners normalised to the canvas, in the
 * film's order (s0,t0), (s1,t0), (s1,t1), (s0,t1). Normalised, so the same
 * quads hold at every tier. Never renders. */
spk_status spk_overscan_geometry(spk_session* session, char** out_json);

/* Tiers are the three API-SPEC §6 names: "live", "preview", "full". */
spk_status spk_reprint(spk_session* session, const char* tier, spk_result* out);
spk_status spk_render(spk_session* session, const char* tier, spk_result* out);

/* Incremental output for file writers. These run the same film/print pipeline
 * as the calls above, but never allocate a full-frame RGBA16 result. The final
 * float RGB plane is file-backed before conversion; spatial pipeline stages
 * may still need full-frame scratch. This is not an end-to-end memory cap.
 *
 * Spans cover [0, height) once, in increasing y0 order. Pixels are top-row-first
 * encoded RGBA uint16 (not float16), with opaque alpha and row_stride_px pixels
 * per row. Both the span and its pixels are borrowed until the callback returns.
 * Copy or consume them then; do not retain either pointer. The callback runs
 * synchronously with the session locked and MUST NOT re-enter this engine.
 * Returning nonzero stops delivery and returns SPK_ERR_CANCELLED. A writer must
 * discard any partially written file on error or cancellation.
 *
 * requested_rows == 0 selects 256; 1...1024 are accepted (clamped to height).
 * out_metadata has dimensions, stride, timing and cache flags, but its texture
 * and rgba16 are NULL. It owns no image and may be passed to spk_result_free.
 * File-backed storage is required: failure does not fall back to a full RAM
 * output. Callers still budget pipeline scratch and encoder memory separately.
 */
typedef struct {
    const uint16_t* rgba16;
    uint32_t width;
    uint32_t height;
    uint32_t y0;
    uint32_t rows;
    uint32_t row_stride_px;
} spk_row_span;

typedef int32_t (*spk_rows_callback)(void* context, const spk_row_span* span);

/* Node-level render progress. Called synchronously on the render thread at
 * node boundaries while the requested render runs, and never after it
 * returns. MUST NOT re-enter the engine (no spk_* call from inside).
 * `stage` points at engine-owned text and is valid only for the duration of
 * the call; `pct` is 100 * fired / total nodes for the current segment
 * (film or print), so a caller must map segments monotonically itself. */
typedef void (*spk_progress_callback)(void* context, const char* stage, double pct);

spk_status spk_render_rows(spk_session* session, const char* tier,
                            uint32_t requested_rows, spk_rows_callback callback,
                            void* context, spk_result* out_metadata);
spk_status spk_reprint_rows(spk_session* session, const char* tier,
                             uint32_t requested_rows, spk_rows_callback callback,
                             void* context, spk_result* out_metadata);

/* `spk_reprint_rows` plus synchronous node-level progress. `progress_callback`
 * may be NULL (then this is exactly `spk_reprint_rows`); `progress_context` is
 * passed through unchanged. */
spk_status spk_reprint_rows_progress(spk_session* session, const char* tier,
                                     uint32_t requested_rows, spk_rows_callback callback,
                                     void* context, spk_progress_callback progress_callback,
                                     void* progress_context, spk_result* out_metadata);

/* Rows-export slab height. 0 restores the default (128); a set value is
 * clamped to 64...1024 and to the rendered plane's height. Applies to the
 * next rows render on this session; metadata, pixels and admission are
 * unchanged. Smaller slabs trade speed for smaller spatial scratch. */
spk_status spk_set_export_slab_rows(spk_session* session, uint32_t rows);

/* --- the baked print+scan LUTs ----------------------------------------
 *
 * Three methods that used to live in Python and be refused here by name
 * (ARCHITECTURE §8.8). What they share is one asset: the eight print-preview
 * LUTs `scripts/bake_all_print_luts.py` baked and validated, now inside
 * `spektrafilm_constants.bin` with their metadata in `print_luts.json`.
 *
 * Neither method includes `scanning.glare`, and that is the design rather
 * than a gap: glare is a spatial, stochastic veiling field and cannot be
 * represented in a pointwise table. It costs mean abs 0.00085 -> 0.00177
 * against a production render (HANDOFF-PRINT-LUT §2). A finished print still
 * goes through `spk_reprint`, which has glare.
 */

/* Which print stocks have a shipped LUT, as the `print_luts.json` index
 * verbatim: an object keyed by stock, each with `paired_film`,
 * `declared_pairing`, `lut_size`, `output_color_space` and
 * `output_cctf_encoding`. Engine-owned; "{}" when none are bundled. */
const char* spk_print_lut_catalog(spk_engine* engine);

/* One stock's table, as tightly packed float32 in (S, S, S, 3) row-major
 * order -- the `.cube` writer's input, and the only thing on this surface
 * that is neither JSON nor a texture.
 *
 * Engine-owned and valid for the engine's lifetime: the table is loaded from
 * the blob on first use and cached, so the pointer stays good and must not be
 * freed. `*out_size` is S. */
spk_status spk_print_lut_table(spk_engine* engine, const char* print_stock,
                               const float** out_table, uint32_t* out_size);

/* Flip between print stocks by table lookup instead of by re-rendering the
 * print+scan chain: the session's cached negative for `tier`, through the
 * trilinear kernel. Measured at 45 MP, warm, against a reprint of the same
 * tier: 2.0 ms against 9 at live, 9.5 against 34 at preview, 47 against 167
 * at full.
 *
 * `out` is a texture exactly as `spk_reprint` leaves one, and is owned by the
 * caller the same way. `out_json` receives `apply_ms`, `tier`, `paired_film`,
 * `declared_pairing`, and a `warning` when the session's film is not the one
 * the LUT was baked against -- the table is coupled to the negative's dye
 * spectra as well as to the paper, so a mismatched film is an approximation
 * with unmeasured error (PRD §7.3). */
spk_status spk_preview_stock_lut(spk_session* session, const char* print_stock,
                                 const char* tier, spk_result* out, char** out_json);

/* **Not the product's Digital Intermediate** (that is
 * `spk_render_digital_intermediate`, RFC-028): the app retired the "DI package"
 * that used this on 2026-09-29. It stays as the engine's tap on the developed
 * negative, which `parity_lut.py`, RFC-022's solver and RFC-028's probe read.
 *
 * The full-tier negative normalised to [0, 1]
 * by the LUT's own per-channel density axes, so the `.cube` the caller writes
 * from `spk_print_lut_table` has domain 0..1 and needs no DOMAIN_MIN/MAX
 * support in whatever opens it.
 *
 * `print_stock` may be NULL, meaning the session's own. `out_json` carries
 * `print_stock`, `paired_film`, `declared_pairing` and the same mismatch
 * `warning`. Layer 2 does not apply to this image and must not be baked into
 * it: it is pre-print by definition. */
spk_status spk_export_di(spk_session* session, const char* print_stock,
                         spk_result* out, char** out_json);

/* RFC-028: the frame's **Digital Intermediate**, full tier, whatever paper the
 * session shows. The session's negative (cached when warm) is read in printing
 * density with the film base removed per wavelength, reversed on the film's
 * own neutral curve, and encoded as Kodak Cineon log in the session's working
 * primaries: code = (685 + 300 log10(L(1-b) + b)) / 1023, b = 10^((95-685)/300),
 * film base on code 95. `out` is a texture as `spk_reprint` leaves one. The
 * session's own pipeline and its cached prints are not touched. A slide film
 * has none: SPK_ERR_USER. `out_json` carries `encoding`, `primaries` and the
 * paper whose sensitivity defines the printing density. */
spk_status spk_render_digital_intermediate(spk_session* session, spk_result* out, char** out_json);

/* --- the output transform (RFC-018 §5.2) ------------------------------
 *
 * A session renders into the **working space** (`params.io.output_color_space`,
 * ProPhoto RGB by default). Leaving that space is the caller's job, one
 * conversion per destination, and this is the data it does it with: the
 * chromatically adapted linear matrix, the two transfer-function modes as
 * `shaders/nodes.metal` numbers them, and the CAM16-UCS setup for `dst_cs` --
 * the same one `Pipeline::build` bakes, from the same setup cache.
 *
 * It is a *fetch*, not a render. Nothing here touches pixels; the transform
 * itself runs in whatever kernel the caller has, and every number in it comes
 * from this engine's own colour data rather than from a second colour library
 * on the other side of the boundary.
 *
 * `gamut_compress_json` may be NULL, meaning the default a session gets
 * (`GamutCompressSpec::output_default()`: cam16ucs, lightness compression on,
 * the standard knee). An object overrides it:
 *
 *   {"algorithm": "cam16ucs" | "off",
 *    "knee": [threshold, limit, power],
 *    "lightness_compression_active": bool,
 *    "lightness_compression": [threshold, limit, power]}
 *
 * and the reply's `gamut_compress` block carries `lightness_compression_active`
 * back, because the kernel needs it: with the compression off, `k[15..17]` are
 * neutralised but a kernel that merely *read* them, without the gate, would not
 * be applying an identity.
 *
 * `algorithm: "off"` is legal and means the caller skips the compression step;
 * the JSON still carries the tables, because a caller that flips the setting
 * without a round trip should not have to come back for them.
 *
 * `out_json` is caller-freed with `spk_string_free`. `out_cmax` points into
 * the engine's own setup cache and is valid for the engine's lifetime; it is
 * not freed by the caller, exactly as `spk_print_lut_table`'s table is not.
 * `*out_cmax_count` is `rows * cols`.
 *
 * A `src_cs` or `dst_cs` this build does not know -- or knows without a
 * transfer function or a whitepoint -- fails with `SPK_ERR_USER` and a message
 * naming it. **It does not fall back**: falling back is how a picture ends up
 * in a space nobody asked for.
 */
spk_status spk_output_transform(spk_engine* engine,
                                const char* src_cs, const char* dst_cs,
                                const char* gamut_compress_json,
                                char** out_json,
                                const float** out_cmax, uint32_t* out_cmax_count);

/* Release a result's texture (and with it the pixels `rgba16` points at).
 * Do **not** call it after taking ownership of `texture` in a language with
 * its own reference counting -- Swift's `takeRetainedValue()` already did. */
void spk_result_free(spk_result* result);
void spk_session_release(spk_session* session);

/* --- cancellation ------------------------------------------------------
 * `spk_cancel` is safe to call from another thread while a render is in
 * flight; the render unwinds at the next node boundary and returns
 * SPK_ERR_CANCELLED.
 */
void spk_cancel(spk_session* session, const char* progress_id);
spk_status spk_progress(spk_session* session, const char* progress_id, char** out_json);

/* --- foreground admission and GPU submission records --------------------
 *
 * Apple requires an app to stop submitting GPU work once it is no longer in
 * the foreground. A submission after that point fails with
 * `kIOGPUCommandBufferCallbackErrorBackgroundExecutionNotPermitted` (or, in
 * the middle of a foreground stall, `...ImpactingInteractivity`), and the
 * message names the driver rather than the app's own decision. The gate
 * below lets the host close admission at the scene transition instead of
 * discovering it from a failed command buffer.
 *
 * `allowed == 0` makes the **next** submission refuse to commit: the encoded
 * batch is discarded, the call that would have waited on it reports a GPU
 * error whose message begins "GPU submission paused", and no command buffer
 * reaches the driver. Work already committed is not interrupted -- Metal
 * owns it, and the engine waits for it before `flush` returns, so a caller
 * that has regained control has no submission in flight. `allowed == 1`
 * (the default) restores submission.
 *
 * Safe from another thread, including while a render is running: the render
 * thread reads the flag at its next submit point. */
spk_status spk_set_gpu_submission_allowed(spk_engine* engine, int32_t allowed);

/* One committed (or refused) GPU submission, as the backend saw it.
 *
 * Times are the three a failure has to be placed between: `commit_*` is the
 * host clock the batch was submitted at, `wait_milliseconds` is how long the
 * render thread then blocked, and `gpu_*` are Metal's own start/end (raw
 * `CFTimeInterval` seconds, -1 when the driver did not report them). The
 * `commit_uptime_nanoseconds` clock is `CLOCK_UPTIME_RAW`, the same
 * monotonic timeline as Swift's `DispatchTime.uptimeNanoseconds`, so a host
 * timeline and these records can be joined without an offset.
 *
 * `status` is 0 for a completed submission, 1 for one the gate refused, and
 * 2 for a failed one. A failed Metal command buffer keeps the underlying
 * `NSError`'s domain, code and description: the driver's IOGPU callback
 * number is in the description, and the domain/code are what a diagnostics
 * record has to preserve. Strings point at storage that lives only for the
 * duration of the callback. */
typedef struct {
    const char* label;          /* first kernel in the batch, "" for none  */
    uint64_t    dispatch_threads;   /* sum of the batch's logical threads  */
    uint32_t    dispatch_count;     /* kernels encoded into this submission */
    uint64_t    commit_uptime_nanoseconds;
    double      wait_milliseconds;
    double      gpu_start_seconds;
    double      gpu_end_seconds;
    int32_t     status;
    const char* error_domain;
    int32_t     error_code;
    const char* error_message;
    int32_t     export_memory_mode; /* the banded low-memory export policy  */
} spk_gpu_submit;

/* Called synchronously on the render thread for every submission, at the
 * same point `flush` returns its result. MUST NOT re-enter the engine.
 * Registering again replaces the previous callback; NULL unregisters. */
typedef void (*spk_gpu_submit_callback)(void* context, const spk_gpu_submit* submit);
spk_status spk_set_gpu_submit_callback(spk_engine* engine, spk_gpu_submit_callback callback,
                                       void* context);

/* --- strings and errors ------------------------------------------------ */

/* Frees a `char*` an `out_json` produced. Never call it on the return of
 * `spk_capabilities` / `spk_params_schema` / `spk_last_error`, which the
 * engine owns. */
void spk_string_free(char* s);

/* The last failure on this engine, on this thread. Never NULL; "" when
 * nothing has failed. Valid until the next failed call on this thread. */
const char* spk_last_error(spk_engine* engine);

/* Build identity, for `capabilities.backend` and for a human reading a bug
 * report: version, git-ish build stamp, the Metal math mode the kernels were
 * compiled with, and whether the fast-math probe agreed with it. */
const char* spk_build_info(void);

#ifdef __cplusplus
}  /* extern "C" */
#endif
#endif /* SPEKTRAFILM_SPK_ENGINE_H */
