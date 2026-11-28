/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The WireGuard Kit (`docs/vpn.md` V2; `user/include/wireguard.h` says
 * what it is and is not). Written from the WireGuard paper, section 5, and
 * held in `tools/test_wireguard.c` to `wireguard-go`, the protocol's own
 * user-space implementation, over a real socket on the Mac.
 *
 * Every number on the wire is little-endian but the timestamp, which is
 * TAI64N and therefore big-endian. Every comparison of a secret is in
 * constant time. A datagram that fails a check is dropped and counted -
 * WireGuard answers nothing to what it cannot authenticate, which is what
 * makes a server invisible to anybody without its key.
 */

#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "bytes.h"
#include "crypto.h"
#include "wireguard.h"

/* The paper's constants, section 5.4. */
static const char CONSTRUCTION[] = "Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s";
static const char IDENTIFIER[]   = "WireGuard v1 zx2c4 Jason@zx2c4.com";
static const char LABEL_MAC1[]   = "mac1----";
static const char LABEL_COOKIE[] = "cookie--";

/* And its timers, section 6, in milliseconds. */
#define REKEY_AFTER_MESSAGES  (1ull << 60)
#define REJECT_AFTER_MESSAGES (~0ull - (1ull << 13))
#define REKEY_AFTER_TIME      120000u
#define REJECT_AFTER_TIME     180000u
#define REKEY_ATTEMPT_TIME     90000u
#define REKEY_TIMEOUT           5000u
#define KEEPALIVE_TIMEOUT      10000u
#define COOKIE_LIFETIME       120000u
#define INITIATION_GAP            20u   /* 50 a second at most */

/* The messages' sizes and where their MACs are. */
#define INITIATION_BYTES 148
#define RESPONSE_BYTES    92
#define COOKIE_BYTES      64
#define DATA_HEADER       16
#define TAG               16

enum { HS_NONE, HS_INITIATION_SENT };

/* ---- the primitives as Noise names them ---- */

static void hash2(uint8_t out[32], const void *a, size_t a_bytes,
                  const void *b, size_t b_bytes)
{
    struct blake2s s;

    blake2s_init(&s, 32, NULL, 0);
    blake2s_update(&s, a, a_bytes);
    blake2s_update(&s, b, b_bytes);
    blake2s_final(&s, out);
}

/* H = HASH(H || data) */
static void mix_hash(uint8_t h[32], const void *data, size_t bytes)
{
    hash2(h, h, 32, data, bytes);
}

/* KDF1, KDF2, KDF3: HKDF over HMAC-BLAKE2s with the chaining key as salt.
 * The first output is the new chaining key. */
static void kdf(uint8_t chain[32], const void *input, size_t bytes,
                uint8_t *second, uint8_t *third)
{
    uint8_t out[96];
    size_t n = third ? 96 : second ? 64 : 32;

    hkdf_blake2s(chain, 32, input, bytes, NULL, 0, out, n);
    memcpy(chain, out, 32);
    if (second) memcpy(second, out + 32, 32);
    if (third) memcpy(third, out + 64, 32);
    memset(out, 0, sizeof(out));
}

/* MAC: keyed BLAKE2s, 16 bytes. */
static void mac(uint8_t out[16], const uint8_t *key, size_t key_bytes,
                const void *data, size_t bytes)
{
    blake2s(out, 16, key, key_bytes, data, bytes);
}

static void counter_nonce(uint8_t nonce[12], uint64_t counter)
{
    memset(nonce, 0, 4);
    put_le64(nonce + 4, counter);
}

static int equal(const uint8_t *a, const uint8_t *b, size_t bytes)
{
    uint8_t d = 0;
    size_t i;

    for (i = 0; i < bytes; i++) {
        d |= (uint8_t)(a[i] ^ b[i]);
    }

    return d == 0;
}

static int all_zero(const uint8_t *a, size_t bytes)
{
    uint8_t d = 0;
    size_t i;

    for (i = 0; i < bytes; i++) {
        d |= a[i];
    }

    return d == 0;
}

