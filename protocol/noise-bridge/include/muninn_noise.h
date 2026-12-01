#ifndef MUNINN_NOISE_H
#define MUNINN_NOISE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Buffer pointers must refer to valid memory for their lengths. An input and output range in one
 * call must not overlap; private/public key output ranges must not overlap. Calls on a session are
 * internally serialized. Do not free a session concurrently with another operation. */
typedef struct MuninnNoiseSession MuninnNoiseSession;

/* Return 0 on success, -1 on failure. Keys are raw 32-byte X25519 values. */
int32_t muninn_noise_generate_identity(uint8_t *private_out, uint8_t *public_out, size_t capacity);

/* role=0 initiator (remote_public must be the QR-pinned Mac key); role=1 responder
 * (remote_public must be NULL/zero length). Returns NULL on failure. */
MuninnNoiseSession *muninn_noise_new(uint8_t role,
                                     const uint8_t *local_private, size_t local_private_len,
                                     const uint8_t *remote_public, size_t remote_public_len,
                                     const uint8_t *prologue, size_t prologue_len);

/* Write/read one binary Noise handshake message. Return byte count or -1. */
ptrdiff_t muninn_noise_write_handshake(MuninnNoiseSession *session,
                                       const uint8_t *payload, size_t payload_len,
                                       uint8_t *output, size_t output_capacity);
ptrdiff_t muninn_noise_read_handshake(MuninnNoiseSession *session,
                                      const uint8_t *message, size_t message_len,
                                      uint8_t *payload_out, size_t payload_capacity);

/* Return 0 only when the XK handshake is finished and transport state was created. */
int32_t muninn_noise_finish(MuninnNoiseSession *session);

/* Copy the authenticated remote static identity after handshake completion. */
ptrdiff_t muninn_noise_remote_static(const MuninnNoiseSession *session,
                                    uint8_t *output, size_t output_capacity);

/* Encrypt/decrypt one Noise transport message. Return byte count or -1. */
ptrdiff_t muninn_noise_write_transport(MuninnNoiseSession *session,
                                       const uint8_t *plaintext, size_t plaintext_len,
                                       uint8_t *output, size_t output_capacity);
ptrdiff_t muninn_noise_read_transport(MuninnNoiseSession *session,
                                      const uint8_t *ciphertext, size_t ciphertext_len,
                                      uint8_t *plaintext_out, size_t plaintext_capacity);

/* Free exactly once after all handshake/transport use has stopped. */
void muninn_noise_free(MuninnNoiseSession *session);

#ifdef __cplusplus
}
#endif

#endif /* MUNINN_NOISE_H */
