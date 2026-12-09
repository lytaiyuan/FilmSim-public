/* FilmSim's narrow libjpeg boundary. setjmp/longjmp stays in these C calls;
 * no Swift closure, C++ destructor or borrowed Data lifetime can be unwound. */
#include "FilmSimJPEG.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <limits.h>
#include <setjmp.h>
#include <unistd.h>
#include "jpeglib.h"

enum { FS_JPEG_DESTINATION_BYTES = 65536, FS_JPEG_MAX_ROWS = 64 };

struct fs_jpeg_error {
    struct jpeg_error_mgr pub;
    jmp_buf jump;
    char message[JMSG_LENGTH_MAX];
};
struct fs_jpeg_encoder {
    struct jpeg_compress_struct jpeg;
    struct fs_jpeg_error error;
    struct jpeg_destination_mgr destination;
    JOCTET bytes[FS_JPEG_DESTINATION_BYTES];
    int fd;
    int failed;
    int finished;
};

static void copy_error(char *output, size_t size, const char *message) {
    if (output && size) snprintf(output, size, "%s", message ? message : "JPEG encoding failed");
}
static void encoder_error(j_common_ptr common) {
    struct fs_jpeg_error *error = (struct fs_jpeg_error *)common->err;
    (*common->err->format_message)(common, error->message);
    longjmp(error->jump, 1);
}
static void write_bytes(fs_jpeg_encoder *encoder, const JOCTET *bytes, size_t count) {
    size_t offset = 0;
    while (offset < count) {
        ssize_t wrote = write(encoder->fd, bytes + offset, count - offset);
        if (wrote < 0 && errno == EINTR) continue;
        if (wrote <= 0) {
            snprintf(encoder->error.message, sizeof encoder->error.message,
                     "JPEG file write failed: %s", strerror(wrote < 0 ? errno : EIO));
            longjmp(encoder->error.jump, 1);
        }
        offset += (size_t)wrote;
    }
}
static void destination_init(j_compress_ptr info) {
    fs_jpeg_encoder *encoder = (fs_jpeg_encoder *)info->client_data;
    encoder->destination.next_output_byte = encoder->bytes;
    encoder->destination.free_in_buffer = sizeof encoder->bytes;
}
static boolean destination_empty(j_compress_ptr info) {
    fs_jpeg_encoder *encoder = (fs_jpeg_encoder *)info->client_data;
    write_bytes(encoder, encoder->bytes, sizeof encoder->bytes);
    destination_init(info);
    return TRUE;  /* disk output never suspends */
}
static void destination_finish(j_compress_ptr info) {
    fs_jpeg_encoder *encoder = (fs_jpeg_encoder *)info->client_data;
    write_bytes(encoder, encoder->bytes, sizeof encoder->bytes - encoder->destination.free_in_buffer);
}
static void le16(uint8_t *p, uint16_t value) { p[0] = (uint8_t)value; p[1] = (uint8_t)(value >> 8); }
static void le32(uint8_t *p, uint32_t value) { for (unsigned i = 0; i < 4; ++i) p[i] = (uint8_t)(value >> (8*i)); }
static void exif_entry(uint8_t *p, uint16_t tag, uint16_t type, uint32_t count, uint32_t value) {
    le16(p, tag); le16(p+2, type); le32(p+4, count); le32(p+8, value);
}
static void write_metadata(fs_jpeg_encoder *encoder, const uint8_t *icc, size_t icc_size) {
    /* All geometry is already baked. Never retain an old orientation or an
     * embedded thumbnail describing the unedited source photograph. */
    uint8_t exif[76] = { 'E','x','i','f',0,0,'I','I',42,0,8,0,0,0 };
    uint8_t *tiff = exif + 6;
    le16(tiff+8, 4);
    exif_entry(tiff+10, 256, 4, 1, encoder->jpeg.image_width);
    exif_entry(tiff+22, 257, 4, 1, encoder->jpeg.image_height);
    exif_entry(tiff+34, 274, 3, 1, 1);
    exif_entry(tiff+46, 305, 2, 8, 62);
    memcpy(tiff+62, "FilmSim", 8);
    jpeg_write_marker(&encoder->jpeg, JPEG_APP0+1, exif, sizeof exif);
    jpeg_write_icc_profile(&encoder->jpeg, icc, (unsigned int)icc_size);
}