/* DH, refusing the result a small-order point gives. */
static int dh(uint8_t out[32], const uint8_t priv[32], const uint8_t pub[32])
{
    x25519(out, priv, pub);
    return all_zero(out, 32) ? -1 : 0;
}

/* The chaining key and hash every handshake starts from. */
static void initial(uint8_t chain[32], uint8_t h[32], const uint8_t responder[32])
{
    blake2s(chain, 32, NULL, 0, CONSTRUCTION, sizeof(CONSTRUCTION) - 1);
    hash2(h, chain, 32, IDENTIFIER, sizeof(IDENTIFIER) - 1);
    mix_hash(h, responder, 32);
}

/*
 * TAI64N: seconds since 1970 plus 2^62 and ten, then nanoseconds - with
 * the low 24 bits of the nanoseconds cleared, as `wireguard-go` does, so
 * the timestamp does not tell an observer this machine's clock to the
 * microsecond.
 */
static void tai64n(uint8_t out[12], uint64_t unix_ns)
{
    uint64_t secs = 0x400000000000000aull + unix_ns / 1000000000ull;
    uint32_t nano = (uint32_t)(unix_ns % 1000000000ull) & ~0xffffffu;
    int i;

    for (i = 0; i < 8; i++) {
        out[i] = (uint8_t)(secs >> (56 - 8 * i));
    }

    put_be32(out + 8, nano);
}

static uint32_t random32(struct wg *wg)
{
    uint8_t b[4];

    wg->io.random(wg->io.ctx, b, 4);
    return get_le32(b);
}

static void send_datagram(struct wg *wg, struct wg_now now,
                          const uint8_t *d, size_t bytes)
{
    wg->last_sent_ms = now.ms;
    wg->io.to_peer(wg->io.ctx, d, bytes);
}

/* ---- the replay window ---- */

#define WINDOW_BITS ((WG_WINDOW_WORDS - 1) * 64)

/* Could this counter be new? Asked before decrypting, and marks nothing. */
static int replay_maybe(const struct wg_keypair *kp, uint64_t counter)
{
    if (counter >= REJECT_AFTER_MESSAGES) {
        return 0;
    }

    return counter > kp->recv_top || kp->recv_top - counter <= WINDOW_BITS;
}

/* Marks a counter once its packet authenticated: 0 if it was seen before.
 * The shape is RFC 6479's: a ring of words, cleared as the top advances. */
static int replay_mark(struct wg_keypair *kp, uint64_t counter)
{
    uint64_t block = counter >> 6, old;

    if (!replay_maybe(kp, counter)) {
        return 0;
    }

    if (counter > kp->recv_top) {
        uint64_t current = kp->recv_top >> 6, diff = block - current, i;

        if (diff > WG_WINDOW_WORDS) {
            diff = WG_WINDOW_WORDS;
        }

        for (i = current + 1; i <= current + diff; i++) {
            kp->window[i % WG_WINDOW_WORDS] = 0;
        }

        kp->recv_top = counter;
    }

    old = kp->window[block % WG_WINDOW_WORDS];
    kp->window[block % WG_WINDOW_WORDS] = old | (1ull << (counter & 63));
    return (old & (1ull << (counter & 63))) == 0;
}

/* ---- keys ---- */

static void forget(void *p, size_t bytes)
{
    volatile uint8_t *v = p;

    while (bytes--) {
        *v++ = 0;
    }
}

