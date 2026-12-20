# Source provenance

This bounded T6 PC chunk adapter is distributed under GPL-3.0-only; see COPYING.
Its format constants, PC Salsa20 key, stream/hash initialization and processing
order are adapted from Laupetin/OpenAssetTools, commit
`068d4cd9f513ff0509b757498712b2ec3dee9463` (GPLv3):

- src/ZoneLoading/Game/T6/ZoneLoaderFactoryT6.cpp
- src/ZoneLoading/Loading/Processor/ProcessorXChunks.cpp
- src/ZoneCommon/Game/T6/ZoneConstantsT6.h
- src/ZoneCommon/Zone/XChunk/AbstractSalsa20Processor.cpp and .h
- src/ZoneCommon/Zone/XChunk/XChunkProcessorSalsa20Decryption.cpp
- src/ZoneCommon/Zone/XChunk/XChunkProcessorInflate.cpp

The original repository and complete license are retained in
thirdparty/OpenAssetTools. No upstream tracked file is changed by this adapter.

Salsa20 is expressed here as indexed quarter rounds after inspecting OAT's
public-domain thirdparty/salsa20/salsa20.c, whose notice states:
"BASED ON salsa20-ref.c version 20051118 / original author: D. J. Bernstein /
Public domain." SHA-1 is separately expressed here as the standard 80-round
compression function. The desktop reference uses the OAT implementations,
not these Android implementations.

Android links the device's system libz via the Android NDK. It uses zlib raw
DEFLATE (-15) with Z_FULL_FLUSH, matching the inspected OAT path. The zlib
software is copyright Jean-loup Gailly and Mark Adler under the zlib license;
the upstream reference's pinned zlib source retains its complete notices.

This streaming extension maintains all four stream slots and the 16000-byte
hash table, reads signed official PC headers and physical chunk framing, and
exports the payload and final state. It stages chunk output/state until inflate
succeeds; upstream changes hash state before inflate, so malformed chunk handling
is deliberately transactional here. It rejects short nonempty length fields,
truncated padding/payload, incomplete or trailing compressed data, oversized
chunks, and nonzero suffix bytes. OAT accepts short length fields as EOF and does
not require all compressed input to be consumed. Zero suffix bytes are accounted
separately. No XBlocks are allocated; no asset objects or rendering are loaded.
Authentication is performed by the separate gamecode/full_auth verifier.
