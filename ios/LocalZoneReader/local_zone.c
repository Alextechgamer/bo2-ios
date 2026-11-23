/* SPDX-License-Identifier: GPL-3.0-only. See NOTICE.md for chunk provenance. */
#include "local_zone.h"
#include "chunk.h"
#include <stdlib.h>
#include <string.h>

struct buffers {
    struct chunk_state state;
    uint8_t frame[4 + T6_CHUNK_CAP];
    uint8_t decoded[T6_CHUNK_CAP];
    uint8_t clear[T6_CHUNK_CAP];
};

static uint32_t read_le32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static int decode_frames(FILE *source, FILE *temporary, size_t budget,
                         struct buffers *b, struct local_zone_stats *stats) {
    size_t offset = 12;
    uint8_t size_field[4] = {0};
    for (;;) {
        size_t remaining = 0x80000 - offset;
        if (remaining < 4) {
            if (fread(b->frame, 1, remaining, source) != remaining) return CHUNK_TRUNCATED;
            offset = 0;
        }
        if (fread(b->frame, 1, 4, source) != 4) return CHUNK_TRUNCATED;
        uint32_t size = read_le32(b->frame);
        if (!size) break;
        if (size > T6_CHUNK_CAP) return CHUNK_SIZE;
        if (fread(b->frame + 4, 1, size, source) != size) return CHUNK_TRUNCATED;
        struct chunk_result result;
        int status = chunk_decode(&b->state, b->frame, 4 + size, b->decoded,
                                  sizeof b->decoded, &result, b->clear, sizeof b->clear);
        if (status != CHUNK_OK) return status;
        if (!result.produced || result.produced > budget - stats->decoded_bytes)
            return CHUNK_CAPACITY;
        if (stats->decoded_bytes < sizeof size_field) {
            size_t needed = sizeof size_field - stats->decoded_bytes;
            size_t count = result.produced < needed ? result.produced : needed;
            memcpy(size_field + stats->decoded_bytes, b->decoded, count);
        }
        if (fwrite(b->decoded, 1, result.produced, temporary) != result.produced)
            return CHUNK_STATE;
        stats->decoded_bytes += result.produced;
        ++stats->chunks;
        offset = (offset + 4 + size) % 0x80000;
    }
    int byte;
    while ((byte = fgetc(source)) == 0) {}
    if (byte != EOF || ferror(source) || !stats->chunks) return CHUNK_SIZE;
    /* The T6 PC XFile sizes and eight block lengths occupy the first 40 bytes. */
    if (stats->decoded_bytes < 40 || stats->decoded_bytes - 40 != read_le32(size_field))
        return CHUNK_TRUNCATED;
    return fflush(temporary) == 0 ? CHUNK_OK : CHUNK_STATE;
}

int local_zone_decode(FILE *source, const char *zone, FILE *temporary,
                      size_t budget, struct local_zone_stats *stats) {
    if (!source || !zone || !temporary || !stats) return CHUNK_STATE;
    *stats = (struct local_zone_stats){0};
    uint8_t header[12];
    if (fread(header, 1, sizeof header, source) != sizeof header) return CHUNK_TRUNCATED;
    if (memcmp(header, "TAffu100", 8) || read_le32(header + 8) != 147) return CHUNK_SIZE;
    struct buffers *b = malloc(sizeof *b);
    if (!b) return CHUNK_CAPACITY;
    struct local_zone_stats result = {0};
    int status = chunk_init(&b->state, zone, strlen(zone));
    if (status == CHUNK_OK) status = decode_frames(source, temporary, budget, b, &result);
    free(b);
    if (status == CHUNK_OK) *stats = result;
    return status;
}