static void install(struct wg *wg, struct wg_now now, int initiator,
                    const uint8_t chain[32], uint32_t local, uint32_t remote)
{
    uint8_t c[32], t1[32], t2[32];
    struct wg_keypair kp;

    /* (T_send_i = T_recv_r, T_recv_i = T_send_r) = KDF2(C, empty) */
    memcpy(c, chain, 32);
    kdf(c, NULL, 0, t2, NULL);
    memcpy(t1, c, 32);
    memset(&kp, 0, sizeof(kp));
    kp.valid = 1;
    kp.initiator = initiator;
    kp.confirmed = initiator;
    kp.local = local;
    kp.remote = remote;
    memcpy(kp.send, initiator ? t1 : t2, 32);
    memcpy(kp.recv, initiator ? t2 : t1, 32);
    kp.created_ms = now.ms;

    if (initiator) {
        /* The session is ours to use now: the one before is kept for the
         * packets the peer sent under it that are still on their way. */
        forget(&wg->previous, sizeof(wg->previous));
        wg->previous = wg->current;
        wg->current = kp;
        forget(&wg->next, sizeof(wg->next));
    } else {
        /* A responder's waits in `next` until the peer is seen using it,
         * which is what proves the initiator received the response. */
        forget(&wg->next, sizeof(wg->next));
        wg->next = kp;
    }

    wg->last_handshake_ms = now.ms;
    wg->st.handshakes++;
    forget(c, sizeof(c));
    forget(t1, sizeof(t1));
    forget(t2, sizeof(t2));
    forget(&kp, sizeof(kp));
}

static int usable(const struct wg_keypair *kp, struct wg_now now)
{
    return kp->valid && kp->confirmed
        && now.ms - kp->created_ms < REJECT_AFTER_TIME
        && kp->send_counter < REJECT_AFTER_MESSAGES;
}

/* What `wg->st` says, made true again at the end of every door. */
static void status(struct wg *wg, struct wg_now now)
{
    wg->st.up = usable(&wg->current, now);
    wg->st.handshake_ms = wg->current.valid ? wg->current.created_ms : 0;
}

/* ---- the handshake: the initiator's half ---- */

static void put_macs(struct wg *wg, struct wg_now now, uint8_t *msg, size_t bytes)
{
    size_t m1 = bytes - 32, m2 = bytes - 16;

    mac(msg + m1, wg->mac1_key_peer, 32, msg, m1);
    memcpy(wg->hs.last_mac1, msg + m1, 16);

    if (wg->have_cookie && now.ms - wg->cookie_ms < COOKIE_LIFETIME - REKEY_TIMEOUT) {
        mac(msg + m2, wg->cookie, 16, msg, m2);
    } else {
        memset(msg + m2, 0, 16);
    }
}

static void send_initiation(struct wg *wg, struct wg_now now)
{
    uint8_t msg[INITIATION_BYTES], k[32], ts[12], d[32];
    struct wg_handshake *hs = &wg->hs;

    forget(hs->e_priv, 32);
    hs->local = random32(wg);
    wg->io.random(wg->io.ctx, hs->e_priv, 32);
    x25519_base(hs->e_pub, hs->e_priv);

    initial(hs->chain, hs->hash, wg->cfg.peer_public);

    memset(msg, 0, sizeof(msg));
    msg[0] = WG_INITIATION;
    put_le32(msg + 4, hs->local);

    memcpy(msg + 8, hs->e_pub, 32);
    kdf(hs->chain, hs->e_pub, 32, NULL, NULL);
    mix_hash(hs->hash, hs->e_pub, 32);

    if (dh(d, hs->e_priv, wg->cfg.peer_public) != 0) {
        return;
    }
    kdf(hs->chain, d, 32, k, NULL);
    chacha20poly1305_seal(k, (uint8_t[12]){0}, hs->hash, 32,
                          wg->public_key, msg + 40, 32, msg + 72);
    mix_hash(hs->hash, msg + 40, 48);

    kdf(hs->chain, wg->static_dh, 32, k, NULL);
    tai64n(ts, now.unix_ns);
    chacha20poly1305_seal(k, (uint8_t[12]){0}, hs->hash, 32, ts, msg + 88, 12, msg + 100);
    mix_hash(hs->hash, msg + 88, 28);

    put_macs(wg, now, msg, sizeof(msg));

    hs->state = HS_INITIATION_SENT;
    hs->sent_ms = now.ms;
    {
        uint8_t j[2];

        wg->io.random(wg->io.ctx, j, 2);
        hs->jitter_ms = get_le16(j) % 334;
    }

    forget(k, sizeof(k));
    forget(d, sizeof(d));
    send_datagram(wg, now, msg, sizeof(msg));
}

