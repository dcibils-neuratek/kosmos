/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The SSH Kit's transport (`user/include/ssh.h`, `docs/ssh.md` S2): the
 * version lines, the binary packet protocol, curve25519-sha256, the keys,
 * and chacha20-poly1305@openssh.com.
 *
 * Read with RFC 4253 open, and OpenSSH's `PROTOCOL.chacha20poly1305` and
 * `PROTOCOL` (strict kex) beside it. Every primitive is the Crypto Kit's
 * and is held to its own vectors there; what is held here, in
 * `tools/test_ssh.c`, is that the bytes are put together as OpenSSH puts
 * them - the only evidence that counts is OpenSSH agreeing, because a
 * transport that gets the exchange hash wrong still connects to itself.
 *
 * **The cipher**, from `PROTOCOL.chacha20poly1305`: 64 bytes of key, the
 * first 32 (K_2) for the packet and the last 32 (K_1) for its length
 * alone; the nonce is the packet's sequence number, 64 bits big-endian.
 * OpenSSH runs the original ChaCha20, a 64-bit counter and a 64-bit nonce;
 * the Crypto Kit's is RFC 8439's, a 32-bit counter and a 96-bit nonce, and
 * the two are the same function when the nonce's first four bytes - the
 * original's counter's high word - are zero, which a packet of 35000 bytes
 * never reaches. So there is no second ChaCha20. The length is encrypted
 * with K_1 from block 0, Poly1305's key is K_2's block 0, the packet is
 * K_2 from block 1, and the tag covers the encrypted length and packet.
 */

#include <ssh.h>
#include <crypto.h>
#include <string.h>

enum {
    ST_VERSION,             /* waiting for the peer's version line */
    ST_PACKETS,             /* binary packets */
};

static const char KEX_CLIENT[] =
    "curve25519-sha256,curve25519-sha256@libssh.org,kex-strict-c-v00@openssh.com";
static const char KEX_SERVER[] =
    "curve25519-sha256,curve25519-sha256@libssh.org,kex-strict-s-v00@openssh.com";
static const char HOSTKEY[] = "ssh-ed25519";
static const char CIPHER[] = "chacha20-poly1305@openssh.com";
static const char MACS[] = "hmac-sha2-256-etm@openssh.com,hmac-sha2-256";
static const char COMP[] = "none";
static const char VERSION[] = "SSH-2.0-Kosmos_1.0";

/* ---- reading and writing SSH's types ---------------------------------- */

void ssh_rd_init(struct ssh_rd *r, const uint8_t *p, size_t n)
{
    r->p = p;
    r->n = n;
    r->at = 0;
}

int ssh_get_u8(struct ssh_rd *r, uint8_t *v)
{
    if (r->n - r->at < 1)
        return -1;
    *v = r->p[r->at++];
    return 0;
}

