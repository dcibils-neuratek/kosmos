/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * LE Secure Connections pairing, as the initiator. `smp.h` says what; the
 * section numbers are the Core specification's, Volume 3 Part H.
 */

#include "smp.h"

#include <string.h>

#include "smp_crypto.h"

/* A value turned between the PDU's order, least significant byte first,
 * and the specification's. */
static void turn(uint8_t *to, const uint8_t *from, unsigned n)
{
    unsigned i;

    for (i = 0; i < n; i++) {
        to[i] = from[n - 1u - i];
    }
}

static unsigned failed(struct smp *s, uint8_t reason, uint8_t out[SMP_PDU_MAX],
                       unsigned *said)
{
    s->state = SMP_FAILED;
    s->reason = reason;
    *said |= SMP_SAID_FAILED;
    out[0] = SMP_PAIRING_FAILED;
    out[1] = reason;
    return 2;
}

/* A value of sixteen bytes in a PDU of `code`. */
static unsigned value16(uint8_t code, const uint8_t v[16], uint8_t out[SMP_PDU_MAX])
{
    out[0] = code;
    turn(out + 1, v, 16);
    return 17;
}

/* Z of f4 for this round (2.3.5.6.3): 0 for Just Works, and for Passkey
 * Entry 80h or 81h by the passkey's bit. */
static uint8_t z_now(const struct smp *s)
{
    return s->passkey_entry ? (uint8_t)(0x80u | (s->passkey >> s->round & 1u)) : 0;
}

/* Our nonce and, for Passkey Entry, our confirm of it. */
static unsigned confirm(struct smp *s, struct drbg *rng, uint8_t out[SMP_PDU_MAX])
{
    uint8_t ca[16];

    drbg_generate(rng, s->na, 16);
    smp_f4(s->pk_a, s->pk_b, s->na, z_now(s), ca);
    s->state = SMP_CONFIRM;
    return value16(SMP_PAIRING_CONFIRM, ca, out);
}

/* IOcap of f6: AuthReq, OOB data flag, IO capability (2.2.8). */
static void iocap(const uint8_t features[7], uint8_t io[3])
{
    io[0] = features[3];
    io[1] = features[2];
    io[2] = features[1];
}

/* ra and rb of f6: the passkey for Passkey Entry, nought otherwise. */
static void r_value(const struct smp *s, uint8_t r[16])
{
    uint32_t p = s->passkey_entry ? s->passkey : 0;

    memset(r, 0, 16);
    r[12] = (uint8_t)(p >> 24);
    r[13] = (uint8_t)(p >> 16);
    r[14] = (uint8_t)(p >> 8);
    r[15] = (uint8_t)p;
}

/* Stage 2 (2.3.5.6.5): the MacKey and LTK, and our DHKey check. */
static unsigned check(struct smp *s, uint8_t out[SMP_PDU_MAX])
{
    uint8_t r[16], io[3], ea[16];

    smp_f5(s->dhkey, s->na, s->nb, s->a, s->b, s->mackey, s->ltk);
    r_value(s, r);
    iocap(s->preq, io);
    smp_f6(s->mackey, s->na, s->nb, r, io, s->a, s->b, ea);
    s->state = SMP_CHECK;
    return value16(SMP_DHKEY_CHECK, ea, out);
}

unsigned smp_begin(struct smp *s, struct drbg *rng, const uint8_t a[7],
                   const uint8_t b[7], uint8_t out[SMP_PDU_MAX])
{
    memset(s, 0, sizeof *s);
    memcpy(s->a, a, 7);
    memcpy(s->b, b, 7);
    drbg_generate(rng, s->priv, 32);
    smp_public_key(s->priv, s->pk_a);

    s->preq[0] = SMP_PAIRING_REQUEST;
    s->preq[1] = SMP_IO_DISPLAY_ONLY;
    s->preq[2] = 0;                         /* no OOB data */
    s->preq[3] = SMP_AUTH_BONDING | SMP_AUTH_MITM | SMP_AUTH_SC
               | SMP_AUTH_KEYPRESS;
    s->preq[4] = SMP_KEY_SIZE;
    s->preq[5] = 0;                         /* no keys distributed */
    s->preq[6] = 0;
    s->state = SMP_FEATURES;
    memcpy(out, s->preq, 7);
    return 7;
}

static unsigned response(struct smp *s, struct drbg *rng, const uint8_t *p,
                         uint8_t out[SMP_PDU_MAX], unsigned *said)
{
    uint8_t io = p[1];

    memcpy(s->pres, p, 7);
    if ((p[3] & SMP_AUTH_SC) == 0) {
        return failed(s, SMP_FAIL_REQUIREMENTS, out, said);
    }
    if (p[4] != SMP_KEY_SIZE) {
        return failed(s, SMP_FAIL_KEY_SIZE, out, said);
    }

    s->passkey_entry = io == SMP_IO_KEYBOARD_ONLY || io == SMP_IO_KEYBOARD_DISPLAY;
    s->keypress = (p[3] & SMP_AUTH_KEYPRESS) != 0;
    if (s->passkey_entry) {
        uint8_t r[4];

        drbg_generate(rng, r, 4);
        s->passkey = ((uint32_t)r[0] << 24 | (uint32_t)r[1] << 16
                      | (uint32_t)r[2] << 8 | r[3]) % 1000000u;
        *said |= SMP_SAID_PASSKEY;
    }

    out[0] = SMP_PUBLIC_KEY;
    turn(out + 1, s->pk_a, 32);
    turn(out + 33, s->pk_a + 32, 32);
    s->state = SMP_KEYS;
    return 65;
}