/* A handshake is wanted: begun unless one is already on its way. */
static void begin_handshake(struct wg *wg, struct wg_now now)
{
    if (wg->hs.state == HS_INITIATION_SENT) {
        return;
    }

    wg->hs.started_ms = now.ms;
    send_initiation(wg, now);
}

/* ---- transport data ---- */

static void send_packet(struct wg *wg, struct wg_now now,
                        const uint8_t *packet, size_t bytes)
{
    uint8_t d[WG_DATAGRAM_MAX], nonce[12];
    struct wg_keypair *kp = &wg->current;
    size_t padded = (bytes + 15) & ~(size_t)15;
    uint64_t counter = kp->send_counter++;

    memset(d, 0, DATA_HEADER + padded);
    d[0] = WG_DATA;
    put_le32(d + 4, kp->remote);
    put_le64(d + 8, counter);
    memcpy(d + DATA_HEADER, packet, bytes);
    counter_nonce(nonce, counter);
    chacha20poly1305_seal(kp->send, nonce, NULL, 0, d + DATA_HEADER,
                          d + DATA_HEADER, padded, d + DATA_HEADER + padded);

    if (bytes > 0) {
        wg->last_data_sent_ms = now.ms;
        wg->st.tx_packets++;
        wg->st.tx_bytes += bytes;
    } else {
        wg->last_keepalive_ms = now.ms;
    }

    send_datagram(wg, now, d, DATA_HEADER + padded + TAG);

    /* The initiator rekeys before the session is old; the responder waits
     * for it to, so the two never cross. */
    if (kp->initiator && (now.ms - kp->created_ms >= REKEY_AFTER_TIME
                          || kp->send_counter >= REKEY_AFTER_MESSAGES)) {
        begin_handshake(wg, now);
    }
}

static void hold(struct wg *wg, const uint8_t *packet, size_t bytes)
{
    if (wg->queue_n == WG_QUEUE) {
        /* The oldest goes: a stale packet is worth least. */
        memmove(wg->queue[0], wg->queue[1], (size_t)(WG_QUEUE - 1) * WG_PACKET_MAX);
        memmove(wg->queue_bytes, wg->queue_bytes + 1,
                (size_t)(WG_QUEUE - 1) * sizeof(wg->queue_bytes[0]));
        wg->queue_n--;
    }

    memcpy(wg->queue[wg->queue_n], packet, bytes);
    wg->queue_bytes[wg->queue_n] = (uint16_t)bytes;
    wg->queue_n++;
}

static void flush(struct wg *wg, struct wg_now now)
{
    unsigned i, n = wg->queue_n;

    wg->queue_n = 0;

    for (i = 0; i < n && usable(&wg->current, now); i++) {
        send_packet(wg, now, wg->queue[i], wg->queue_bytes[i]);
    }

    forget(wg->queue, sizeof(wg->queue));
}

void wg_from_tunnel(struct wg *wg, struct wg_now now,
                    const uint8_t *packet, size_t bytes)
{
    if (bytes == 0 || bytes > WG_PACKET_MAX) {
        return;
    }

    if (!usable(&wg->current, now)) {
        hold(wg, packet, bytes);
        begin_handshake(wg, now);
        status(wg, now);
        return;
    }

    send_packet(wg, now, packet, bytes);
    status(wg, now);
}

/* ---- the handshake: the responder's half, and the cookie ---- */

static void make_cookie(struct wg *wg, struct wg_now now, uint8_t out[16],
                        const uint8_t *source, size_t source_bytes)
{
    if (wg->cookie_secret_ms == 0 || now.ms - wg->cookie_secret_ms >= COOKIE_LIFETIME) {
        wg->io.random(wg->io.ctx, wg->cookie_secret, 32);
        wg->cookie_secret_ms = now.ms ? now.ms : 1;
    }

    mac(out, wg->cookie_secret, 32, source, source_bytes);
}

