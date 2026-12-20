/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef BO2_LOCAL_ZONE_H
#define BO2_LOCAL_ZONE_H

#include <stddef.h>
#include <stdio.h>

struct local_zone_stats {
    size_t chunks;
    size_t decoded_bytes;
};

/* Decode a local unsigned v147 zone into a caller-owned temporary stream.
 * Publish output only on success. The caller supplies its decoded-size budget. */
int local_zone_decode(FILE *source, const char *zone, FILE *temporary,
                      size_t budget, struct local_zone_stats *stats);

#endif