fs_jpeg_encoder *fs_jpeg_create(int fd, uint32_t width, uint32_t height,
                                int quality, const uint8_t *icc, size_t icc_size,
                                char *error, size_t error_size) {
    if (fd < 0 || !width || !height || width > JPEG_MAX_DIMENSION || height > JPEG_MAX_DIMENSION ||
        !icc || icc_size < 132 || icc_size > UINT_MAX) {
        copy_error(error, error_size, "Invalid JPEG dimensions, file or ICC profile");
        return NULL;
    }
    fs_jpeg_encoder *encoder = (fs_jpeg_encoder *)calloc(1, sizeof *encoder);
    if (!encoder) { copy_error(error, error_size, "Cannot allocate JPEG encoder"); return NULL; }
    encoder->fd = fd;
    encoder->jpeg.err = jpeg_std_error(&encoder->error.pub);
    encoder->error.pub.error_exit = encoder_error;
    if (setjmp(encoder->error.jump)) {
        copy_error(error, error_size, encoder->error.message);
        jpeg_destroy_compress(&encoder->jpeg);
        free(encoder);
        return NULL;
    }
    jpeg_create_compress(&encoder->jpeg);
    encoder->jpeg.client_data = encoder;
    encoder->destination.init_destination = destination_init;
    encoder->destination.empty_output_buffer = destination_empty;
    encoder->destination.term_destination = destination_finish;
    encoder->jpeg.dest = &encoder->destination;
    encoder->jpeg.image_width = width;
    encoder->jpeg.image_height = height;
    encoder->jpeg.input_components = 4;
    encoder->jpeg.in_color_space = JCS_EXT_RGBA;
    jpeg_set_defaults(&encoder->jpeg);
    jpeg_set_quality(&encoder->jpeg, quality < 1 ? 1 : (quality > 100 ? 100 : quality), TRUE);
    encoder->jpeg.dct_method = JDCT_ISLOW;
    encoder->jpeg.optimize_coding = FALSE;
    encoder->jpeg.arith_code = FALSE;
    encoder->jpeg.scan_info = NULL;
    encoder->jpeg.num_scans = 0;
    /* 4:4:4 retains coloured grain and edge-print detail. This does not
     * request a whole-image coefficient buffer: single sequential scan. */
    for (int c = 0; c < encoder->jpeg.num_components; ++c) {
        encoder->jpeg.comp_info[c].h_samp_factor = 1;
        encoder->jpeg.comp_info[c].v_samp_factor = 1;
    }
    jpeg_start_compress(&encoder->jpeg, TRUE);
    write_metadata(encoder, icc, icc_size);
    return encoder;
}

int fs_jpeg_write_rgba(fs_jpeg_encoder *encoder, const uint8_t *rgba, size_t row_bytes,
                       uint32_t rows, char *error, size_t error_size) {
    if (!encoder || encoder->failed || encoder->finished || !rgba || !rows || rows > FS_JPEG_MAX_ROWS ||
        row_bytes < (size_t)encoder->jpeg.image_width*4 || row_bytes > SIZE_MAX/rows ||
        rows > encoder->jpeg.image_height - encoder->jpeg.next_scanline) {
        copy_error(error, error_size, "Invalid JPEG input rows");
        return -1;
    }
    if (setjmp(encoder->error.jump)) {
        encoder->failed = 1;
        copy_error(error, error_size, encoder->error.message);
        return -1;
    }
    JSAMPROW pointers[FS_JPEG_MAX_ROWS];
    for (uint32_t row = 0; row < rows; ++row) pointers[row] = (JSAMPROW)(rgba + (size_t)row*row_bytes);
    JDIMENSION consumed = 0;
    while (consumed < rows) {
        JDIMENSION wrote = jpeg_write_scanlines(&encoder->jpeg, pointers+consumed, rows-consumed);
        if (!wrote) {
            encoder->failed = 1;
            copy_error(error, error_size, "JPEG encoder did not consume its input rows");
            return -1;
        }
        consumed += wrote;
    }
    return 0;
}

int fs_jpeg_finish(fs_jpeg_encoder *encoder, char *error, size_t error_size) {
    if (!encoder || encoder->failed || encoder->finished || encoder->jpeg.next_scanline != encoder->jpeg.image_height) {
        copy_error(error, error_size, "JPEG image has incomplete rows");
        return -1;
    }
    if (setjmp(encoder->error.jump)) {
        encoder->failed = 1;
        copy_error(error, error_size, encoder->error.message);
        return -1;
    }
    jpeg_finish_compress(&encoder->jpeg);
    encoder->finished = 1;
    return 0;
}
void fs_jpeg_destroy(fs_jpeg_encoder *encoder) {
    if (!encoder) return;
    if (!setjmp(encoder->error.jump)) jpeg_destroy_compress(&encoder->jpeg);
    free(encoder);
}