static void send_cookie(struct wg *wg, struct wg_now now, const uint8_t *msg,
                        size_t bytes, const uint8_t *source, size_t source_bytes)
{
    uint8_t reply[COOKIE_BYTES], tau[16];

    make_cookie(wg, now, tau, source, source_bytes);
    memset(reply, 0, sizeof(reply));
    reply[0] = WG_COOKIE;
    memcpy(reply + 4, msg + 4, 4);
    wg->io.random(wg->io.ctx, reply + 8, 24);
    xchacha20poly1305_seal(wg->cookie_key_self, reply + 8, msg + bytes - 32, 16,
                           tau, reply + 32, 16, reply + 48);
    forget(tau, sizeof(tau));
    send_datagram(wg, now, reply, sizeof(reply));
}

/* mac1 always; mac2 only when the caller says the machine is under load,
 * in which case a message without a good one is answered with a cookie. */
static int macs_good(struct wg *wg, struct wg_now now, const uint8_t *msg,
                     size_t bytes, const uint8_t *source, size_t source_bytes)
{
    uint8_t want[16], tau[16];

    mac(want, wg->mac1_key_self, 32, msg, bytes - 32);
    if (!equal(want, msg + bytes - 32, 16)) {
        return 0;
    }

    if (!wg->under_load) {
        return 1;
    }

    make_cookie(wg, now, tau, source, source_bytes);
    mac(want, tau, 16, msg, bytes - 16);
    forget(tau, sizeof(tau));

    if (!equal(want, msg + bytes - 16, 16)) {
        send_cookie(wg, now, msg, bytes, source, source_bytes);
        return 0;
    }

    return 1;
}

static void consume_initiation(struct wg *wg, struct wg_now now, const uint8_t *msg)
{
    uint8_t chain[32], h[32], k[32], tau[32], d[32], who[32], ts[12];
    uint8_t e_priv[32], e_pub[32], resp[RESPONSE_BYTES];
    uint32_t local, remote = get_le32(msg + 4);

    initial(chain, h, wg->public_key);

    kdf(chain, msg + 8, 32, NULL, NULL);
    mix_hash(h, msg + 8, 32);

    if (dh(d, wg->cfg.private_key, msg + 8) != 0) goto refused;
    kdf(chain, d, 32, k, NULL);
    if (chacha20poly1305_open(k, (uint8_t[12]){0}, h, 32, msg + 40, who, 32, msg + 72) != 0
        || !equal(who, wg->cfg.peer_public, 32)) {
        goto refused;
    }
    mix_hash(h, msg + 40, 48);

    kdf(chain, wg->static_dh, 32, k, NULL);
    if (chacha20poly1305_open(k, (uint8_t[12]){0}, h, 32, msg + 88, ts, 12, msg + 100) != 0) {
        goto refused;
    }
    mix_hash(h, msg + 88, 28);

    /* An old initiation replayed, or one too soon after the last. */
    if (memcmp(ts, wg->greatest_timestamp, 12) <= 0
        || (wg->last_initiation_ms != 0 && now.ms - wg->last_initiation_ms < INITIATION_GAP)) {
        goto refused;
    }
    memcpy(wg->greatest_timestamp, ts, 12);
    wg->last_initiation_ms = now.ms ? now.ms : 1;

    /* The response. */
    local = random32(wg);
    wg->io.random(wg->io.ctx, e_priv, 32);
    x25519_base(e_pub, e_priv);

    memset(resp, 0, sizeof(resp));
    resp[0] = WG_RESPONSE;
    put_le32(resp + 4, local);
    put_le32(resp + 8, remote);
    memcpy(resp + 12, e_pub, 32);
    kdf(chain, e_pub, 32, NULL, NULL);
    mix_hash(h, e_pub, 32);

    if (dh(d, e_priv, msg + 8) != 0) goto refused;
    kdf(chain, d, 32, NULL, NULL);
    if (dh(d, e_priv, wg->cfg.peer_public) != 0) goto refused;
    kdf(chain, d, 32, NULL, NULL);
    kdf(chain, wg->cfg.psk, 32, tau, k);
    mix_hash(h, tau, 32);
    chacha20poly1305_seal(k, (uint8_t[12]){0}, h, 32, NULL, NULL, 0, resp + 44);
    mix_hash(h, resp + 44, 16);

    put_macs(wg, now, resp, sizeof(resp));
    install(wg, now, 0, chain, local, remote);
    send_datagram(wg, now, resp, sizeof(resp));
    goto done;

refused:
    wg->st.refused++;
done:
    forget(chain, 32); forget(h, 32); forget(k, 32); forget(tau, 32);
    forget(d, 32); forget(e_priv, 32);
}