int ssh_get_u32(struct ssh_rd *r, uint32_t *v)
{
    if (r->n - r->at < 4)
        return -1;
    const uint8_t *p = r->p + r->at;
    *v = (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
    r->at += 4;
    return 0;
}

int ssh_get_u64(struct ssh_rd *r, uint64_t *v)
{
    uint32_t hi, lo;
    size_t at = r->at;
    if (ssh_get_u32(r, &hi) || ssh_get_u32(r, &lo)) {
        r->at = at;
        return -1;
    }
    *v = (uint64_t)hi << 32 | lo;
    return 0;
}

int ssh_get_bool(struct ssh_rd *r, int *v)
{
    uint8_t b;
    if (ssh_get_u8(r, &b))
        return -1;
    *v = b != 0;
    return 0;
}

int ssh_get_str(struct ssh_rd *r, const uint8_t **s, uint32_t *len)
{
    size_t at = r->at;
    uint32_t n;
    if (ssh_get_u32(r, &n) || r->n - r->at < n) {
        r->at = at;
        return -1;
    }
    *s = r->p + r->at;
    *len = n;
    r->at += n;
    return 0;
}

int ssh_get_is(struct ssh_rd *r, const char *want)
{
    const uint8_t *s;
    uint32_t n;
    if (ssh_get_str(r, &s, &n))
        return -1;
    return n == strlen(want) && memcmp(s, want, n) == 0;
}

void ssh_wr_init(struct ssh_wr *w, uint8_t *p, size_t cap)
{
    w->p = p;
    w->cap = cap;
    w->n = 0;
    w->over = 0;
}

void ssh_put_raw(struct ssh_wr *w, const void *p, size_t n)
{
    if (w->over || w->cap - w->n < n) {
        w->over = 1;
        return;
    }
    if (n)
        memcpy(w->p + w->n, p, n);
    w->n += n;
}

void ssh_put_u8(struct ssh_wr *w, uint8_t v)
{
    ssh_put_raw(w, &v, 1);
}

void ssh_put_u32(struct ssh_wr *w, uint32_t v)
{
    uint8_t b[4] = { (uint8_t)(v >> 24), (uint8_t)(v >> 16), (uint8_t)(v >> 8), (uint8_t)v };
    ssh_put_raw(w, b, 4);
}

void ssh_put_u64(struct ssh_wr *w, uint64_t v)
{
    ssh_put_u32(w, (uint32_t)(v >> 32));
    ssh_put_u32(w, (uint32_t)v);
}

void ssh_put_bool(struct ssh_wr *w, int v)
{
    ssh_put_u8(w, v ? 1 : 0);
}

void ssh_put_str(struct ssh_wr *w, const void *p, size_t n)
{
    ssh_put_u32(w, (uint32_t)n);
    ssh_put_raw(w, p, n);
}

void ssh_put_cstr(struct ssh_wr *w, const char *s)
{
    ssh_put_str(w, s, strlen(s));
}

void ssh_put_mpint(struct ssh_wr *w, const uint8_t *be, size_t n)
{
    while (n && be[0] == 0) {
        be++;
        n--;
    }
    int pad = n && (be[0] & 0x80);
    ssh_put_u32(w, (uint32_t)(n + pad));
    if (pad)
        ssh_put_u8(w, 0);
    ssh_put_raw(w, be, n);
}

size_t ssh_ed25519_blob(const uint8_t pub[32], uint8_t out[51])
{
    struct ssh_wr w;
    ssh_wr_init(&w, out, 51);
    ssh_put_cstr(&w, HOSTKEY);
    ssh_put_str(&w, pub, 32);
    return w.n;
}

int ssh_namelist_has(const uint8_t *list, size_t n, const char *name)
{
    size_t want = strlen(name), i = 0;
    while (i <= n) {
        size_t j = i;
        while (j < n && list[j] != ',')
            j++;
        if (j - i == want && memcmp(list + i, name, want) == 0)
            return 1;
        i = j + 1;
    }
    return 0;
}

/* The first name in a list, for checking a peer's guess. */
static int namelist_first_is(const uint8_t *list, size_t n, const char *name)
{
    size_t j = 0;
    while (j < n && list[j] != ',')
        j++;
    return j == strlen(name) && memcmp(list, name, j) == 0;
}

void ssh_fingerprint(const uint8_t pub[32], uint8_t out[32])
{
    uint8_t blob[51];
    sha256(blob, ssh_ed25519_blob(pub, blob), out);
}

void ssh_fingerprint_text(const uint8_t pub[32], char out[52])
{
    static const char b64[] =
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    uint8_t h[33];
    ssh_fingerprint(pub, h);
    h[32] = 0;
    memcpy(out, "SHA256:", 7);
    char *o = out + 7;
    /* 32 bytes are ten groups of three and two left: 43 characters. */
    for (int i = 0; i < 33; i += 3) {
        uint32_t v = (uint32_t)h[i] << 16 | (uint32_t)h[i + 1] << 8 | (i + 2 < 33 ? h[i + 2] : 0);
        *o++ = b64[v >> 18 & 63];
        *o++ = b64[v >> 12 & 63];
        if (i + 1 < 32)
            *o++ = b64[v >> 6 & 63];
        if (i + 2 < 32)
            *o++ = b64[v & 63];
    }
    *o = 0;
}

/* ---- a key pair, as OpenSSH writes one -------------------------------- */

/* Standard base64, padded, as both of OpenSSH's key files have it; every
 * `wrap` characters a newline (0: none). The length written, or 0. */
static size_t base64(const uint8_t *in, size_t n, size_t wrap, char *out, size_t cap)
{
    static const char b64[] =
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    size_t o = 0, col = 0;
    for (size_t i = 0; i < n; i += 3) {
        uint32_t v = (uint32_t)in[i] << 16 | (i + 1 < n ? (uint32_t)in[i + 1] << 8 : 0) |
                     (i + 2 < n ? in[i + 2] : 0);
        char q[4] = { b64[v >> 18 & 63], b64[v >> 12 & 63],
                      i + 1 < n ? b64[v >> 6 & 63] : '=', i + 2 < n ? b64[v & 63] : '=' };
        for (int k = 0; k < 4; k++) {
            if (wrap && col == wrap) {
                if (o + 1 >= cap)
                    return 0;
                out[o++] = '\n';
                col = 0;
            }
            if (o + 1 >= cap)
                return 0;
            out[o++] = q[k];
            col++;
        }
    }
    out[o] = 0;
    return o;
}

size_t ssh_public_line(const uint8_t pub[32], const char *comment, char *out, size_t cap)
{
    uint8_t blob[51];
    size_t c = strlen(comment), n;
    const char head[] = "ssh-ed25519 ";
    if (c > 255 || cap < sizeof head)
        return 0;
    memcpy(out, head, sizeof head - 1);
    n = base64(blob, ssh_ed25519_blob(pub, blob), 0, out + sizeof head - 1,
               cap - (sizeof head - 1));
    if (!n)
        return 0;
    n += sizeof head - 1;
    if (n + 1 + c + 2 > cap)
        return 0;
    if (c) {
        out[n++] = ' ';
        memcpy(out + n, comment, c);
        n += c;
    }
    out[n++] = '\n';
    out[n] = 0;
    return n;
}

size_t ssh_private_file(const uint8_t seed[32], const uint8_t pub[32], const char *comment,
                        uint32_t check, char *out, size_t cap)
{
    static const char begin[] = "-----BEGIN OPENSSH PRIVATE KEY-----\n";
    static const char end[] = "-----END OPENSSH PRIVATE KEY-----\n";
    uint8_t body[600], priv[400], blob[51], both[64];
    struct ssh_wr w, p;
    size_t c = strlen(comment), n;
    if (c > 255)
        return 0;

    /* The private section: the check words, the key, its 64 bytes (seed and
     * public half, as OpenSSH keeps an Ed25519 key), the comment, and
     * padding 1, 2, 3 ... to a multiple of eight - the cipher "none"'s
     * block size. */
    memcpy(both, seed, 32);
    memcpy(both + 32, pub, 32);
    ssh_wr_init(&p, priv, sizeof priv);
    ssh_put_u32(&p, check);
    ssh_put_u32(&p, check);
    ssh_put_cstr(&p, HOSTKEY);
    ssh_put_str(&p, pub, 32);
    ssh_put_str(&p, both, 64);
    ssh_put_str(&p, comment, c);
    for (uint8_t pad = 1; p.n % 8; pad++)
        ssh_put_u8(&p, pad);
    memset(both, 0, sizeof both);

    ssh_wr_init(&w, body, sizeof body);
    ssh_put_raw(&w, "openssh-key-v1", 15);    /* its NUL included */
    ssh_put_cstr(&w, "none");                  /* cipher */
    ssh_put_cstr(&w, "none");                  /* key derivation */
    ssh_put_str(&w, "", 0);                    /* its options */
    ssh_put_u32(&w, 1);                        /* one key */
    ssh_put_str(&w, blob, ssh_ed25519_blob(pub, blob));
    ssh_put_str(&w, priv, p.n);
    memset(priv, 0, sizeof priv);
    if (w.over || p.over || cap < sizeof begin) {
        memset(body, 0, sizeof body);
        return 0;
    }

    memcpy(out, begin, sizeof begin - 1);
    n = base64(body, w.n, 70, out + sizeof begin - 1, cap - (sizeof begin - 1));
    memset(body, 0, sizeof body);
    if (!n)
        return 0;
    n += sizeof begin - 1;
    if (n + 1 + sizeof end > cap)
        return 0;
    out[n++] = '\n';
    memcpy(out + n, end, sizeof end);
    return n + sizeof end - 1;
}

/* ---- the packet layer ------------------------------------------------- */

static void be32(uint8_t *p, uint32_t v)
{
    p[0] = (uint8_t)(v >> 24);
    p[1] = (uint8_t)(v >> 16);
    p[2] = (uint8_t)(v >> 8);
    p[3] = (uint8_t)v;
}

static uint32_t rd32(const uint8_t *p)
{
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}

static void nonce_of(uint32_t seq, uint8_t nonce[12])
{
    memset(nonce, 0, 12);
    be32(nonce + 8, seq);
}

static int equal16(const uint8_t *a, const uint8_t *b)
{
    uint8_t d = 0;
    for (int i = 0; i < 16; i++)
        d |= a[i] ^ b[i];
    return d == 0;
}

static void wipe(void *p, size_t n)
{
    volatile uint8_t *v = p;
    while (n--)
        *v++ = 0;
}

static void end(struct ssh *s, unsigned reason, const char *why)
{
    if (s->closed)
        return;
    s->closed = 1;
    size_t n = strlen(why);
    if (n >= sizeof s->why)
        n = sizeof s->why - 1;
    memcpy(s->why, why, n);
    s->why[n] = 0;
    wipe(s->e_priv, sizeof s->e_priv);
    wipe(s->tx.key, sizeof s->tx.key);
    wipe(s->rx.key, sizeof s->rx.key);
    wipe(s->next_tx, sizeof s->next_tx);
    wipe(s->next_rx, sizeof s->next_rx);
    if (s->io.closed)
        s->io.closed(s->io.ctx, reason, s->why);
}

/* A packet out, now, with whatever keys this direction has. */
static void send_now(struct ssh *s, const uint8_t *payload, size_t n)
{
    uint8_t *o = s->out;
    size_t pad;
    if (s->tx.keyed) {
        pad = 8 - (1 + n) % 8;
    } else {
        pad = 8 - (5 + n) % 8;
    }
    if (pad < 4)
        pad += 8;
    uint32_t len = (uint32_t)(1 + n + pad);
    be32(o, len);
    o[4] = (uint8_t)pad;
    memcpy(o + 5, payload, n);
    s->io.random(s->io.ctx, o + 5 + n, pad);
    size_t total = 4 + len;
    if (s->tx.keyed) {
        uint8_t nonce[12], block[64];
        nonce_of(s->tx.seq, nonce);
        chacha20(s->tx.key + 32, 0, nonce, o, o, 4);
        chacha20(s->tx.key, 1, nonce, o + 4, o + 4, len);
        chacha20_block(s->tx.key, 0, nonce, block);
        poly1305(block, o, total, o + total);
        wipe(block, sizeof block);
        total += 16;
    }
    s->tx.seq++;
    s->tx.bytes += len;
    s->io.send(s->io.ctx, o, total);
}

static void send_kexinit(struct ssh *s);

/* Whether our side is between its KEXINIT and its NEWKEYS, when only key
 * exchange may go out. */
static int tx_held(const struct ssh *s)
{
    return !s->first_done ? !s->newkeys_sent : (s->kexinit_sent && !s->newkeys_sent);
}

static void maybe_rekey(struct ssh *s)
{
    if (s->first_done && !s->kexinit_sent && !s->closed &&
        (s->tx.bytes > SSH_REKEY_BYTES || s->rx.bytes > SSH_REKEY_BYTES))
        send_kexinit(s);
}

int ssh_send(struct ssh *s, const uint8_t *payload, size_t n)
{
    if (s->closed)
        return SSH_CLOSED;
    if (n == 0 || n > SSH_PAYLOAD_MAX)
        return SSH_TOO_BIG;
    if (tx_held(s)) {
        if (SSH_QUEUE_BYTES - s->queue_n < n + 4)
            return SSH_AGAIN;
        be32(s->queue + s->queue_n, (uint32_t)n);
        memcpy(s->queue + s->queue_n + 4, payload, n);
        s->queue_n += n + 4;
        return SSH_OK;
    }
    send_now(s, payload, n);
    maybe_rekey(s);
    return SSH_OK;
}

static void flush_queue(struct ssh *s)
{
    size_t at = 0;
    while (at < s->queue_n && !s->closed && !tx_held(s)) {
        uint32_t n = rd32(s->queue + at);
        send_now(s, s->queue + at + 4, n);
        at += 4 + n;
    }
    memmove(s->queue, s->queue + at, s->queue_n - at);
    s->queue_n -= at;
}

void ssh_disconnect(struct ssh *s, unsigned reason, const char *why)
{
    if (s->closed)
        return;
    if (s->state == ST_PACKETS) {
        uint8_t p[160];
        struct ssh_wr w;
        ssh_wr_init(&w, p, sizeof p);
        ssh_put_u8(&w, SSH_MSG_DISCONNECT);
        ssh_put_u32(&w, reason);
        size_t n = strlen(why);
        ssh_put_str(&w, why, n > 120 ? 120 : n);
        ssh_put_cstr(&w, "");
        send_now(s, p, w.n);
    }
    end(s, reason, why);
}

/* ---- the key exchange ------------------------------------------------- */

static void send_kexinit(struct ssh *s)
{
    struct ssh_wr w;
    uint8_t cookie[16];
    ssh_wr_init(&w, s->i_mine, sizeof s->i_mine);
    ssh_put_u8(&w, SSH_MSG_KEXINIT);
    s->io.random(s->io.ctx, cookie, 16);
    ssh_put_raw(&w, cookie, 16);
    ssh_put_cstr(&w, s->role == SSH_CLIENT ? KEX_CLIENT : KEX_SERVER);
    ssh_put_cstr(&w, HOSTKEY);
    ssh_put_cstr(&w, CIPHER);
    ssh_put_cstr(&w, CIPHER);
    ssh_put_cstr(&w, MACS);
    ssh_put_cstr(&w, MACS);
    ssh_put_cstr(&w, COMP);
    ssh_put_cstr(&w, COMP);
    ssh_put_cstr(&w, "");
    ssh_put_cstr(&w, "");
    ssh_put_bool(&w, 0);
    ssh_put_u32(&w, 0);
    s->i_mine_n = w.n;
    s->kexinit_sent = 1;
    s->newkeys_sent = 0;
    s->newkeys_got = 0;
    send_now(s, s->i_mine, s->i_mine_n);
}

/* The secret as an mpint, kept encoded: RFC 8731 3.1 reads X25519's 32
 * bytes as a big-endian number, as they stand. 0, or -1 when they are all
 * zero - a point of small order, which RFC 8731 says to refuse. */
static int keep_secret(struct ssh *s, const uint8_t k[32])
{
    uint8_t any = 0;
    for (int i = 0; i < 32; i++)
        any |= k[i];
    if (!any)
        return -1;
    struct ssh_wr w;
    ssh_wr_init(&w, s->k_mpint, sizeof s->k_mpint);
    ssh_put_mpint(&w, k, 32);
    s->k_mpint_n = w.n;
    return 0;
}

static void put_hstr(struct sha256 *h, const void *p, size_t n)
{
    uint8_t len[4];
    be32(len, (uint32_t)n);
    sha256_update(h, len, 4);
    sha256_update(h, p, n);
}

/* H = HASH(V_C || V_S || I_C || I_S || K_S || Q_C || Q_S || K), each a
 * string but K, already an mpint. */
static void exchange_hash(struct ssh *s, const uint8_t *ks, size_t ks_n,
                          const uint8_t qc[32], const uint8_t qs[32])
{
    struct sha256 h;
    int client = s->role == SSH_CLIENT;
    const char *vc = client ? s->v_mine : s->v_peer;
    const char *vs = client ? s->v_peer : s->v_mine;
    sha256_init(&h);
    put_hstr(&h, vc, strlen(vc));
    put_hstr(&h, vs, strlen(vs));
    put_hstr(&h, client ? s->i_mine : s->i_peer, client ? s->i_mine_n : s->i_peer_n);
    put_hstr(&h, client ? s->i_peer : s->i_mine, client ? s->i_peer_n : s->i_mine_n);
    put_hstr(&h, ks, ks_n);
    put_hstr(&h, qc, 32);
    put_hstr(&h, qs, 32);
    sha256_update(&h, s->k_mpint, s->k_mpint_n);
    sha256_final(&h, s->h);
    if (!s->first_done)
        memcpy(s->session_id, s->h, 32);
}

/* RFC 4253 7.2: HASH(K || H || letter || session_id), and while more is
 * wanted, HASH(K || H || what there is so far). 64 bytes. */
static void derive(const struct ssh *s, char letter, uint8_t out[64])
{
    struct sha256 h;
    sha256_init(&h);
    sha256_update(&h, s->k_mpint, s->k_mpint_n);
    sha256_update(&h, s->h, 32);
    sha256_update(&h, &letter, 1);
    sha256_update(&h, s->session_id, 32);
    sha256_final(&h, out);
    sha256_init(&h);
    sha256_update(&h, s->k_mpint, s->k_mpint_n);
    sha256_update(&h, s->h, 32);
    sha256_update(&h, out, 32);
    sha256_final(&h, out + 32);
}

static void keys_and_newkeys(struct ssh *s)
{
    int client = s->role == SSH_CLIENT;
    derive(s, client ? 'C' : 'D', s->next_tx);
    derive(s, client ? 'D' : 'C', s->next_rx);
    wipe(s->k_mpint, sizeof s->k_mpint);
    wipe(s->e_priv, sizeof s->e_priv);

    uint8_t nk = SSH_MSG_NEWKEYS;
    send_now(s, &nk, 1);
    memcpy(s->tx.key, s->next_tx, 64);
    wipe(s->next_tx, 64);
    s->tx.keyed = 1;
    s->tx.bytes = 0;
    if (s->strict)
        s->tx.seq = 0;
    s->newkeys_sent = 1;
}

static void exchange_done(struct ssh *s)
{
    s->kexinit_sent = s->kexinit_got = 0;
    s->first_done = 1;
    s->exchanges++;
    flush_queue(s);
}

/* The peer's KEXINIT: what is agreed, or the reason nothing could be. */
static void got_kexinit(struct ssh *s, const uint8_t *p, size_t n, unsigned packets_before)
{
    if (s->kexinit_got) {
        ssh_disconnect(s, SSH_DISCONNECT_PROTOCOL_ERROR, "a second KEXINIT");
        return;
    }
    if (n > sizeof s->i_peer) {
        ssh_disconnect(s, SSH_DISCONNECT_KEY_EXCHANGE_FAILED, "a KEXINIT too large");
        return;
    }
    memcpy(s->i_peer, p, n);
    s->i_peer_n = n;
    s->kexinit_got = 1;

    struct ssh_rd r;
    const uint8_t *list[10];
    uint32_t len[10];
    int follows;
    ssh_rd_init(&r, p, n);
    r.at = 17;
    for (int i = 0; i < 10; i++)
        if (n < 17 || ssh_get_str(&r, &list[i], &len[i])) {
            ssh_disconnect(s, SSH_DISCONNECT_PROTOCOL_ERROR, "a KEXINIT cut short");
            return;
        }
    if (ssh_get_bool(&r, &follows)) {
        ssh_disconnect(s, SSH_DISCONNECT_PROTOCOL_ERROR, "a KEXINIT cut short");
        return;
    }

    /* The client's first that the server also has; both names are the
     * same exchange, so which matters only for a guess. */
    const char *kex = NULL;
    static const char *const KEXES[] = { "curve25519-sha256", "curve25519-sha256@libssh.org" };
    for (int i = 0; i < 2 && !kex; i++)
        if (ssh_namelist_has(list[0], len[0], KEXES[i]))
            kex = KEXES[i];
    if (!kex || !ssh_namelist_has(list[1], len[1], HOSTKEY) ||
        !ssh_namelist_has(list[2], len[2], CIPHER) ||
        !ssh_namelist_has(list[3], len[3], CIPHER) ||
        !ssh_namelist_has(list[6], len[6], COMP) ||
        !ssh_namelist_has(list[7], len[7], COMP)) {
        ssh_disconnect(s, SSH_DISCONNECT_KEY_EXCHANGE_FAILED,
                       "no shared algorithms: this machine has "
                       "curve25519-sha256, ssh-ed25519 and "
                       "chacha20-poly1305@openssh.com");
        return;
    }
    if (!s->first_done)
        s->strict = ssh_namelist_has(list[0], len[0], s->role == SSH_CLIENT
                                     ? "kex-strict-s-v00@openssh.com"
                                     : "kex-strict-c-v00@openssh.com");
    if (s->strict && packets_before) {
        ssh_disconnect(s, SSH_DISCONNECT_PROTOCOL_ERROR,
                       "strict key exchange: something came before the KEXINIT");
        return;
    }
    if (follows && !(namelist_first_is(list[0], len[0], kex) &&
                     namelist_first_is(list[1], len[1], HOSTKEY)))
        s->skip_guess = 1;

    if (!s->kexinit_sent)
        send_kexinit(s);
    if (s->role == SSH_CLIENT) {
        uint8_t q[64];
        struct ssh_wr w;
        s->io.random(s->io.ctx, s->e_priv, 32);
        x25519_base(s->e_pub, s->e_priv);
        ssh_wr_init(&w, q, sizeof q);
        ssh_put_u8(&w, SSH_MSG_KEX_ECDH_INIT);
        ssh_put_str(&w, s->e_pub, 32);
        send_now(s, q, w.n);
    }
}

/* A server's half: the client's ephemeral key, answered with ours, the
 * host key and its signature of the exchange hash. */
static void got_ecdh_init(struct ssh *s, const uint8_t *p, size_t n)
{
    struct ssh_rd r;
    const uint8_t *qc;
    uint32_t qc_n;
    ssh_rd_init(&r, p, n);
    r.at = 1;
    if (s->role != SSH_SERVER || !s->kexinit_got || s->newkeys_sent ||
        ssh_get_str(&r, &qc, &qc_n) || qc_n != 32) {
        ssh_disconnect(s, SSH_DISCONNECT_KEY_EXCHANGE_FAILED, "a KEX_ECDH_INIT out of place");
        return;
    }
    uint8_t k[32], ks[51], sig[64];
    s->io.random(s->io.ctx, s->e_priv, 32);
    x25519_base(s->e_pub, s->e_priv);
    x25519(k, s->e_priv, qc);
    int bad = keep_secret(s, k);
    wipe(k, sizeof k);
    if (bad) {
        ssh_disconnect(s, SSH_DISCONNECT_KEY_EXCHANGE_FAILED, "a key of small order");
        return;
    }
    size_t ks_n = ssh_ed25519_blob(s->host_pub, ks);
    uint8_t qcopy[32];
    memcpy(qcopy, qc, 32);
    exchange_hash(s, ks, ks_n, qcopy, s->e_pub);
    if (!s->io.sign || s->io.sign(s->io.ctx, s->h, 32, sig)) {
        ssh_disconnect(s, SSH_DISCONNECT_KEY_EXCHANGE_FAILED, "the host key couldn't "
                                                              "sign");
        return;
    }

    uint8_t reply[256];
    struct ssh_wr w, sw;
    uint8_t sigblob[96];
    ssh_wr_init(&sw, sigblob, sizeof sigblob);
    ssh_put_cstr(&sw, HOSTKEY);
    ssh_put_str(&sw, sig, 64);
    ssh_wr_init(&w, reply, sizeof reply);
    ssh_put_u8(&w, SSH_MSG_KEX_ECDH_REPLY);
    ssh_put_str(&w, ks, ks_n);
    ssh_put_str(&w, s->e_pub, 32);
    ssh_put_str(&w, sigblob, sw.n);
    send_now(s, reply, w.n);
    keys_and_newkeys(s);
}

/* A client's half: the server's key, its ephemeral key and the signature;
 * checked, and then asked about. */
static void got_ecdh_reply(struct ssh *s, const uint8_t *p, size_t n)
{
    struct ssh_rd r, kr, sr;
    const uint8_t *ks, *qs, *sb, *pub, *sig;
    uint32_t ks_n, qs_n, sb_n, pub_n, sig_n;
    ssh_rd_init(&r, p, n);
    r.at = 1;
    if (s->role != SSH_CLIENT || !s->kexinit_got || s->newkeys_sent ||
        ssh_get_str(&r, &ks, &ks_n) || ssh_get_str(&r, &qs, &qs_n) ||
        ssh_get_str(&r, &sb, &sb_n) || qs_n != 32) {
        ssh_disconnect(s, SSH_DISCONNECT_KEY_EXCHANGE_FAILED, "a KEX_ECDH_REPLY out of place");
        return;
    }
    ssh_rd_init(&kr, ks, ks_n);
    ssh_rd_init(&sr, sb, sb_n);
    if (ssh_get_is(&kr, HOSTKEY) != 1 || ssh_get_str(&kr, &pub, &pub_n) || pub_n != 32 ||
        kr.at != ks_n ||
        ssh_get_is(&sr, HOSTKEY) != 1 || ssh_get_str(&sr, &sig, &sig_n) || sig_n != 64 ||
        sr.at != sb_n) {
        ssh_disconnect(s, SSH_DISCONNECT_KEY_EXCHANGE_FAILED, "a host key that is not ssh-ed25519");
        return;
    }
    uint8_t k[32];
    x25519(k, s->e_priv, qs);
    int bad = keep_secret(s, k);
    wipe(k, sizeof k);
    if (bad) {
        ssh_disconnect(s, SSH_DISCONNECT_KEY_EXCHANGE_FAILED, "a key of small order");
        return;
    }
    exchange_hash(s, ks, ks_n, s->e_pub, qs);
    if (ed25519_verify(sig, s->h, 32, pub) != 0) {
        ssh_disconnect(s, SSH_DISCONNECT_KEY_EXCHANGE_FAILED,
                       "the server's signature is wrong");
        return;
    }
    if (s->first_done && memcmp(pub, s->host_pub, 32) != 0) {
        ssh_disconnect(s, SSH_DISCONNECT_HOST_KEY_NOT_VERIFIABLE,
                       "the server's key changed in a rekey");
        return;
    }
    memcpy(s->host_pub, pub, 32);
    if (!s->first_done && s->io.host_key && s->io.host_key(s->io.ctx, s->host_pub) != 0) {
        ssh_disconnect(s, SSH_DISCONNECT_HOST_KEY_NOT_VERIFIABLE, "Kosmos refused the "
                                                                  "server's key");
        return;
    }
    keys_and_newkeys(s);
}

static void got_newkeys(struct ssh *s)
{
    if (!s->newkeys_sent || s->newkeys_got) {
        ssh_disconnect(s, SSH_DISCONNECT_PROTOCOL_ERROR, "a NEWKEYS out of place");
        return;
    }
    memcpy(s->rx.key, s->next_rx, 64);
    wipe(s->next_rx, 64);
    s->rx.keyed = 1;
    s->rx.bytes = 0;
    if (s->strict)
        s->rx.seq = 0;
    s->newkeys_got = 1;
    exchange_done(s);
}

/* ---- what arrives ----------------------------------------------------- */

static int is_kex(uint8_t t)
{
    return t == SSH_MSG_KEXINIT || t == SSH_MSG_NEWKEYS || (t >= 30 && t <= 49);
}

static void dispatch(struct ssh *s, const uint8_t *p, size_t n, unsigned packets_before)
{
    uint8_t t = p[0];

    /* Strict kex: nothing but the exchange before the first NEWKEYS, and
     * the peer's KEXINIT the first thing it sent. Which is known only once
     * that KEXINIT is read, so what came before it is counted. */
    if (!s->first_done && s->strict && !is_kex(t)) {
        ssh_disconnect(s, SSH_DISCONNECT_PROTOCOL_ERROR,
                       "strict key exchange: something other than the exchange came first");
        return;
    }
    if (s->skip_guess && t >= 30 && t <= 49) {
        s->skip_guess = 0;
        return;
    }
    switch (t) {
    case SSH_MSG_DISCONNECT: {
        struct ssh_rd r;
        uint32_t reason = 0;
        const uint8_t *d;
        uint32_t dn = 0;
        char why[128] = "the peer disconnected";
        ssh_rd_init(&r, p, n);
        r.at = 1;
        if (!ssh_get_u32(&r, &reason) && !ssh_get_str(&r, &d, &dn) && dn) {
            if (dn > sizeof why - 1)
                dn = sizeof why - 1;
            for (uint32_t i = 0; i < dn; i++)
                why[i] = (d[i] >= 32 && d[i] < 127) ? (char)d[i] : '?';
            why[dn] = 0;
        }
        end(s, reason, why);
        return;
    }
    case SSH_MSG_IGNORE:
    case SSH_MSG_DEBUG:
    case SSH_MSG_UNIMPLEMENTED:
        return;
    case SSH_MSG_KEXINIT:
        got_kexinit(s, p, n, packets_before);
        return;
    case SSH_MSG_KEX_ECDH_INIT:
        got_ecdh_init(s, p, n);
        return;
    case SSH_MSG_KEX_ECDH_REPLY:
        got_ecdh_reply(s, p, n);
        return;
    case SSH_MSG_NEWKEYS:
        got_newkeys(s);
        return;
    }
    if (is_kex(t) || !s->first_done) {
        ssh_disconnect(s, SSH_DISCONNECT_PROTOCOL_ERROR, "a message before the key "
                                                         "exchange");
        return;
    }
    if (s->io.packet)
        s->io.packet(s->packet_ctx ? s->packet_ctx : s->io.ctx, p, n);
}

/* The peer's version line, from what has arrived: RFC 4253 4.2 lets a
 * server send other lines first, which a client skips. Answers how many
 * bytes it used, or 0 while the line is not all here. */
static size_t take_version(struct ssh *s, const uint8_t *b, size_t n)
{
    size_t used = 0;
    for (;;) {
        size_t i = 0;
        while (i < n - used && b[used + i] != '\n') {
            if (s->v_peer_n + i >= 255) {
                ssh_disconnect(s, SSH_DISCONNECT_PROTOCOL_ERROR, "a version line too long");
                return n;
            }
            i++;
        }
        if (i == n - used) {
            /* Not a whole line: keep it. */
            if (s->v_peer_n + i >= sizeof s->v_peer) {
                ssh_disconnect(s, SSH_DISCONNECT_PROTOCOL_ERROR, "a version line too long");
                return n;
            }
            memcpy(s->v_peer + s->v_peer_n, b + used, i);
            s->v_peer_n += (unsigned)i;
            return n;
        }
        memcpy(s->v_peer + s->v_peer_n, b + used, i);
        s->v_peer_n += (unsigned)i;
        used += i + 1;
        if (s->v_peer_n && s->v_peer[s->v_peer_n - 1] == '\r')
            s->v_peer_n--;
        s->v_peer[s->v_peer_n] = 0;
        if (s->v_peer_n >= 4 && memcmp(s->v_peer, "SSH-", 4) == 0) {
            if (strncmp(s->v_peer, "SSH-2.0-", 8) != 0 && strncmp(s->v_peer, "SSH-1.99-", 9) != 0) {
                ssh_disconnect(s, SSH_DISCONNECT_PROTOCOL_ERROR,
                               "the peer does not speak SSH 2");
                return n;
            }
            s->state = ST_PACKETS;
            return used;
        }
        if (s->role == SSH_SERVER) {
            ssh_disconnect(s, SSH_DISCONNECT_PROTOCOL_ERROR, "not an SSH client");
            return n;
        }
        s->v_peer_n = 0;            /* a line before the version: skipped */
        if (used == n)
            return n;
    }
}

/* Whole packets out of `in`, each acted on. */
static void take_packets(struct ssh *s)
{
    size_t at = 0;
    while (!s->closed) {
        uint8_t *b = s->in + at;
        size_t have = s->in_n - at;
        uint32_t len = s->in_len;
        if (!len) {
            if (have < 4)
                break;
            uint8_t l[4];
            if (s->rx.keyed) {
                uint8_t nonce[12];
                nonce_of(s->rx.seq, nonce);
                chacha20(s->rx.key + 32, 0, nonce, b, l, 4);
            } else {
                memcpy(l, b, 4);
            }
            len = rd32(l);
            if (len < (s->rx.keyed ? 8u : 12u) || len > SSH_PACKET_MAX - 4 ||
                (s->rx.keyed ? len % 8 : (len + 4) % 8)) {
                ssh_disconnect(s, SSH_DISCONNECT_PROTOCOL_ERROR, "a packet of an impossible length");
                return;
            }
            s->in_len = len;
        }
        size_t whole = 4 + (size_t)len + (s->rx.keyed ? 16 : 0);
        if (have < whole)
            break;
        if (s->rx.keyed) {
            uint8_t nonce[12], block[64], tag[16];
            nonce_of(s->rx.seq, nonce);
            chacha20_block(s->rx.key, 0, nonce, block);
            poly1305(block, b, 4 + len, tag);
            wipe(block, sizeof block);
            if (!equal16(tag, b + 4 + len)) {
                ssh_disconnect(s, SSH_DISCONNECT_MAC_ERROR, "a packet with a wrong "
                                                            "tag");
                return;
            }
            chacha20(s->rx.key, 1, nonce, b + 4, b + 4, len);
        }
        uint8_t pad = b[4];
        if (pad < 4 || (size_t)pad + 2 > len) {
            ssh_disconnect(s, SSH_DISCONNECT_PROTOCOL_ERROR, "a packet with impossible padding");
            return;
        }
        s->rx.seq++;
        s->rx.bytes += len;
        s->in_len = 0;
        at += whole;
        unsigned packets_before = 0;
        if (b[5] == SSH_MSG_KEXINIT && !s->first_done)
            packets_before = s->rx.seq - 1;     /* those before this one */
        dispatch(s, b + 5, len - 1 - pad, packets_before);
    }
    if (!s->closed) {
        memmove(s->in, s->in + at, s->in_n - at);
        s->in_n -= at;
        maybe_rekey(s);
    }
}

void ssh_input(struct ssh *s, const uint8_t *bytes, size_t n)
{
    while (n && !s->closed) {
        if (s->state == ST_VERSION) {
            size_t used = take_version(s, bytes, n);
            bytes += used;
            n -= used;
            continue;
        }
        size_t room = sizeof s->in - s->in_n;
        size_t take = n < room ? n : room;
        memcpy(s->in + s->in_n, bytes, take);
        s->in_n += take;
        bytes += take;
        n -= take;
        take_packets(s);
        if (take == 0 && !s->closed) {
            ssh_disconnect(s, SSH_DISCONNECT_PROTOCOL_ERROR, "more arrived than a packet holds");
            return;
        }
    }
}

int ssh_ready(const struct ssh *s)
{
    return s->first_done && !s->closed;
}

int ssh_writable(const struct ssh *s)
{
    return !s->closed && !tx_held(s);
}

void ssh_rekey(struct ssh *s)
{
    if (s->first_done && !s->kexinit_sent && !s->closed)
        send_kexinit(s);
}

void ssh_init(struct ssh *s, int role, const struct ssh_io *io, const uint8_t host_pub[32])
{
    memset(s, 0, sizeof *s);
    s->io = *io;
    s->role = role;
    s->state = ST_VERSION;
    memcpy(s->v_mine, VERSION, sizeof VERSION);
    if (role == SSH_SERVER && host_pub)
        memcpy(s->host_pub, host_pub, 32);
    s->io.send(s->io.ctx, (const uint8_t *)VERSION, sizeof VERSION - 1);
    s->io.send(s->io.ctx, (const uint8_t *)"\r\n", 2);
    send_kexinit(s);
}