static unsigned public_key(struct smp *s, struct drbg *rng, const uint8_t *p,
                           uint8_t out[SMP_PDU_MAX], unsigned *said)
{
    turn(s->pk_b, p + 1, 32);
    turn(s->pk_b + 32, p + 33, 32);

    /* Our own key sent back is a reflection, never a device's. */
    if (memcmp(s->pk_a, s->pk_b, 64) == 0) {
        return failed(s, SMP_FAIL_UNSPECIFIED, out, said);
    }
    if (!smp_dhkey(s->priv, s->pk_b, s->dhkey)) {
        return failed(s, SMP_FAIL_DHKEY, out, said);
    }
    if (s->passkey_entry) {
        return confirm(s, rng, out);
    }
    s->state = SMP_CONFIRM;                 /* Just Works: the device's first */
    return 0;
}

static unsigned random_value(struct smp *s, struct drbg *rng, const uint8_t *p,
                             uint8_t out[SMP_PDU_MAX], unsigned *said)
{
    uint8_t cb[16];

    turn(s->nb, p + 1, 16);
    smp_f4(s->pk_b, s->pk_a, s->nb, z_now(s), cb);
    if (memcmp(cb, s->cb, 16) != 0) {
        return failed(s, s->passkey_entry ? SMP_FAIL_PASSKEY : SMP_FAIL_CONFIRM,
                      out, said);
    }
    if (s->passkey_entry && ++s->round < SMP_ROUNDS) {
        return confirm(s, rng, out);
    }
    return check(s, out);
}

static unsigned dhkey_check(struct smp *s, const uint8_t *p,
                            uint8_t out[SMP_PDU_MAX], unsigned *said)
{
    uint8_t r[16], io[3], eb[16], got[16];

    r_value(s, r);
    iocap(s->pres, io);
    smp_f6(s->mackey, s->nb, s->na, r, io, s->b, s->a, eb);
    turn(got, p + 1, 16);
    if (memcmp(eb, got, 16) != 0) {
        return failed(s, SMP_FAIL_DHKEY, out, said);
    }

    memset(s->priv, 0, sizeof s->priv);
    memset(s->dhkey, 0, sizeof s->dhkey);
    memset(s->mackey, 0, sizeof s->mackey);
    s->state = SMP_DONE;
    *said |= SMP_SAID_DONE;
    return 0;
}

unsigned smp_take(struct smp *s, struct drbg *rng, const uint8_t *pdu,
                  unsigned length, uint8_t out[SMP_PDU_MAX], unsigned *said)
{
    *said = 0;
    if (length == 0 || s->state == SMP_IDLE || s->state == SMP_DONE
        || s->state == SMP_FAILED) {
        return 0;
    }

    switch (pdu[0]) {
    case SMP_PAIRING_FAILED:
        s->state = SMP_FAILED;
        s->reason = length >= 2u ? pdu[1] : SMP_FAIL_UNSPECIFIED;
        *said |= SMP_SAID_FAILED;
        return 0;

    case SMP_KEYPRESS:
        if (length == 2u && s->passkey_entry) {
            s->typed = pdu[1] == SMP_KEY_ENTERED ? (uint8_t)(s->typed + 1u)
                     : pdu[1] == SMP_KEY_ERASED && s->typed > 0 ? (uint8_t)(s->typed - 1u)
                     : pdu[1] == SMP_KEY_CLEARED ? 0 : s->typed;
            *said |= SMP_SAID_KEYPRESS;
        }
        return 0;

    case SMP_PAIRING_RESPONSE:
        if (s->state == SMP_FEATURES && length == 7u) {
            return response(s, rng, pdu, out, said);
        }
        break;

    case SMP_PUBLIC_KEY:
        if (s->state == SMP_KEYS && length == 65u) {
            return public_key(s, rng, pdu, out, said);
        }
        break;

    case SMP_PAIRING_CONFIRM:
        if (s->state == SMP_CONFIRM && length == 17u) {
            turn(s->cb, pdu + 1, 16);
            if (!s->passkey_entry) {
                drbg_generate(rng, s->na, 16);
            }
            s->state = SMP_RANDOM;
            return value16(SMP_PAIRING_RANDOM, s->na, out);
        }
        break;

    case SMP_PAIRING_RANDOM:
        if (s->state == SMP_RANDOM && length == 17u) {
            return random_value(s, rng, pdu, out, said);
        }
        break;

    case SMP_DHKEY_CHECK:
        if (s->state == SMP_CHECK && length == 17u) {
            return dhkey_check(s, pdu, out, said);
        }
        break;

    default:
        break;
    }

    return failed(s, SMP_FAIL_UNSPECIFIED, out, said);
}