static void consume_response(struct wg *wg, struct wg_now now, const uint8_t *msg)
{
    struct wg_handshake *hs = &wg->hs;
    uint8_t chain[32], h[32], k[32], tau[32], d[32];

    if (hs->state != HS_INITIATION_SENT || get_le32(msg + 8) != hs->local) {
        wg->st.refused++;
        return;
    }

    memcpy(chain, hs->chain, 32);
    memcpy(h, hs->hash, 32);

    kdf(chain, msg + 12, 32, NULL, NULL);
    mix_hash(h, msg + 12, 32);
    if (dh(d, hs->e_priv, msg + 12) != 0) goto refused;
    kdf(chain, d, 32, NULL, NULL);
    if (dh(d, wg->cfg.private_key, msg + 12) != 0) goto refused;
    kdf(chain, d, 32, NULL, NULL);
    kdf(chain, wg->cfg.psk, 32, tau, k);
    mix_hash(h, tau, 32);
    if (chacha20poly1305_open(k, (uint8_t[12]){0}, h, 32, msg + 44, NULL, 0, msg + 44) != 0) {
        goto refused;
    }

    install(wg, now, 1, chain, hs->local, get_le32(msg + 4));
    forget(hs, sizeof(*hs));
    hs->state = HS_NONE;

    /* What waited goes now; with nothing waiting, a keepalive tells the
     * responder the session is confirmed. */
    if (wg->queue_n > 0) {
        flush(wg, now);
    } else {
        send_packet(wg, now, NULL, 0);
    }
    goto done;

refused:
    wg->st.refused++;
done:
    forget(chain, 32); forget(h, 32); forget(k, 32); forget(tau, 32); forget(d, 32);
}

static void consume_cookie(struct wg *wg, struct wg_now now, const uint8_t *msg)
{
    uint8_t cookie[16];

    if (wg->hs.state != HS_INITIATION_SENT || get_le32(msg + 4) != wg->hs.local
        || xchacha20poly1305_open(wg->cookie_key_peer, msg + 8, wg->hs.last_mac1, 16,
                                  msg + 32, cookie, 16, msg + 48) != 0) {
        wg->st.refused++;
        return;
    }

    memcpy(wg->cookie, cookie, 16);
    wg->cookie_ms = now.ms;
    wg->have_cookie = 1;
    forget(cookie, sizeof(cookie));
}

/* ---- data arriving ---- */

static int allowed(const struct wg *wg, const uint8_t *src, int version)
{
    unsigned i;

    for (i = 0; i < wg->cfg.allowed_n; i++) {
        const struct wg_allowed *a = &wg->cfg.allowed[i];
        unsigned bits = a->prefix, j;

        if (a->version != version) {
            continue;
        }

        for (j = 0; j < bits / 8; j++) {
            if (a->addr[j] != src[j]) break;
        }

        if (j < bits / 8) continue;

        if (bits % 8) {
            uint8_t m = (uint8_t)(0xff << (8 - bits % 8));

            if ((a->addr[j] & m) != (src[j] & m)) continue;
        }

        return 1;
    }

    return 0;
}

