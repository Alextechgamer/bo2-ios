/* SPDX-License-Identifier: GPL-3.0-only
 * Bounded T6 PC streaming chunk adaptation; provenance in NOTICE.md. */
#ifndef BO2_CHUNK_H
#define BO2_CHUNK_H
#include <stdint.h>
#include <stddef.h>
#define T6_CHUNK_CAP 32768u
#define T6_HASH_BYTES 16000u
enum chunk_status { CHUNK_OK=0, CHUNK_TRUNCATED=2, CHUNK_SIZE=3, CHUNK_INFLATE=4, CHUNK_CAPACITY=5, CHUNK_STATE=6 };
struct chunk_state { uint8_t hashes[T6_HASH_BYTES]; unsigned indices[4]; unsigned next_stream; };
struct chunk_result { size_t consumed, produced, compressed_consumed; int z_status; };
int chunk_init(struct chunk_state *state, const char *zone, size_t zone_len);
int chunk_decode(struct chunk_state *state, const uint8_t *frame, size_t frame_len,
                       uint8_t *out, size_t capacity, struct chunk_result *result,
                       uint8_t *decrypted, size_t decrypted_capacity);
#endif
