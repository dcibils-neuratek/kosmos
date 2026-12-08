/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_BLUETOOTH_SMP_H
#define KOSMOS_DRIVERS_BLUETOOTH_SMP_H

/*
 * **LE Secure Connections pairing, as the initiator** (`bluetooth.md` B6):
 * the Security Manager Protocol on L2CAP channel 6, Core specification
 * Volume 3 Part H. Legacy pairing is refused, as Classic refuses a PIN.
 *
 * In order (2.3.5.6): Pairing Request and Response, each side's P-256
 * public key, then authentication stage 1 and the DHKey checks. This host
 * says **DisplayOnly** with MITM protection, so by Table 2.8 a device that
 * can type (KeyboardOnly, KeyboardDisplay) pairs by **Passkey Entry** - six
 * digits shown here and typed there, in twenty rounds of a bit each - and
 * every other device by **Just Works**. Numeric comparison never arises.
 * No keys are asked to be distributed: the LTK is f5's.
 *
 * Addresses are seven bytes, the type first (0 public, 1 random) and the
 * address most significant first, as f5 and f6 take them.
 *
 * Pure: handed one PDU, it writes at most one PDU back. `tools/test_btle.c`
 * pairs it with `btsim`'s LE device on the Mac.
 */

#include <stdbool.h>
#include <stdint.h>

#include "crypto.h"

#define SMP_CID                 0x0006u

/* Codes (3.3). */
#define SMP_PAIRING_REQUEST     0x01u
#define SMP_PAIRING_RESPONSE    0x02u
#define SMP_PAIRING_CONFIRM     0x03u
#define SMP_PAIRING_RANDOM      0x04u
#define SMP_PAIRING_FAILED      0x05u
#define SMP_SECURITY_REQUEST    0x0Bu
#define SMP_PUBLIC_KEY          0x0Cu
#define SMP_DHKEY_CHECK         0x0Du
#define SMP_KEYPRESS            0x0Eu

/* IO capabilities (3.5.1). */
#define SMP_IO_DISPLAY_ONLY     0x00u
#define SMP_IO_DISPLAY_YES_NO   0x01u
#define SMP_IO_KEYBOARD_ONLY    0x02u
#define SMP_IO_NO_INPUT_OUTPUT  0x03u
#define SMP_IO_KEYBOARD_DISPLAY 0x04u

/* AuthReq bits (3.5.1). */
#define SMP_AUTH_BONDING        0x01u
#define SMP_AUTH_MITM           0x04u
#define SMP_AUTH_SC             0x08u
#define SMP_AUTH_KEYPRESS       0x10u

/* Pairing Failed reasons (3.5.5). */
#define SMP_FAIL_PASSKEY        0x01u
#define SMP_FAIL_REQUIREMENTS   0x03u
#define SMP_FAIL_CONFIRM        0x04u
#define SMP_FAIL_KEY_SIZE       0x06u
#define SMP_FAIL_UNSPECIFIED    0x08u
#define SMP_FAIL_INVALID        0x0Au
#define SMP_FAIL_DHKEY          0x0Bu

/* Keypress notification types (3.5.8). */
#define SMP_KEY_ENTERED         1u
#define SMP_KEY_ERASED          2u
#define SMP_KEY_CLEARED         3u

#define SMP_PDU_MAX             65u     /* a public key: code, X, Y */
#define SMP_ROUNDS              20u     /* Passkey Entry's, a bit each */
#define SMP_KEY_SIZE            16u     /* the only key size taken */

enum smp_state {
    SMP_IDLE = 0,
    SMP_FEATURES,               /* our Pairing Request sent */
    SMP_KEYS,                   /* our public key sent */
    SMP_CONFIRM,                /* waiting for the device's confirm */
    SMP_RANDOM,                 /* our nonce sent */
    SMP_CHECK,                  /* our DHKey check sent */
    SMP_DONE,                   /* `ltk` made */
    SMP_FAILED,                 /* `reason` */
};

struct smp {
    uint8_t  state;             /* enum smp_state */
    bool     passkey_entry;     /* the method: Passkey Entry, or Just Works */
    bool     keypress;          /* both sides said they send keypresses */
    uint8_t  round;             /* Passkey Entry's, 0 to 19 */
    uint8_t  reason;            /* the failure, ours or the device's */
    uint8_t  typed;             /* digits typed on the device so far */
    uint32_t passkey;           /* 0 to 999999 */
    uint8_t  preq[7], pres[7];  /* the two feature exchanges, as sent */
    uint8_t  a[7], b[7];        /* initiator's and responder's addresses */
    uint8_t  priv[32];
    uint8_t  pk_a[64], pk_b[64];
    uint8_t  dhkey[32];
    uint8_t  na[16], nb[16], cb[16];
    uint8_t  mackey[16];
    uint8_t  ltk[16];
};

/* What a step did, beside the PDU it wrote. */
#define SMP_SAID_PASSKEY        0x01u   /* `passkey` to show */
#define SMP_SAID_KEYPRESS       0x02u   /* `typed` changed */
#define SMP_SAID_DONE           0x04u   /* `ltk` made */
#define SMP_SAID_FAILED         0x08u   /* `reason` */

/* Pairing begun: the Pairing Request into `out`, its length. */
unsigned smp_begin(struct smp *s, struct drbg *rng, const uint8_t a[7],
                   const uint8_t b[7], uint8_t out[SMP_PDU_MAX]);

/* One PDU from the device: the PDU to send back into `out`, its length or
 * 0, and what happened in `*said`. */
unsigned smp_take(struct smp *s, struct drbg *rng, const uint8_t *pdu,
                  unsigned length, uint8_t out[SMP_PDU_MAX], unsigned *said);

#endif