static void consume_data(struct wg *wg, struct wg_now now, const uint8_t *d, size_t bytes)
{
    uint8_t plain[WG_DATAGRAM_MAX], nonce[12];
    uint32_t receiver = get_le32(d + 4);
    uint64_t counter = get_le64(d + 8);
    size_t len = bytes - DATA_HEADER - TAG, ip;
    struct wg_keypair *kp;

    if (wg->current.valid && wg->current.local == receiver) kp = &wg->current;
    else if (wg->next.valid && wg->next.local == receiver) kp = &wg->next;
    else if (wg->previous.valid && wg->previous.local == receiver) kp = &wg->previous;
    else goto refused;

    if (now.ms - kp->created_ms >= REJECT_AFTER_TIME || !replay_maybe(kp, counter)
        || len > sizeof(plain)) {
        goto refused;
    }

    counter_nonce(nonce, counter);
    if (chacha20poly1305_open(kp->recv, nonce, NULL, 0, d + DATA_HEADER, plain, len,
                              d + bytes - TAG) != 0
        || !replay_mark(kp, counter)) {
        goto refused;
    }

    /* The responder's session is confirmed by the peer's using it. */
    if (kp == &wg->next) {
        forget(&wg->previous, sizeof(wg->previous));
        wg->previous = wg->current;
        wg->current = wg->next;
        wg->current.confirmed = 1;
        forget(&wg->next, sizeof(wg->next));
        kp = &wg->current;
        if (wg->queue_n > 0) {
            flush(wg, now);
        }
    }

    wg->last_received_ms = now.ms;

    /* The initiator rekeys a session nearing its end even if it sends
     * nothing, so a quiet download is not cut off. */
    if (kp->initiator
        && now.ms - kp->created_ms >= REJECT_AFTER_TIME - KEEPALIVE_TIMEOUT - REKEY_TIMEOUT) {
        begin_handshake(wg, now);
    }

    if (len == 0) {
        return;                         /* a keepalive */
    }

    /* The packet's own length, its padding after it. */
    if ((plain[0] >> 4) == 4 && len >= 20) {
        ip = get_be16(plain + 2);
        if (ip < 20 || ip > len || !allowed(wg, plain + 12, 4)) goto refused;
    } else if ((plain[0] >> 4) == 6 && len >= 40) {
        ip = (size_t)get_be16(plain + 4) + 40;
        if (ip > len || !allowed(wg, plain + 8, 6)) goto refused;
    } else {
        goto refused;
    }

    wg->last_data_received_ms = now.ms;
    wg->st.rx_packets++;
    wg->st.rx_bytes += ip;
    wg->io.to_tunnel(wg->io.ctx, plain, ip);
    forget(plain, len);
    return;

refused:
    wg->st.refused++;
}

static void from_peer(struct wg *wg, struct wg_now now,
                      const uint8_t *d, size_t bytes,
                      const uint8_t *source, size_t source_bytes)
{
    if (bytes < 4 || d[1] != 0 || d[2] != 0 || d[3] != 0) {
        wg->st.refused++;
        return;
    }

    switch (d[0]) {
    case WG_INITIATION:
        if (bytes != INITIATION_BYTES) break;
        if (macs_good(wg, now, d, bytes, source, source_bytes)) consume_initiation(wg, now, d);
        else wg->st.refused++;
        return;
    case WG_RESPONSE:
        if (bytes != RESPONSE_BYTES) break;
        if (macs_good(wg, now, d, bytes, source, source_bytes)) consume_response(wg, now, d);
        else wg->st.refused++;
        return;
    case WG_COOKIE:
        if (bytes != COOKIE_BYTES) break;
        consume_cookie(wg, now, d);
        return;
    case WG_DATA:
        if (bytes < DATA_HEADER + TAG || (bytes - DATA_HEADER - TAG) % 16 != 0) break;
        consume_data(wg, now, d, bytes);
        return;
    }

    wg->st.refused++;
}

void wg_from_peer(struct wg *wg, struct wg_now now,
                  const uint8_t *d, size_t bytes,
                  const uint8_t *source, size_t source_bytes)
{
    from_peer(wg, now, d, bytes, source, source_bytes);
    status(wg, now);
}

/* ---- the timers ---- */

