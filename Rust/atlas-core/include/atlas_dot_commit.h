#pragma once
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Commit only dot-chat.ctvault in a prepared, owner-private directory.
// Pass borrowed filesystem bytes (absolute path, no NUL) and complete
// encrypted vault records. A zero expected_len requires an absent file.
// Serialize all Dot vault operations, including clears, on the same queue.
// 0 success, 1 bad input/envelope, 2 stale snapshot, 3 I/O, 4 verification.
// After success the caller still authenticates the record using CryptoKit.
int32_t atlas_dot_commit(const uint8_t *directory, size_t directory_len,
                         const uint8_t *expected, size_t expected_len,
                         const uint8_t *payload, size_t payload_len);

#ifdef __cplusplus
}
#endif
