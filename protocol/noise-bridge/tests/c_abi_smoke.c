#include "muninn_noise.h"

#include <stdio.h>
#include <string.h>

#define CAP 65535
#define CHECK(condition) do { \
    if (!(condition)) { \
        fprintf(stderr, "C ABI check failed: %s\n", #condition); \
        return 1; \
    } \
} while (0)

int main(void) {
    uint8_t shared[64];
    CHECK(muninn_noise_generate_identity(shared, shared, sizeof(shared)) < 0);
    uint8_t mac_private[32], mac_public[32], phone_private[32], phone_public[32];
    CHECK(muninn_noise_generate_identity(mac_private, mac_public, sizeof(mac_private)) == 0);
    CHECK(muninn_noise_generate_identity(phone_private, phone_public, sizeof(phone_private)) == 0);

    static const uint8_t prologue[] = "muninn-pairing-v1";
    const size_t prologue_len = sizeof(prologue) - 1;
    MuninnNoiseSession *phone = muninn_noise_new(0, phone_private, sizeof(phone_private),
                                                  mac_public, sizeof(mac_public),
                                                  prologue, prologue_len);
    MuninnNoiseSession *mac = muninn_noise_new(1, mac_private, sizeof(mac_private),
                                                NULL, 0, prologue, prologue_len);
    CHECK(phone && mac);
    uint8_t overlap[CAP];
    CHECK(muninn_noise_write_handshake(phone, overlap, 1, overlap, sizeof(overlap)) < 0);

    /* The exact responder identity from the QR is a prerequisite; a different nearby Mac fails. */
    uint8_t wrong_private[32], wrong_public[32];
    CHECK(muninn_noise_generate_identity(wrong_private, wrong_public, sizeof(wrong_private)) == 0);
    MuninnNoiseSession *wrong_phone = muninn_noise_new(0, phone_private, sizeof(phone_private),
                                                        wrong_public, sizeof(wrong_public),
                                                        prologue, prologue_len);
    MuninnNoiseSession *wrong_mac = muninn_noise_new(1, mac_private, sizeof(mac_private),
                                                      NULL, 0, prologue, prologue_len);
    CHECK(wrong_phone && wrong_mac);
    uint8_t wrong_frame[CAP], wrong_payload[CAP];
    ptrdiff_t wrong_len = muninn_noise_write_handshake(wrong_phone, NULL, 0, wrong_frame, sizeof(wrong_frame));
    CHECK(wrong_len > 0);
    CHECK(muninn_noise_read_handshake(wrong_mac, wrong_frame, (size_t)wrong_len,
                                       wrong_payload, sizeof(wrong_payload)) < 0);
    muninn_noise_free(wrong_phone);
    muninn_noise_free(wrong_mac);

    uint8_t frame[CAP], payload[CAP], identity[32];
    ptrdiff_t frame_len, payload_len;

    frame_len = muninn_noise_write_handshake(phone, NULL, 0, frame, sizeof(frame));
    CHECK(frame_len > 0);
    CHECK(muninn_noise_read_handshake(mac, frame, (size_t)frame_len, payload, sizeof(payload)) == 0);

    frame_len = muninn_noise_write_handshake(mac, NULL, 0, frame, sizeof(frame));
    CHECK(frame_len > 0);
    CHECK(muninn_noise_read_handshake(phone, frame, (size_t)frame_len, payload, sizeof(payload)) == 0);

    static const uint8_t invitation[] = "single-use invitation";
    frame_len = muninn_noise_write_handshake(phone, invitation, sizeof(invitation) - 1,
                                              frame, sizeof(frame));
    CHECK(frame_len > 0);
    payload_len = muninn_noise_read_handshake(mac, frame, (size_t)frame_len, payload, sizeof(payload));
    CHECK(payload_len == (ptrdiff_t)(sizeof(invitation) - 1));
    CHECK(memcmp(payload, invitation, sizeof(invitation) - 1) == 0);

    CHECK(muninn_noise_finish(phone) == 0);
    CHECK(muninn_noise_finish(mac) == 0);
    CHECK(muninn_noise_remote_static(phone, identity, sizeof(identity)) == 32);
    CHECK(memcmp(identity, mac_public, sizeof(identity)) == 0);
    CHECK(muninn_noise_remote_static(mac, identity, sizeof(identity)) == 32);
    CHECK(memcmp(identity, phone_public, sizeof(identity)) == 0);

    /* Pairing approval is application policy and must itself travel inside Noise transport. */
    static const uint8_t pair_request[] = "PAIR_REQUEST";
    frame_len = muninn_noise_write_transport(phone, pair_request, sizeof(pair_request) - 1,
                                              frame, sizeof(frame));
    CHECK(frame_len > 0);
    payload_len = muninn_noise_read_transport(mac, frame, (size_t)frame_len, payload, sizeof(payload));
    CHECK(payload_len == (ptrdiff_t)(sizeof(pair_request) - 1));
    CHECK(memcmp(payload, pair_request, sizeof(pair_request) - 1) == 0);
    static const uint8_t approval[] = "PAIR_APPROVED";
    frame_len = muninn_noise_write_transport(mac, approval, sizeof(approval) - 1,
                                              frame, sizeof(frame));
    CHECK(frame_len > 0);
    payload_len = muninn_noise_read_transport(phone, frame, (size_t)frame_len, payload, sizeof(payload));
    CHECK(payload_len == (ptrdiff_t)(sizeof(approval) - 1));
    CHECK(memcmp(payload, approval, sizeof(approval) - 1) == 0);

    static const uint8_t sms[] = "SMS test payload";
    frame_len = muninn_noise_write_transport(phone, sms, sizeof(sms) - 1, frame, sizeof(frame));
    CHECK(frame_len > 0);
    payload_len = muninn_noise_read_transport(mac, frame, (size_t)frame_len, payload, sizeof(payload));
    CHECK(payload_len == (ptrdiff_t)(sizeof(sms) - 1));
    CHECK(memcmp(payload, sms, sizeof(sms) - 1) == 0);
    static const uint8_t legacy_plaintext[] = "SMS plaintext legacy record";
    CHECK(muninn_noise_read_transport(mac, legacy_plaintext, sizeof(legacy_plaintext) - 1,
                                       payload, sizeof(payload)) < 0);
    CHECK(muninn_noise_read_transport(mac, frame, (size_t)frame_len, payload, sizeof(payload)) < 0);

    muninn_noise_free(phone);
    muninn_noise_free(mac);
    return 0;
}