void wg_tick(struct wg *wg, struct wg_now now)
{
    struct wg_handshake *hs = &wg->hs;

    /* A handshake not answered: retried every five seconds and a little,
     * for ninety, then given up with what waited for it. */
    if (hs->state == HS_INITIATION_SENT) {
        if (now.ms - hs->started_ms >= REKEY_ATTEMPT_TIME) {
            forget(hs, sizeof(*hs));
            hs->state = HS_NONE;
            wg->queue_n = 0;
            forget(wg->queue, sizeof(wg->queue));
        } else if (now.ms - hs->sent_ms >= REKEY_TIMEOUT + hs->jitter_ms) {
            send_initiation(wg, now);
        }
    }

    if (wg->have_cookie && now.ms - wg->cookie_ms >= COOKIE_LIFETIME) {
        wg->have_cookie = 0;
        forget(wg->cookie, sizeof(wg->cookie));
    }

    if (usable(&wg->current, now)) {
        /* Data came and nothing went back for ten seconds: a keepalive, so
         * the peer knows the session is alive. */
        if (wg->last_data_received_ms > wg->last_sent_ms
            && now.ms - wg->last_data_received_ms >= KEEPALIVE_TIMEOUT) {
            send_packet(wg, now, NULL, 0);
        }

        /* Data went and nothing came back for fifteen: a new handshake,
         * in case the peer lost the session. */
        if (wg->last_data_sent_ms > wg->last_received_ms
            && now.ms - wg->last_data_sent_ms >= KEEPALIVE_TIMEOUT + REKEY_TIMEOUT
            && hs->state == HS_NONE) {
            wg->last_data_sent_ms = wg->last_received_ms;
            begin_handshake(wg, now);
        }
    }

    /* PersistentKeepalive: something every N seconds, so a NAT between us
     * and the server keeps our port open; with no session, a handshake. */
    if (wg->cfg.keepalive_s
        && now.ms - wg->last_sent_ms >= (uint64_t)wg->cfg.keepalive_s * 1000u) {
        if (usable(&wg->current, now)) send_packet(wg, now, NULL, 0);
        else begin_handshake(wg, now);
    }

    /* Nine minutes without a new handshake: every key forgotten. */
    if (wg->last_handshake_ms
        && now.ms - wg->last_handshake_ms >= 3u * REJECT_AFTER_TIME) {
        forget(&wg->current, sizeof(wg->current));
        forget(&wg->previous, sizeof(wg->previous));
        forget(&wg->next, sizeof(wg->next));
        wg->last_handshake_ms = 0;
    }

    status(wg, now);
}

/* ---- the doors ---- */

void wg_public_key(const uint8_t private_key[32], uint8_t public_key[32])
{
    x25519_base(public_key, private_key);
}

int wg_init(struct wg *wg, const struct wg_config *cfg, const struct wg_io *io,
            struct wg_now now)
{
    memset(wg, 0, sizeof(*wg));
    wg->cfg = *cfg;
    wg->io = *io;

    wg_public_key(cfg->private_key, wg->public_key);

    if (dh(wg->static_dh, cfg->private_key, cfg->peer_public) != 0) {
        forget(wg, sizeof(*wg));
        return -1;
    }

    hash2(wg->mac1_key_peer, LABEL_MAC1, 8, cfg->peer_public, 32);
    hash2(wg->mac1_key_self, LABEL_MAC1, 8, wg->public_key, 32);
    hash2(wg->cookie_key_peer, LABEL_COOKIE, 8, cfg->peer_public, 32);
    hash2(wg->cookie_key_self, LABEL_COOKIE, 8, wg->public_key, 32);

    wg->last_sent_ms = now.ms;
    return 0;
}

void wg_connect(struct wg *wg, struct wg_now now)
{
    begin_handshake(wg, now);
    status(wg, now);
}

void wg_clear(struct wg *wg)
{
    struct wg_config cfg = wg->cfg;
    struct wg_io io = wg->io;
    uint8_t ts[12];

    memcpy(ts, wg->greatest_timestamp, 12);
    forget(wg, sizeof(*wg));
    wg_init(wg, &cfg, &io, (struct wg_now){0, 0});
    memcpy(wg->greatest_timestamp, ts, 12);
    forget(&cfg, sizeof(cfg));
}
