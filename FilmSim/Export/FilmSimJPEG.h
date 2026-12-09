#ifndef FILMSIM_JPEG_H
#define FILMSIM_JPEG_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct fs_jpeg_encoder fs_jpeg_encoder;

/* The caller owns fd throughout. Only baseline single-scan RGB JPEG is
 * supported. No call retains input row/ICC pointers after it returns.
 * Errors are returned, never longjmp'ed across this C boundary. */
fs_jpeg_encoder *fs_jpeg_create(int fd, uint32_t width, uint32_t height,
                                int quality, const uint8_t *icc, size_t icc_size,
                                char *error, size_t error_size);
int fs_jpeg_write_rgba(fs_jpeg_encoder *, const uint8_t *rgba, size_t row_bytes,
                       uint32_t rows, char *error, size_t error_size);
int fs_jpeg_finish(fs_jpeg_encoder *, char *error, size_t error_size);
void fs_jpeg_destroy(fs_jpeg_encoder *);

#ifdef __cplusplus
}
#endif
#endif
