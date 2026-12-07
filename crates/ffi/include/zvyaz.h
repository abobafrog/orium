#ifndef ZVYAZ_H
#define ZVYAZ_H
#include <stdint.h>
#include <stddef.h>
#include <sys/types.h>
#define ZVYAZ_ABI_BUFFER 65536
uint64_t zvyaz_open(const uint8_t *bytes, size_t len);
// Version 1 {version, config, terminals}; 0..4 named PTY slots.
uint64_t zvyaz_workspace_open(const uint8_t *bytes, size_t len);
int32_t zvyaz_send(uint64_t id, const uint8_t *bytes, size_t len);
ssize_t zvyaz_poll(uint64_t id, uint8_t *out, size_t capacity);
// OS path observation only: available is 0 or 1. Never changes routing policy.
int32_t zvyaz_network_changed(uint64_t id, int32_t available);
void zvyaz_close(uint64_t id);
ssize_t zvyaz_generate_identity(uint8_t *out, size_t capacity);
uint64_t zvyaz_pairing_open(const uint8_t *bytes, size_t len);
/* Pairing errors: -10 transport, -11 SSH identity, -12 approval, -13 delivery, -14 expiry; -2 other failure. */
ssize_t zvyaz_pairing_poll(uint64_t id, uint8_t *out, size_t capacity);
void zvyaz_pairing_close(uint64_t id);
#endif

