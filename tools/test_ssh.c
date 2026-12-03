/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The SSH Kit's transport (`docs/ssh.md` S2), on the Mac.
 *
 * **Against itself, in memory**: a client and a server joined by two
 * buffers, through the first key exchange and a rekey from each side, with
 * packets crossing both ways before, during and after; then the bytes cut
 * at every length, which is how they arrive from a socket. And what must
 * be refused: a byte flipped anywhere in an encrypted packet (its tag), a
 * packet replayed (the sequence number in its nonce), something other than
 * the exchange before NEWKEYS when the kex is strict, a host key the
 * client's `host_key` refuses, and a forged signature of the exchange.
 *
 * **Against OpenSSH** - the evidence that counts, because a transport with
 * its exchange hash wrong still connects to itself:
 *
 *   - the Mac's own `/usr/bin/ssh` against the kit's server: the exchange,
 *     the server's key accepted with the fingerprint OpenSSH prints, the
 *     service asked for and accepted, user authentication answered with a
 *     failure - every packet after NEWKEYS under the negotiated keys, both
 *     ways;
 *   - the kit's client against the Mac's own `/usr/sbin/sshd`, run as this
 *     user on a port of its own with a key this test makes: the exchange,
 *     the host key checked against the one `ssh-keygen` wrote, the service,
 *     and user authentication answered.
 *
 * A rekey against OpenSSH waits for S4: neither side of it takes one
 * before a user is signed in, so it is tested once the kit can sign in.
 *
 * **SFTP's client half** (`docs/transfer.md` T1), against the Mac's own
 * `/usr/libexec/sftp-server` spawned over two pipes, and again through
 * `subsystem sftp` on the kit's connection to sshd: VERSION and the limits,
 * REALPATH, MKDIR, a file of every byte value written and read back with
 * many requests in flight, STAT, SETSTAT, READDIR, both renames, REMOVE,
 * RMDIR, and each refusal mapped to its error; and replies no server should
 * send, which must end the conversation.
 *
 * Neither needs a password, root or the network: everything is on
 * 127.0.0.1, and sshd is told to use no PAM and no privilege separation.
 */

#define _DARWIN_C_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include <ssh.h>
#include <crypto.h>
#include <vt.h>
#include "../user/kits/ssh/sftp_client.h"

static int failures, checks;

static void check(int ok, const char *what)
{
    checks++;
    if (!ok) {
        failures++;
        printf("FAIL: %s\n", what);
    }
}

/* ---- a deterministic generator, so a run can be repeated -------------- */

static struct drbg gen;

static void random_bytes(void *ctx, void *out, size_t n)
{
    (void)ctx;
    drbg_generate(&gen, out, n);
}

/* ---- one end of a conversation --------------------------------------- */

struct end {
    struct ssh s;
    const char *name;
    uint8_t *wire;              /* what it sent, for the other to read */
    size_t wire_n, wire_cap;
    int fd;                     /* or a socket */
    uint8_t seed[32], pub[32];  /* a server's host key */
    int refuse_key;             /* a client's host_key says no */
    int forge;                  /* a server signs the wrong thing */
    uint8_t seen_key[32];
    int packets;
    uint8_t last[8192];
    size_t last_n;
    unsigned reason;
    char why[128];
    int closed;
};

static void e_send(void *ctx, const uint8_t *b, size_t n)
{
    struct end *e = ctx;
    if (e->fd >= 0) {
        while (n) {
            ssize_t w = write(e->fd, b, n);
            if (w <= 0) {
                if (errno == EINTR)
                    continue;
                return;
            }
            b += w;
            n -= (size_t)w;
        }
        return;
    }
    if (e->wire_cap - e->wire_n < n) {
        e->wire_cap = (e->wire_n + n) * 2;
        e->wire = realloc(e->wire, e->wire_cap);
    }
    memcpy(e->wire + e->wire_n, b, n);
    e->wire_n += n;
}

static int e_sign(void *ctx, const uint8_t *data, size_t n, uint8_t sig[64])
{
    struct end *e = ctx;
    uint8_t h[32];
    memcpy(h, data, n < 32 ? n : 32);
    if (e->forge)
        h[0] ^= 1;
    ed25519_sign(sig, h, n, e->seed, e->pub);
    return 0;
}

static int e_host_key(void *ctx, const uint8_t pub[32])
{
    struct end *e = ctx;
    memcpy(e->seen_key, pub, 32);
    return e->refuse_key ? -1 : 0;
}

static void e_packet(void *ctx, const uint8_t *p, size_t n)
{
    struct end *e = ctx;
    e->packets++;
    e->last_n = n < sizeof e->last ? n : sizeof e->last;
    memcpy(e->last, p, e->last_n);
}

static void e_closed(void *ctx, unsigned reason, const char *why)
{
    struct end *e = ctx;
    e->closed = 1;
    e->reason = reason;
    snprintf(e->why, sizeof e->why, "%s", why);
}

static void e_init(struct end *e, int role, const char *name, int fd)
{
    struct ssh_io io = { e, e_send, random_bytes, e_sign, e_host_key, e_packet, e_closed };
    e->name = name;
    e->fd = fd;
    if (role == SSH_SERVER) {
        drbg_generate(&gen, e->seed, 32);
        ed25519_public(e->pub, e->seed);
    }
    ssh_init(&e->s, role, &io, e->pub);
}

static void e_free(struct end *e)
{
    free(e->wire);
    e->wire = NULL;
    e->wire_n = e->wire_cap = 0;
}

/* What `from` sent, into `to`, `chunk` bytes at a time (0: all at once). */
static int pass(struct end *from, struct end *to, size_t chunk)
{
    if (!from->wire_n)
        return 0;
    uint8_t *b = from->wire;
    size_t n = from->wire_n;
    from->wire = NULL;
    from->wire_n = from->wire_cap = 0;
    for (size_t at = 0; at < n;) {
        size_t take = chunk && chunk < n - at ? chunk : n - at;
        ssh_input(&to->s, b + at, take);
        at += take;
    }
    free(b);
    return 1;
}

static void converse(struct end *a, struct end *b, size_t chunk)
{
    for (int i = 0; i < 64; i++)
        if (!pass(a, b, chunk) && !pass(b, a, chunk))
            return;
}

static int send_service(struct end *e, const char *name)
{
    uint8_t p[64];
    struct ssh_wr w;
    ssh_wr_init(&w, p, sizeof p);
    ssh_put_u8(&w, SSH_MSG_SERVICE_REQUEST);
    ssh_put_cstr(&w, name);
    return ssh_send(&e->s, p, w.n);
}

static int last_is_service(struct end *e, uint8_t type, const char *name)
{
    struct ssh_rd r;
    uint8_t t;
    ssh_rd_init(&r, e->last, e->last_n);
    return ssh_get_u8(&r, &t) == 0 && t == type && ssh_get_is(&r, name) == 1;
}

/* ---- in memory -------------------------------------------------------- */

static void pair(struct end *c, struct end *s)
{
    memset(c, 0, sizeof *c);
    memset(s, 0, sizeof *s);
    e_init(s, SSH_SERVER, "server", -1);
    e_init(c, SSH_CLIENT, "client", -1);
}

static void in_memory(void)
{
    static struct end c, s;
    uint8_t seed[32] = { 1 };
    drbg_seed(&gen, seed);

    pair(&c, &s);
    /* A packet sent before the exchange is held until it is done. */
    check(send_service(&c, "ssh-userauth") == SSH_OK, "a packet queued before the keys");
    check(!ssh_ready(&c.s) && c.s.queue_n > 0, "held while the exchange is under way");
    converse(&c, &s, 0);
    check(ssh_ready(&c.s) && ssh_ready(&s.s), "both ends keyed");
    check(c.s.strict && s.s.strict, "strict kex agreed");
    check(memcmp(c.s.session_id, s.s.session_id, 32) == 0, "the same session id");
    check(memcmp(c.s.tx.key, s.s.rx.key, 64) == 0 && memcmp(c.s.rx.key, s.s.tx.key, 64) == 0,
          "the same keys, crossed");
    check(memcmp(c.s.tx.key, c.s.rx.key, 64) != 0, "a key for each direction");
    check(memcmp(c.seen_key, s.pub, 32) == 0, "the client was shown the server's key");
    check(s.packets == 1 && last_is_service(&s, SSH_MSG_SERVICE_REQUEST, "ssh-userauth"),
          "the queued packet arrived after NEWKEYS");
    check(c.s.tx.seq == 1 && s.s.rx.seq == 1, "strict kex: numbering started again at NEWKEYS");

    /* Packets both ways, then a rekey from each side with packets crossing
     * it in both directions. */
    uint8_t p[4096];
    for (int i = 0; i < 50; i++) {
        size_t n = 1 + (size_t)i * 80;
        p[0] = 200;
        for (size_t j = 1; j < n; j++)
            p[j] = (uint8_t)(i + j);
        ssh_send(&c.s, p, n);
        ssh_send(&s.s, p, n);
        converse(&c, &s, (size_t)i % 7 + 1);
    }
    check(c.packets == 50 && s.packets == 51, "a hundred packets across");
    check(s.last_n == 1 + 49 * 80 && s.last[s.last_n - 1] == (uint8_t)(49 + s.last_n - 1),
          "the last one whole");

    uint8_t before[64];
    memcpy(before, c.s.tx.key, 64);
    ssh_rekey(&c.s);
    send_service(&c, "during-1");       /* queued behind the client's KEXINIT */
    send_service(&s, "during-2");       /* the server has not seen it yet */
    converse(&c, &s, 3);
    check(c.s.exchanges == 2 && s.s.exchanges == 2, "a rekey the client began");
    check(memcmp(before, c.s.tx.key, 64) != 0, "new keys");
    check(memcmp(c.s.session_id, s.s.session_id, 32) == 0 &&
          memcmp(c.s.session_id, c.s.h, 32) != 0, "the session id kept across it");
    check(last_is_service(&s, SSH_MSG_SERVICE_REQUEST, "during-1") &&
          last_is_service(&c, SSH_MSG_SERVICE_REQUEST, "during-2"), "packets crossed the rekey");
    ssh_rekey(&s.s);
    send_service(&c, "after");
    converse(&c, &s, 1);
    check(c.s.exchanges == 3 && s.s.exchanges == 3, "a rekey the server began");
    check(last_is_service(&s, SSH_MSG_SERVICE_REQUEST, "after"), "and a packet after it");
    check(!c.closed && !s.closed, "nobody hung up");

    /* A flipped byte in an encrypted packet: its tag refuses it. */
    send_service(&c, "tampered");
    c.wire[c.wire_n / 2] ^= 0x40;
    pass(&c, &s, 0);
    check(s.closed && s.reason == SSH_DISCONNECT_MAC_ERROR, "a flipped byte is refused");
    e_free(&c);
    e_free(&s);

    /* A packet replayed: the next sequence number makes it another nonce. */
    pair(&c, &s);
    converse(&c, &s, 0);
    send_service(&c, "once");
    uint8_t *copy = malloc(c.wire_n);
    size_t copy_n = c.wire_n;
    memcpy(copy, c.wire, copy_n);
    pass(&c, &s, 0);
    int before_n = s.packets;
    ssh_input(&s.s, copy, copy_n);
    free(copy);
    /* Under the next nonce its length decrypts to nonsense, so it ends
     * there, before the tag is even read. */
    check(s.packets == before_n && s.closed, "a replayed packet is refused");
    e_free(&c);
    e_free(&s);

    /* Strict kex: an IGNORE ahead of the KEXINIT ends it (Terrapin's
     * attack adds one so the numbering moves). */
    pair(&c, &s);
    {
        uint8_t ign[] = {
            0, 0, 0, 12, 10, SSH_MSG_IGNORE, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        };
        uint8_t *w = c.wire;
        size_t vlen = (size_t)((uint8_t *)memchr(w, '\n', c.wire_n) - w) + 1;
        uint8_t *spliced = malloc(c.wire_n + sizeof ign);
        memcpy(spliced, w, vlen);
        memcpy(spliced + vlen, ign, sizeof ign);
        memcpy(spliced + vlen + sizeof ign, w + vlen, c.wire_n - vlen);
        free(c.wire);
        c.wire = spliced;
        c.wire_n += sizeof ign;
        c.wire_cap = c.wire_n;
        converse(&c, &s, 0);
        check(s.closed && s.reason == SSH_DISCONNECT_PROTOCOL_ERROR,
              "strict kex: a packet before KEXINIT is refused");
    }
    e_free(&c);
    e_free(&s);

    /* The client says no to the key. */
    pair(&c, &s);
    c.refuse_key = 1;
    converse(&c, &s, 0);
    check(c.closed && c.reason == SSH_DISCONNECT_HOST_KEY_NOT_VERIFIABLE && !ssh_ready(&c.s),
          "a refused host key ends it");
    e_free(&c);
    e_free(&s);

    /* A server that signs something else: the client's check refuses it. */
    pair(&c, &s);
    s.forge = 1;
    converse(&c, &s, 0);
    check(c.closed && c.reason == SSH_DISCONNECT_KEY_EXCHANGE_FAILED,
          "a signature of the wrong hash is refused");
    e_free(&c);
    e_free(&s);

    /* Garbage after the version: refused, never a crash. */
    for (int round = 0; round < 2000; round++) {
        pair(&c, &s);
        pass(&c, &s, 0);
        uint8_t junk[300];
        drbg_generate(&gen, junk, sizeof junk);
        ssh_input(&s.s, junk, 1 + (size_t)junk[0]);
        e_free(&c);
        e_free(&s);
    }
    check(1, "two thousand garbage streams survived");

    /* Same seed, same bytes: the exchange is deterministic given its
     * randomness, so a change in what is hashed shows here. */
    drbg_seed(&gen, seed);
    pair(&c, &s);
    send_service(&c, "ssh-userauth");
    converse(&c, &s, 0);
    char fp[52];
    ssh_fingerprint_text(s.pub, fp);
    check(strlen(fp) == 50 && strncmp(fp, "SHA256:", 7) == 0, "a fingerprint's shape");
    e_free(&c);
    e_free(&s);
}

/* ---- against OpenSSH -------------------------------------------------- */

static char dir[256];

static int run(const char *cmd)
{
    int st = system(cmd);
    return WIFEXITED(st) ? WEXITSTATUS(st) : -1;
}

/* Feed `e` from its socket until `done` holds, the socket closes or the
 * time runs out. */
static int pump(struct end *e, int (*done)(struct end *), int seconds)
{
    time_t until = time(NULL) + seconds;
    while (!done(e) && !e->closed && time(NULL) < until) {
        struct pollfd pf = { e->fd, POLLIN, 0 };
        if (poll(&pf, 1, 200) <= 0)
            continue;
        uint8_t b[16384];
        ssize_t n = read(e->fd, b, sizeof b);
        if (n <= 0)
            return done(e);
        ssh_input(&e->s, b, (size_t)n);
    }
    return done(e);
}

static int listen_on(int *port)
{
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in a = { 0 };
    a.sin_family = AF_INET;
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (bind(fd, (struct sockaddr *)&a, sizeof a) || listen(fd, 1))
        return -1;
    socklen_t l = sizeof a;
    getsockname(fd, (struct sockaddr *)&a, &l);
    *port = ntohs(a.sin_port);
    return fd;
}

/* The server's side of user authentication, as little as proves the keys:
 * the service accepted, and every request refused, so ssh gives up. */
static int server_stage;
static void answer_ssh(struct end *e)
{
    uint8_t p[128];
    struct ssh_wr w;
    if (!e->packets || e->last_n == 0)
        return;
    uint8_t t = e->last[0];
    ssh_wr_init(&w, p, sizeof p);
    if (t == SSH_MSG_SERVICE_REQUEST && server_stage == 0) {
        ssh_put_u8(&w, SSH_MSG_SERVICE_ACCEPT);
        ssh_put_cstr(&w, "ssh-userauth");
        ssh_send(&e->s, p, w.n);
        server_stage = 1;
    } else if (t == SSH_MSG_USERAUTH_REQUEST) {
        ssh_put_u8(&w, SSH_MSG_USERAUTH_FAILURE);
        ssh_put_cstr(&w, "publickey");
        ssh_put_bool(&w, 0);
        ssh_send(&e->s, p, w.n);
        server_stage++;
    }
    e->last_n = 0;
}

static int server_done(struct end *e)
{
    answer_ssh(e);
    return 0;
}

static void openssh_client(void)
{
    static struct end s;
    int port, lfd = listen_on(&port);
    char log[300], cmd[1024];
    snprintf(log, sizeof log, "%s/ssh.log", dir);
    snprintf(cmd, sizeof cmd,
             "/usr/bin/ssh -vvv -F none -p %d -o BatchMode=yes -o StrictHostKeyChecking=no "
             "-o UserKnownHostsFile=/dev/null -o PubkeyAuthentication=no -o ConnectTimeout=20 "
             "-o KexAlgorithms=curve25519-sha256,mlkem768x25519-sha256 "
             "nobody@127.0.0.1 true > %s 2>&1", port, log);
    pid_t pid = fork();
    if (pid == 0) {
        execl("/bin/sh", "sh", "-c", cmd, (char *)NULL);
        _exit(127);
    }
    int fd = accept(lfd, NULL, NULL);
    memset(&s, 0, sizeof s);
    server_stage = 0;
    e_init(&s, SSH_SERVER, "server", fd);
    pump(&s, server_done, 30);
    int st;
    waitpid(pid, &st, 0);
    close(fd);
    close(lfd);

    check(s.s.exchanges == 1, "OpenSSH's ssh: the exchange");
    check(server_stage >= 2, "OpenSSH's ssh: the service, then user authentication");
    char fp[52], want[160], grep[512];
    ssh_fingerprint_text(s.pub, fp);
    snprintf(want, sizeof want, "Server host key: ssh-ed25519 %s", fp);
    snprintf(grep, sizeof grep, "grep -qF '%s' %s", want, log);
    check(run(grep) == 0, "OpenSSH's ssh: the fingerprint it printed is ours");
    snprintf(grep, sizeof grep, "grep -q 'kex: algorithm: curve25519-sha256' %s && "
             "grep -q 'server->client cipher: chacha20-poly1305@openssh.com' %s && "
             "grep -q 'SSH2_MSG_SERVICE_ACCEPT received' %s && "
             "grep -q 'Authentications that can continue: publickey' %s", log, log, log, log);
    check(run(grep) == 0, "OpenSSH's ssh: curve25519, chacha20-poly1305, the service, the failure");
    snprintf(grep, sizeof grep, "grep -q 'kex-strict-s-v00@openssh.com' %s", log);
    check(run(grep) == 0, "OpenSSH's ssh: it saw strict kex offered");
    if (failures) {
        snprintf(cmd, sizeof cmd, "tail -40 %s", log);
        run(cmd);
    }
}

static int got_accept(struct end *e)
{
    return e->packets && last_is_service(e, SSH_MSG_SERVICE_ACCEPT, "ssh-userauth");
}

static int got_failure(struct end *e)
{
    return e->packets && e->last_n && e->last[0] == SSH_MSG_USERAUTH_FAILURE;
}

static void openssh_server(void)
{
    static struct end c;
    char cfg[300], key[300], cmd[1400], log[300];
    snprintf(key, sizeof key, "%s/host_ed25519", dir);
    snprintf(cfg, sizeof cfg, "%s/sshd_config", dir);
    snprintf(log, sizeof log, "%s/sshd.log", dir);
    snprintf(cmd, sizeof cmd, "/usr/bin/ssh-keygen -q -t ed25519 -N '' -f %s", key);
    if (run(cmd) != 0) {
        check(0, "ssh-keygen made a host key");
        return;
    }
    int port, probe = listen_on(&port);
    close(probe);
    FILE *f = fopen(cfg, "w");
    fprintf(f, "Port %d\nListenAddress 127.0.0.1\nHostKey %s\nPidFile %s/sshd.pid\n"
               "UsePAM no\nStrictModes no\nAuthorizedKeysFile none\nPasswordAuthentication no\n"
               "KbdInteractiveAuthentication no\nLogLevel DEBUG3\n", port, key, dir);
    fclose(f);
    snprintf(cmd, sizeof cmd, "exec /usr/sbin/sshd -D -e -f %s > %s 2>&1", cfg, log);
    pid_t pid = fork();
    if (pid == 0) {
        execl("/bin/sh", "sh", "-c", cmd, (char *)NULL);
        _exit(127);
    }
    int fd = -1;
    for (int i = 0; i < 100 && fd < 0; i++) {
        usleep(100000);
        fd = socket(AF_INET, SOCK_STREAM, 0);
        struct sockaddr_in a = { 0 };
        a.sin_family = AF_INET;
        a.sin_port = htons((uint16_t)port);
        a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        if (connect(fd, (struct sockaddr *)&a, sizeof a)) {
            close(fd);
            fd = -1;
        }
    }
    if (fd < 0) {
        check(0, "sshd took a connection");
        kill(pid, SIGTERM);
        waitpid(pid, NULL, 0);
        snprintf(cmd, sizeof cmd, "tail -20 %s", log);
        run(cmd);
        return;
    }
    memset(&c, 0, sizeof c);
    e_init(&c, SSH_CLIENT, "client", fd);
    send_service(&c, "ssh-userauth");
    check(pump(&c, got_accept, 20), "OpenSSH's sshd: the exchange and the service accepted");

    /* The host key it proved it holds is the one ssh-keygen wrote. */
    char pubcmd[600], line[512] = "";
    snprintf(pubcmd, sizeof pubcmd, "/usr/bin/ssh-keygen -l -E sha256 -f %s.pub", key);
    FILE *p = popen(pubcmd, "r");
    if (p) {
        if (!fgets(line, sizeof line, p))
            line[0] = 0;
        pclose(p);
    }
    char fp[52];
    ssh_fingerprint_text(c.s.host_pub, fp);
    check(strstr(line, fp) != NULL, "OpenSSH's sshd: its key is the one ssh-keygen made");

    /* User authentication, under the keys: refused, as nothing is let in.
     * (OpenSSH takes no rekey before a user is in, either side - it
     * answers KEXINIT as an unknown message - so the rekey against it is
     * S4's, once the kit signs in.) */
    uint8_t q[128];
    struct ssh_wr w;
    ssh_wr_init(&w, q, sizeof q);
    ssh_put_u8(&w, SSH_MSG_USERAUTH_REQUEST);
    ssh_put_cstr(&w, "nobody");
    ssh_put_cstr(&w, "ssh-connection");
    ssh_put_cstr(&w, "none");
    ssh_send(&c.s, q, w.n);
    check(pump(&c, got_failure, 20), "OpenSSH's sshd: user authentication answered");
    ssh_disconnect(&c.s, SSH_DISCONNECT_BY_APPLICATION, "done");
    close(fd);
    kill(pid, SIGTERM);
    waitpid(pid, NULL, 0);
    if (failures) {
        snprintf(cmd, sizeof cmd, "tail -30 %s", log);
        run(cmd);
    }
}

/* ---- S4: user authentication and channels ------------------------------ */

static const char PASSWORD[] = "correct horse";
static const char WHO[] = "diego";

struct cend {
    struct ssh_conn c;
    int fd;
    uint8_t *wire;
    size_t wire_n, wire_cap;
    uint8_t seed[32], pub[32];      /* a server's host key */
    uint8_t allowed[32];            /* a server: the key it lets in */
    int has_allowed;
    int authed, auth_failed, opened, closed_chans, eof, exit_code, exited;
    int pty_cols, pty_rows;
    char cmd[256];
    int pw_asked, pw_ok_pending;
    int chan;
    uint8_t *got;                   /* what arrived on channels */
    size_t got_n, got_cap;
    char why[128];
    int ended;
    uint64_t pending_reply;         /* a server: a command's reply to write */
    size_t big;                     /* a server: write this many bytes back */
    size_t big_sent;
    struct sside *sftp;             /* a client: SFTP on channel `sftp_chan` */
    int sftp_chan;
    struct vt *vt;                  /* a client: channel data fed here, as `s:bind` does */
    size_t fed;
};

/* SFTP's client on a channel of this connection (T1, below). */
struct sside;
static void ss_opened(struct sside *ss);
static void ss_data(struct sside *ss, const uint8_t *d, size_t n);
static void ss_writable(struct sside *ss);

static void ce_send(void *ctx, const uint8_t *b, size_t n)
{
    struct cend *e = ctx;
    if (e->fd >= 0) {
        while (n) {
            ssize_t w = write(e->fd, b, n);
            if (w <= 0) {
                if (errno == EINTR)
                    continue;
                return;
            }
            b += w;
            n -= (size_t)w;
        }
        return;
    }
    if (e->wire_cap - e->wire_n < n) {
        e->wire_cap = (e->wire_n + n) * 2;
        e->wire = realloc(e->wire, e->wire_cap);
    }
    memcpy(e->wire + e->wire_n, b, n);
    e->wire_n += n;
}

static int ce_sign(void *ctx, const uint8_t *data, size_t n, uint8_t sig[64])
{
    struct cend *e = ctx;
    ed25519_sign(sig, data, n, e->seed, e->pub);
    return 0;
}

static int ce_host_key(void *ctx, const uint8_t pub[32])
{
    (void)ctx;
    (void)pub;
    return 0;
}

static void ce_closed(void *ctx, unsigned reason, const char *why)
{
    struct cend *e = ctx;
    (void)reason;
    e->ended = 1;
    snprintf(e->why, sizeof e->why, "%s", why);
}

static void got_bytes(struct cend *e, const uint8_t *d, size_t n)
{
    if (e->got_cap - e->got_n < n) {
        e->got_cap = (e->got_n + n) * 2 + 64;
        e->got = realloc(e->got, e->got_cap);
    }
    memcpy(e->got + e->got_n, d, n);
    e->got_n += n;
}

/* The server's reply to a command: pushed while the window lets it. */
static void serve_big(struct cend *e)
{
    static uint8_t block[65536];
    while (e->big_sent < e->big) {
        size_t n = e->big - e->big_sent;
        if (n > sizeof block)
            n = sizeof block;
        for (size_t i = 0; i < n; i++)
            block[i] = (uint8_t)((e->big_sent + i) * 7);
        long took = ssh_conn_write(&e->c, (uint32_t)e->chan, block, n, 0);
        if (took <= 0)
            return;
        e->big_sent += (size_t)took;
    }
    if (e->big && e->big_sent == e->big) {
        e->big = 0;
        ssh_conn_exit(&e->c, (uint32_t)e->chan, 0);
    }
}

static int ce_event(void *ctx, const struct ssh_event *ev)
{
    struct cend *e = ctx;
    switch (ev->type) {
    case SSH_EV_AUTH_OK:
        e->authed = 1;
        return 0;
    case SSH_EV_AUTH_FAILED:
        e->auth_failed++;
        return 0;
    case SSH_EV_PASSWORD:
        e->pw_asked++;
        /* Answered later, as the keyring would. */
        e->pw_ok_pending = 1 + (ev->user_n == strlen(WHO) && !memcmp(ev->user, WHO, ev->user_n) &&
                                ev->n == strlen(PASSWORD) && !memcmp(ev->data, PASSWORD, ev->n));
        return 0;
    case SSH_EV_KEY:
        return e->has_allowed && !memcmp(ev->key, e->allowed, 32) &&
               ev->user_n == strlen(WHO) && !memcmp(ev->user, WHO, ev->user_n);
    case SSH_EV_OPEN:
        e->opened++;
        e->chan = (int)ev->chan;
        if (e->sftp && (int)ev->chan == e->sftp_chan)
            ss_opened(e->sftp);
        return 0;
    case SSH_EV_PTY:
        e->pty_cols = (int)ev->cols;
        e->pty_rows = (int)ev->rows;
        return 0;
    case SSH_EV_SHELL:
        return 0;               /* this server runs commands alone */
    case SSH_EV_EXEC: {
        size_t n = ev->n < sizeof e->cmd - 1 ? ev->n : sizeof e->cmd - 1;
        memcpy(e->cmd, ev->data, n);
        e->cmd[n] = 0;
        e->chan = (int)ev->chan;
        e->pending_reply = 1;
        return 1;
    }
    case SSH_EV_DATA:
        if (e->sftp && (int)ev->chan == e->sftp_chan && !ev->ext) {
            ss_data(e->sftp, ev->data, ev->n);
            return 0;
        }
        if (e->vt) {
            vt_input(e->vt, ev->data, ev->n);
            e->fed += ev->n;
            return 0;
        }
        got_bytes(e, ev->data, ev->n);
        return 0;
    case SSH_EV_EOF:
        e->eof++;
        return 0;
    case SSH_EV_CLOSE:
        e->closed_chans++;
        return 0;
    case SSH_EV_EXIT:
        e->exited = 1;
        e->exit_code = (int)ev->code;
        return 0;
    case SSH_EV_WRITABLE:
        if (e->sftp && (int)ev->chan == e->sftp_chan)
            ss_writable(e->sftp);
        if (e->big)
            serve_big(e);
        return 0;
    }
    return 0;
}

/* What a server does between inputs: a command answered, a password's
 * verdict given. */
static void ce_after(struct cend *e)
{
    if (e->pw_ok_pending) {
        int ok = e->pw_ok_pending == 2;
        e->pw_ok_pending = 0;
        ssh_conn_auth(&e->c, ok);
    }
    if (e->pending_reply) {
        e->pending_reply = 0;
        if (!strncmp(e->cmd, "big ", 4)) {
            e->big = (size_t)strtoul(e->cmd + 4, NULL, 10);
            e->big_sent = 0;
            serve_big(e);
        } else {
            char out[300];
            int n = snprintf(out, sizeof out, "kosmos ran: %s\n", e->cmd);
            ssh_conn_write(&e->c, (uint32_t)e->chan, (const uint8_t *)out, (size_t)n, 0);
            ssh_conn_write(&e->c, (uint32_t)e->chan, (const uint8_t *)"to stderr\n", 10, 1);
            ssh_conn_exit(&e->c, (uint32_t)e->chan, 3);
        }
    }
}

static void ce_init(struct cend *e, int role, int fd)
{
    struct ssh_io io = { e, ce_send, random_bytes, ce_sign, ce_host_key, NULL, ce_closed };
    memset(e, 0, sizeof *e);
    e->fd = fd;
    e->chan = -1;
    if (role == SSH_SERVER) {
        drbg_generate(&gen, e->seed, 32);
        ed25519_public(e->pub, e->seed);
    }
    ssh_conn_init(&e->c, role, &io, e->pub, ce_event, e);
}

static int ce_pass(struct cend *from, struct cend *to)
{
    if (!from->wire_n)
        return 0;
    uint8_t *b = from->wire;
    size_t n = from->wire_n;
    from->wire = NULL;
    from->wire_n = from->wire_cap = 0;
    ssh_conn_input(&to->c, b, n);
    free(b);
    ce_after(to);
    return 1;
}

static void ce_converse(struct cend *a, struct cend *b)
{
    for (int i = 0; i < 100000; i++) {
        ce_after(a);
        ce_after(b);
        if (!ce_pass(a, b) && !ce_pass(b, a))
            return;
    }
}

static void ce_free(struct cend *e)
{
    free(e->wire);
    free(e->got);
    e->wire = e->got = NULL;
}

static void conn_in_memory(void)
{
    static struct cend c, s;
    uint8_t seed[32] = { 2 };
    drbg_seed(&gen, seed);

    /* A wrong password, then the right one; a command, its output, its
     * stderr and its exit status. */
    ce_init(&s, SSH_SERVER, -1);
    ce_init(&c, SSH_CLIENT, -1);
    ssh_conn_auth_password(&c.c, WHO, (const uint8_t *)"wrong", 5);
    ce_converse(&c, &s);
    check(c.auth_failed == 1 && !c.authed && s.pw_asked == 1, "a wrong password refused");
    ssh_conn_auth_password(&c.c, WHO, (const uint8_t *)PASSWORD, strlen(PASSWORD));
    ce_converse(&c, &s);
    check(c.authed && s.authed && s.pw_asked == 2, "the right one let in");
    ssh_conn_open(&c.c, "xterm-256color", 100, 30, "uname -a");
    ce_converse(&c, &s);
    check(s.pty_cols == 100 && s.pty_rows == 30, "the terminal's size arrived");
    check(!strcmp(s.cmd, "uname -a"), "the command arrived");
    check(c.got_n == strlen("kosmos ran: uname -a\nto stderr\n") &&
          !memcmp(c.got, "kosmos ran: uname -a\nto stderr\n", c.got_n), "its output, then stderr");
    check(c.exited && c.exit_code == 3, "its exit status");
    check(c.closed_chans == 1 && s.closed_chans == 1, "the channel closed both ways");
    if (c.closed_chans != 1 || s.closed_chans != 1)
        printf("  closed: client %d, server %d\n", c.closed_chans, s.closed_chans);

    /* Twenty commands one after another: more than there are channels, so
     * each closed channel has to have been freed on both sides. */
    int all = 1;
    for (int i = 0; i < 20; i++) {
        c.exited = 0;
        ssh_conn_open(&c.c, NULL, 0, 0, "true");
        ce_converse(&c, &s);
        all &= c.exited;
    }
    check(all && c.closed_chans == 21 && s.closed_chans == 21, "twenty commands, every channel freed");

    /* 64 megabytes back, through the window, with a rekey from each side
     * in the middle. */
    c.got_n = 0;
    c.exited = 0;
    ssh_conn_open(&c.c, NULL, 0, 0, "big 67108864");
    ce_after(&s);
    ce_pass(&c, &s);
    ce_pass(&s, &c);
    ssh_rekey(&c.c.s);
    for (int round = 0; round < 3; round++) {   /* the client's exchange ends */
        ce_after(&s);
        ce_pass(&c, &s);
        ce_pass(&s, &c);
    }
    check(c.c.s.exchanges == 2 && !c.exited, "the client's rekey done while data flows");
    ssh_rekey(&s.c.s);
    ce_converse(&c, &s);
    int same = c.got_n == 67108864;
    for (size_t i = 0; same && i < c.got_n; i++)
        same = c.got[i] == (uint8_t)(i * 7);
    check(same, "64 megabytes through the window, byte for byte");
    check(c.exited && c.exit_code == 0, "and the command's end");
    check(c.c.s.exchanges == 3 && s.c.s.exchanges == 3, "two rekeys in the middle of it");
    if (c.c.s.exchanges != 3 || s.c.s.exchanges != 3)
        printf("  exchanges: client %u, server %u, got %zu\n", c.c.s.exchanges, s.c.s.exchanges, c.got_n);
    check(!c.ended && !s.ended, "nobody hung up");
    ce_free(&c);
    ce_free(&s);

    /* A key: let in when it is the one; refused when it is not; and a
     * signature made for another session refused. */
    ce_init(&s, SSH_SERVER, -1);
    ce_init(&c, SSH_CLIENT, -1);
    uint8_t kseed[32], kpub[32];
    drbg_generate(&gen, kseed, 32);
    ed25519_public(kpub, kseed);
    memcpy(s.allowed, kpub, 32);
    s.has_allowed = 1;
    uint8_t other_seed[32], other_pub[32];
    drbg_generate(&gen, other_seed, 32);
    ed25519_public(other_pub, other_seed);
    ssh_conn_auth_key(&c.c, WHO, other_seed, other_pub);
    ce_converse(&c, &s);
    check(c.auth_failed == 1 && !s.authed, "a key not let in is refused");
    ssh_conn_auth_key(&c.c, "root", kseed, kpub);
    ce_converse(&c, &s);
    check(c.auth_failed == 2 && !s.authed, "the right key under another name is refused");
    ssh_conn_auth_key(&c.c, WHO, kseed, kpub);
    ce_converse(&c, &s);
    check(c.authed && s.authed, "the key let in");
    ce_free(&c);
    ce_free(&s);

    /* A signature over another session's id: the session id is in what is
     * signed, so it does not hold here. */
    ce_init(&s, SSH_SERVER, -1);
    ce_init(&c, SSH_CLIENT, -1);
    memcpy(s.allowed, kpub, 32);
    s.has_allowed = 1;
    ce_converse(&c, &s);
    c.c.s.session_id[0] ^= 1;           /* the client signs for another session */
    ssh_conn_auth_key(&c.c, WHO, kseed, kpub);
    ce_converse(&c, &s);
    check(!s.authed && c.auth_failed == 1, "a signature for another session is refused");
    ce_free(&c);
    ce_free(&s);

    /* Six wrong passwords end it. */
    ce_init(&s, SSH_SERVER, -1);
    ce_init(&c, SSH_CLIENT, -1);
    for (int i = 0; i < 6; i++) {
        ssh_conn_auth_password(&c.c, WHO, (const uint8_t *)"nope", 4);
        ce_converse(&c, &s);
    }
    check(s.ended && !s.authed, "six wrong passwords end the connection");
    ce_free(&c);
    ce_free(&s);
}

/* OpenSSH's form of a public key: "ssh-ed25519 <base64 of the blob>". */
static void openssh_pub(const uint8_t pub[32], char *out, size_t cap)
{
    static const char b64[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    uint8_t blob[51];
    size_t n = ssh_ed25519_blob(pub, blob), o = 0;
    o += (size_t)snprintf(out, cap, "ssh-ed25519 ");
    for (size_t i = 0; i < n; i += 3) {
        uint32_t v = (uint32_t)blob[i] << 16 | (i + 1 < n ? (uint32_t)blob[i + 1] << 8 : 0) |
                     (i + 2 < n ? blob[i + 2] : 0);
        out[o++] = b64[v >> 18 & 63];
        out[o++] = b64[v >> 12 & 63];
        out[o++] = i + 1 < n ? b64[v >> 6 & 63] : '=';
        out[o++] = i + 2 < n ? b64[v & 63] : '=';
    }
    out[o] = 0;
}

/* An OpenSSH private key file holding this seed: the format of
 * PROTOCOL.key, unencrypted. */
static void openssh_private(const uint8_t seed[32], const uint8_t pub[32], const char *path)
{
    static const char b64[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    uint8_t blob[51], priv[256], all[512];
    size_t blob_n = ssh_ed25519_blob(pub, blob);
    struct ssh_wr w, k;
    ssh_wr_init(&k, priv, sizeof priv);
    ssh_put_u32(&k, 0x4b4f534d);
    ssh_put_u32(&k, 0x4b4f534d);
    ssh_put_cstr(&k, "ssh-ed25519");
    ssh_put_str(&k, pub, 32);
    uint8_t sk[64];
    memcpy(sk, seed, 32);
    memcpy(sk + 32, pub, 32);
    ssh_put_str(&k, sk, 64);
    ssh_put_cstr(&k, "test");
    for (uint8_t pad = 1; k.n % 8; pad++)
        ssh_put_u8(&k, pad);
    ssh_wr_init(&w, all, sizeof all);
    ssh_put_raw(&w, "openssh-key-v1", 15);
    ssh_put_cstr(&w, "none");
    ssh_put_cstr(&w, "none");
    ssh_put_cstr(&w, "");
    ssh_put_u32(&w, 1);
    ssh_put_str(&w, blob, blob_n);
    ssh_put_str(&w, priv, k.n);
    FILE *f = fopen(path, "w");
    fprintf(f, "-----BEGIN OPENSSH PRIVATE KEY-----\n");
    int col = 0;
    for (size_t i = 0; i < w.n; i += 3) {
        uint32_t v = (uint32_t)all[i] << 16 | (i + 1 < w.n ? (uint32_t)all[i + 1] << 8 : 0) |
                     (i + 2 < w.n ? all[i + 2] : 0);
        char q[4] = { b64[v >> 18 & 63], b64[v >> 12 & 63],
                      i + 1 < w.n ? b64[v >> 6 & 63] : '=', i + 2 < w.n ? b64[v & 63] : '=' };
        fwrite(q, 1, 4, f);
        if ((col += 4) == 70) {
            fputc('\n', f);
            col = 0;
        }
    }
    fprintf(f, "%s-----END OPENSSH PRIVATE KEY-----\n", col ? "\n" : "");
    fclose(f);
    chmod(path, 0600);
}

static int ce_pump(struct cend *e, int (*done)(struct cend *), int seconds)
{
    time_t until = time(NULL) + seconds;
    while (!done(e) && !e->ended && time(NULL) < until) {
        struct pollfd pf = { e->fd, POLLIN, 0 };
        if (poll(&pf, 1, 100) <= 0) {
            ce_after(e);
            continue;
        }
        uint8_t b[65536];
        ssize_t n = read(e->fd, b, sizeof b);
        if (n <= 0)
            break;
        ssh_conn_input(&e->c, b, (size_t)n);
        ce_after(e);
    }
    return done(e);
}

static int never(struct cend *e)
{
    (void)e;
    return 0;
}

/* The Mac's ssh against the kit's server: `ssh -i key cmd`, and with a
 * password through SSH_ASKPASS; its stdout, stderr and exit status. */
static int openssh_run(const char *how, const char *cmd, char *out, size_t cap, int *status,
                       struct cend *s)
{
    int port, lfd = listen_on(&port);
    char line[2048], file[300];
    snprintf(file, sizeof file, "%s/run.out", dir);
    snprintf(line, sizeof line,
             "/usr/bin/ssh -F none -p %d -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "
             "-o ConnectTimeout=20 -o KexAlgorithms=curve25519-sha256 %s %s@127.0.0.1 '%s' "
             "> %s 2>&1", port, how, WHO, cmd, file);
    pid_t pid = fork();
    if (pid == 0) {
        execl("/bin/sh", "sh", "-c", line, (char *)NULL);
        _exit(127);
    }
    int fd = accept(lfd, NULL, NULL);
    struct cend keep = *s;
    ce_init(s, SSH_SERVER, fd);
    memcpy(s->seed, keep.seed, 32);
    memcpy(s->pub, keep.pub, 32);
    memcpy(s->allowed, keep.allowed, 32);
    s->has_allowed = keep.has_allowed;
    memcpy(s->c.s.host_pub, s->pub, 32);
    ce_pump(s, never, 60);
    int st = 0;
    waitpid(pid, &st, 0);
    *status = WIFEXITED(st) ? WEXITSTATUS(st) : -1;
    close(fd);
    close(lfd);
    FILE *f = fopen(file, "r");
    size_t n = f ? fread(out, 1, cap - 1, f) : 0;
    out[n] = 0;
    if (f)
        fclose(f);
    return 0;
}

static void conn_openssh_client(void)
{
    static struct cend s;
    char out[8192], key[300], askpass[300], how[900];
    int status;
    memset(&s, 0, sizeof s);
    drbg_generate(&gen, s.seed, 32);
    ed25519_public(s.pub, s.seed);

    /* A key of the test's own, written as OpenSSH writes one. */
    uint8_t kseed[32], kpub[32];
    drbg_generate(&gen, kseed, 32);
    ed25519_public(kpub, kseed);
    snprintf(key, sizeof key, "%s/id_test", dir);
    openssh_private(kseed, kpub, key);
    memcpy(s.allowed, kpub, 32);
    s.has_allowed = 1;

    snprintf(how, sizeof how, "-i %s -o IdentitiesOnly=yes -o BatchMode=yes "
             "-o PreferredAuthentications=publickey", key);
    openssh_run(how, "echo hello", out, sizeof out, &status, &s);
    check(strstr(out, "kosmos ran: echo hello\n") != NULL, "ssh -i: the command's output");
    check(strstr(out, "to stderr\n") != NULL, "ssh -i: its stderr");
    check(status == 3, "ssh -i: its exit status, 3");
    if (status != 3)
        printf("  ssh said: %s\n", out);

    /* A password, typed by SSH_ASKPASS. */
    snprintf(askpass, sizeof askpass, "%s/askpass", dir);
    FILE *f = fopen(askpass, "w");
    fprintf(f, "#!/bin/sh\necho '%s'\n", PASSWORD);
    fclose(f);
    chmod(askpass, 0700);
    setenv("SSH_ASKPASS", askpass, 1);
    setenv("SSH_ASKPASS_REQUIRE", "force", 1);
    setenv("DISPLAY", ":0", 1);
    snprintf(how, sizeof how, "-o PreferredAuthentications=password -o PubkeyAuthentication=no "
             "-o NumberOfPasswordPrompts=1");
    openssh_run(how, "id", out, sizeof out, &status, &s);
    check(strstr(out, "kosmos ran: id\n") != NULL && status == 3, "ssh: a password let in");

    /* A wrong one. */
    f = fopen(askpass, "w");
    fprintf(f, "#!/bin/sh\necho 'not it'\n");
    fclose(f);
    openssh_run(how, "id", out, sizeof out, &status, &s);
    check(status == 255 && strstr(out, "Permission denied") != NULL, "ssh: a wrong one refused");
    unsetenv("SSH_ASKPASS");
    unsetenv("SSH_ASKPASS_REQUIRE");

    /* Sixteen megabytes back, with OpenSSH rekeying every megabyte. */
    snprintf(how, sizeof how, "-i %s -o IdentitiesOnly=yes -o BatchMode=yes "
             "-o PreferredAuthentications=publickey -o RekeyLimit=1M", key);
    char cmd[400];
    snprintf(cmd, sizeof cmd, "big 16777216");
    int port, lfd = listen_on(&port);
    char line[2048], file[300];
    snprintf(file, sizeof file, "%s/big.out", dir);
    snprintf(line, sizeof line,
             "/usr/bin/ssh -F none -p %d -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "
             "%s %s@127.0.0.1 '%s' > %s 2>/dev/null", port, how, WHO, cmd, file);
    pid_t pid = fork();
    if (pid == 0) {
        execl("/bin/sh", "sh", "-c", line, (char *)NULL);
        _exit(127);
    }
    int fd = accept(lfd, NULL, NULL);
    struct cend keep = s;
    ce_init(&s, SSH_SERVER, fd);
    memcpy(s.seed, keep.seed, 32);
    memcpy(s.pub, keep.pub, 32);
    memcpy(s.allowed, keep.allowed, 32);
    s.has_allowed = 1;
    memcpy(s.c.s.host_pub, s.pub, 32);
    ce_pump(&s, never, 120);
    int st;
    waitpid(pid, &st, 0);
    close(fd);
    close(lfd);
    f = fopen(file, "r");
    size_t n = 0;
    int same = 1;
    for (int ch; f && (ch = fgetc(f)) != EOF; n++)
        if ((uint8_t)ch != (uint8_t)(n * 7))
            same = 0;
    if (f)
        fclose(f);
    check(n == 16777216 && same, "ssh: sixteen megabytes, byte for byte");
    check(s.c.s.exchanges >= 4, "ssh: rekeyed by OpenSSH as it went");
    if (s.c.s.exchanges < 4)
        printf("  exchanges %u, %zu bytes\n", s.c.s.exchanges, n);
    free(s.got);
}

/* ---- T1: SFTP's client half, against the Mac's own sftp-server ---------- */

/*
 * One SFTP conversation, run over either of two things: the two pipes of
 * `/usr/libexec/sftp-server` spawned here as this user - SFTP alone, no
 * SSH, no network and no password - or a channel of a kit connection to
 * the Mac's sshd, through `subsystem sftp`. The checks are written once
 * and run on whichever it is.
 */
struct sside {
    struct sftpc c;
    uint8_t buf[SFTPC_BUF_MIN];
    int to, from;               /* the pipes, or -1 */
    pid_t pid;
    size_t chunk;               /* the most read from the pipe at once */
    struct cend *ce;            /* or the connection, and its channel */
    uint8_t *q;                 /* what the channel's window has not taken */
    size_t q_n, q_cap;
    /* The reply waited for. */
    long want;
    int got;
    struct sftpc_reply r;
    char msg[256];
    uint8_t handle[SFTPC_HANDLE_MAX];
    size_t handle_n;
    char names[600][128];
    int count;
    int ready, ended, ended_err;
    int job_done, job_err;
    size_t job_n;
    unsigned peak;              /* the most requests in flight at once */
};

static void ss_flush(struct sside *ss)
{
    size_t at = 0;
    while (at < ss->q_n) {
        long took = ssh_conn_write(&ss->ce->c, (uint32_t)ss->ce->sftp_chan, ss->q + at,
                                   ss->q_n - at, 0);
        if (took <= 0)
            break;
        at += (size_t)took;
    }
    memmove(ss->q, ss->q + at, ss->q_n - at);
    ss->q_n -= at;
}

static void ss_send(void *ctx, const uint8_t *b, size_t n)
{
    struct sside *ss = ctx;
    if (ss->c.busy > ss->peak)
        ss->peak = ss->c.busy;
    if (ss->to >= 0) {
        while (n) {
            ssize_t w = write(ss->to, b, n);
            if (w <= 0) {
                if (errno == EINTR)
                    continue;
                return;
            }
            b += w;
            n -= (size_t)w;
        }
        return;
    }
    if (!ss->q_n) {
        long took = ssh_conn_write(&ss->ce->c, (uint32_t)ss->ce->sftp_chan, b, n, 0);
        if (took > 0) {
            b += took;
            n -= (size_t)took;
        }
    }
    if (n) {
        if (ss->q_cap - ss->q_n < n) {
            ss->q_cap = (ss->q_n + n) * 2;
            ss->q = realloc(ss->q, ss->q_cap);
        }
        memcpy(ss->q + ss->q_n, b, n);
        ss->q_n += n;
    }
}

/* What the channel takes now without a copy: its window, less the queue. */
static size_t ss_room(void *ctx)
{
    struct sside *ss = ctx;
    if (ss->to >= 0)
        return (size_t)-1;
    if (ss->q_n)
        return 0;
    return ssh_conn_room(&ss->ce->c, (uint32_t)ss->ce->sftp_chan);
}

static void ss_reply(void *ctx, const struct sftpc_reply *r)
{
    struct sside *ss = ctx;
    if (r->req == SFTP_VERSION) {
        ss->ready = 1;
        return;
    }
    if (r->req == 0) {
        ss->ended = 1;
        ss->ended_err = r->err;
        return;
    }
    if (r->job) {
        ss->job_done = 1;
        ss->job_err = r->err;
        ss->job_n = r->data_n;
        return;
    }
    if ((long)r->id != ss->want)
        return;
    ss->got = 1;
    ss->r = *r;
    snprintf(ss->msg, sizeof ss->msg, "%.*s", (int)r->msg_n, r->msg ? r->msg : "");
    ss->handle_n = r->handle_n;
    if (r->handle_n)
        memcpy(ss->handle, r->handle, r->handle_n);
    struct sftpc_names it = r->names;
    struct sftpc_entry e = { 0 };
    while (ss->count < 600 && sftpc_names_next(&it, &e))
        snprintf(ss->names[ss->count++], 128, "%.*s", (int)e.name_n, e.name);
    if (r->count == 1 && ss->count == 1)
        ss->r.attrs = e.attrs;
}

static void ss_opened(struct sside *ss)
{
    sftpc_init(&ss->c, ss->buf, sizeof ss->buf, ss_send, ss_room, ss_reply, ss);
}

static void ss_data(struct sside *ss, const uint8_t *d, size_t n)
{
    sftpc_input(&ss->c, d, n);
}

static void ss_writable(struct sside *ss)
{
    ss_flush(ss);
    sftpc_resume(&ss->c);
}

/* Bytes moved until `*flag` is set, the far end has gone or the time is up. */
static int ss_wait(struct sside *ss, int *flag, int seconds)
{
    time_t until = time(NULL) + seconds;
    while (!*flag && !ss->ended && time(NULL) < until) {
        int fd = ss->to >= 0 ? ss->from : ss->ce->fd;
        struct pollfd pf = { fd, POLLIN, 0 };
        if (poll(&pf, 1, 100) <= 0)
            continue;
        static uint8_t b[65536];
        size_t most = ss->to >= 0 && ss->chunk ? ss->chunk : sizeof b;
        ssize_t n = read(fd, b, most);
        if (n <= 0) {
            sftpc_end(&ss->c, "the far end went away");
            break;
        }
        if (ss->to >= 0) {
            sftpc_input(&ss->c, b, (size_t)n);
        } else {
            ssh_conn_input(&ss->ce->c, b, (size_t)n);
            ss_flush(ss);
            ce_after(ss->ce);
        }
    }
    return *flag;
}

/* A request made and its answer waited for: SFTPC_OK or the error. */
static int ss_ask(struct sside *ss, long id)
{
    if (id < 0)
        return (int)id;
    ss->want = id;
    ss->got = 0;
    ss->count = 0;
    ss->msg[0] = 0;
    if (!ss_wait(ss, &ss->got, 30))
        return SFTPC_ENDED;
    return ss->r.err;
}

static int ss_job(struct sside *ss, int begun)
{
    if (begun)
        return begun;
    if (!ss_wait(ss, &ss->job_done, 60))
        return SFTPC_ENDED;
    ss->job_done = 0;
    return ss->job_err;
}

#define P(s) (s), strlen(s)

/* The checks, on either transport. `big` is the file's size. */
static void sftp_checks(struct sside *ss, const char *how, size_t big, int full)
{
    char what[200], home[1024], path[1200], path2[1200], sub[1200];
    struct sftpc *c = &ss->c;
#define CHECK(ok, s) do { snprintf(what, sizeof what, "%s: %s", how, s); check((ok), what); } while (0)

    CHECK(ss_wait(ss, &ss->ready, 20), "VERSION, and ready");
    if (!ss->ready)
        return;
    CHECK(c->version == 3, "version 3");
    CHECK(c->ext & SFTPC_EXT_POSIX_RENAME, "posix-rename@openssh.com offered");
    CHECK(c->ext & SFTPC_EXT_LIMITS, "limits@openssh.com offered");
    CHECK(c->lim_read >= 32768 && c->lim_write >= 32768 && c->lim_packet > c->lim_read,
          "the limits read");
    CHECK(c->io_read > SFTPC_IO_DEFAULT && c->io_read <= c->lim_read &&
          c->io_write <= c->lim_write, "reads and writes as large as the server takes");
    printf("  %s: limits packet %llu, read %llu, write %llu, handles %llu; reads of %u\n", how,
           (unsigned long long)c->lim_packet, (unsigned long long)c->lim_read,
           (unsigned long long)c->lim_write, (unsigned long long)c->lim_handles, c->io_read);

    /* Where the server calls home; the test's folder as the server says it. */
    CHECK(ss_ask(ss, sftpc_realpath(c, P("."), NULL)) == SFTPC_OK && ss->count == 1 &&
          ss->names[0][0] == '/', "REALPATH . is a path");
    CHECK(ss_ask(ss, sftpc_realpath(c, P(dir), NULL)) == SFTPC_OK && ss->count == 1,
          "REALPATH of the test's folder");
    snprintf(home, sizeof home, "%s", ss->names[0]);
    snprintf(sub, sizeof sub, "%s/sftp-%s", home, ss->to >= 0 ? "pipe" : "ssh");
    snprintf(path, sizeof path, "%s/file.bin", sub);
    snprintf(path2, sizeof path2, "%s/moved.bin", sub);

    struct sftpc_attrs dirmode = { SFTPC_ATTR_PERMISSIONS, 0, 0, 0, 0755, 0, 0 };
    CHECK(ss_ask(ss, sftpc_mkdir(c, P(sub), &dirmode, NULL)) == SFTPC_OK, "MKDIR");
    CHECK(ss_ask(ss, sftpc_mkdir(c, P(sub), &dirmode, NULL)) == SFTPC_FAILED,
          "MKDIR of what is there refused, as FAILED");

    /* A file of every byte value, written from one buffer, many WRITEs in
     * flight; read back into another, many READs in flight. */
    uint8_t *out = malloc(big), *back = malloc(big + 65536);
    for (size_t i = 0; i < big; i++)
        out[i] = (uint8_t)(i * 7 + (i >> 9) * 13 + (i >> 17));
    struct sftpc_attrs mode = { SFTPC_ATTR_PERMISSIONS, 0, 0, 0, 0644, 0, 0 };
    CHECK(ss_ask(ss, sftpc_open(c, P(path), SFTP_FXF_WRITE | SFTP_FXF_CREAT | SFTP_FXF_TRUNC,
                                &mode, NULL)) == SFTPC_OK && ss->handle_n > 0, "OPEN to write");
    uint8_t h[SFTPC_HANDLE_MAX];
    size_t hn = ss->handle_n;
    memcpy(h, ss->handle, hn);
    struct sftpc_job job;
    ss->peak = 0;
    CHECK(ss_job(ss, sftpc_put(c, &job, h, hn, 0, out, big, NULL)) == SFTPC_OK &&
          ss->job_n == big, "the file written, whole");
    unsigned wpeak = ss->peak;
    CHECK(wpeak > 1, "WRITEs in flight together");
    CHECK(ss_ask(ss, sftpc_close(c, h, hn, NULL)) == SFTPC_OK, "CLOSE");

    CHECK(ss_ask(ss, sftpc_stat(c, P(path), 0, NULL)) == SFTPC_OK &&
          (ss->r.attrs.flags & SFTPC_ATTR_SIZE) && ss->r.attrs.size == big, "STAT: its size");
    CHECK((ss->r.attrs.permissions & 0170000) == 0100000, "STAT: a regular file");
    struct stat st;
    char local[400];
    snprintf(local, sizeof local, "%s/sftp-%s/file.bin", dir, ss->to >= 0 ? "pipe" : "ssh");
    CHECK(stat(local, &st) == 0 && (size_t)st.st_size == big, "the Mac sees the file's size");

    CHECK(ss_ask(ss, sftpc_open(c, P(path), SFTP_FXF_READ, NULL, NULL)) == SFTPC_OK,
          "OPEN to read");
    hn = ss->handle_n;
    memcpy(h, ss->handle, hn);
    memset(back, 0xa5, big + 65536);
    ss->peak = 0;
    /* Asked for more than there is: the run ends at EOF, where it is. */
    CHECK(ss_job(ss, sftpc_fetch(c, &job, h, hn, 0, back, big + 65536, NULL)) == SFTPC_OK,
          "the file read back");
    unsigned rpeak = ss->peak;
    CHECK(ss->job_n == big, "read to its end, and EOF met there");
    CHECK(memcmp(out, back, big) == 0, "every byte the same");
    CHECK(back[big] == 0xa5, "nothing past the end written");
    CHECK(rpeak > 1, "READs in flight together");
    printf("  %s: %zu bytes, %u WRITEs and %u READs in flight at most\n", how, big, wpeak, rpeak);

    if (full) {
        /* A run from the middle, and the bytes handed over a few at a time,
         * as a socket may cut them: one at a time, then seven. */
        size_t sizes[] = { 1, 7 };
        for (int k = 0; k < 2; k++) {
            ss->chunk = sizes[k];
            memset(back, 0, 70000);
            CHECK(ss_job(ss, sftpc_fetch(c, &job, h, hn, 12345, back, 70000, NULL)) == SFTPC_OK
                  && ss->job_n == 70000 && memcmp(back, out + 12345, 70000) == 0,
                  sizes[k] == 1 ? "a run read a byte at a time" : "a run read seven at a time");
        }
        ss->chunk = 0;
        /* One READ alone, past the end: EOF. */
        CHECK(ss_ask(ss, sftpc_read(c, h, hn, big + 10, back, 100, NULL)) == SFTPC_EOF,
              "a READ past the end: EOF");
        CHECK(ss_ask(ss, sftpc_read(c, h, hn, big - 10, back, 100, NULL)) == SFTPC_OK &&
              ss->r.data_n == 10 && memcmp(back, out + big - 10, 10) == 0,
              "a READ over the end: what there is");
        CHECK(ss_ask(ss, sftpc_fstat(c, h, hn, NULL)) == SFTPC_OK && ss->r.attrs.size == big,
              "FSTAT");
        CHECK(sftpc_read(c, h, hn, 0, back, c->io_read + 1, NULL) == SFTPC_TOO_LONG,
              "a READ larger than the server takes, refused here");
    }
    CHECK(ss_ask(ss, sftpc_close(c, h, hn, NULL)) == SFTPC_OK, "CLOSE");

    /* SETSTAT: the date, as Transfer keeps a file's. */
    struct sftpc_attrs when = { SFTPC_ATTR_ACMODTIME, 0, 0, 0, 0, 1000000000u, 1234567890u };
    CHECK(ss_ask(ss, sftpc_setstat(c, P(path), &when, NULL)) == SFTPC_OK, "SETSTAT a date");
    CHECK(ss_ask(ss, sftpc_stat(c, P(path), 1, NULL)) == SFTPC_OK &&
          (ss->r.attrs.flags & SFTPC_ATTR_ACMODTIME) && ss->r.attrs.mtime == 1234567890u,
          "LSTAT: the date kept");

    /* The folder listed: OPENDIR, READDIR until EOF. */
    CHECK(ss_ask(ss, sftpc_opendir(c, P(sub), NULL)) == SFTPC_OK, "OPENDIR");
    hn = ss->handle_n;
    memcpy(h, ss->handle, hn);
    int seen = 0, rounds = 0, e;
    while ((e = ss_ask(ss, sftpc_readdir(c, h, hn, NULL))) == SFTPC_OK && rounds++ < 100)
        for (int i = 0; i < ss->count; i++)
            seen += strcmp(ss->names[i], "file.bin") == 0;
    CHECK(e == SFTPC_EOF, "READDIR to its end");
    CHECK(seen == 1, "the file in its folder's listing");
    CHECK(ss_ask(ss, sftpc_close(c, h, hn, NULL)) == SFTPC_OK, "CLOSE the folder");

    /* Renamed; a plain RENAME onto a file refused; posix-rename replaces. */
    CHECK(ss_ask(ss, sftpc_rename(c, P(path), P(path2), 0, NULL)) == SFTPC_OK, "RENAME");
    CHECK(ss_ask(ss, sftpc_stat(c, P(path), 0, NULL)) == SFTPC_NOT_FOUND,
          "the old name gone: NOT_FOUND");
    CHECK(ss_ask(ss, sftpc_open(c, P(path), SFTP_FXF_WRITE | SFTP_FXF_CREAT, &mode, NULL))
          == SFTPC_OK, "a second file");
    CHECK(ss_ask(ss, sftpc_close(c, ss->handle, ss->handle_n, NULL)) == SFTPC_OK, "CLOSE it");
    CHECK(ss_ask(ss, sftpc_rename(c, P(path), P(path2), 0, NULL)) == SFTPC_FAILED,
          "RENAME onto a file refused");
    CHECK(ss_ask(ss, sftpc_rename(c, P(path), P(path2), 1, NULL)) == SFTPC_OK,
          "posix-rename onto it");
    CHECK(ss_ask(ss, sftpc_stat(c, P(path2), 0, NULL)) == SFTPC_OK && ss->r.attrs.size == 0,
          "and it was replaced");

    /* Refusals, each mapped to its error. */
    char missing[1300];
    snprintf(missing, sizeof missing, "%s/no-such-file", sub);
    CHECK(ss_ask(ss, sftpc_open(c, P(missing), SFTP_FXF_READ, NULL, NULL)) == SFTPC_NOT_FOUND,
          "OPEN of a missing file: NOT_FOUND");
    CHECK(ss->msg[0] != 0, "with the server's line");
    CHECK(ss_ask(ss, sftpc_remove(c, P(missing), NULL)) == SFTPC_NOT_FOUND,
          "REMOVE of a missing file: NOT_FOUND");
    CHECK(ss_ask(ss, sftpc_rmdir(c, P(sub), NULL)) == SFTPC_FAILED,
          "RMDIR of a folder with a file in it refused");
    CHECK(ss_ask(ss, sftpc_open(c, P("/private/etc/master.passwd"), SFTP_FXF_READ, NULL, NULL))
          == SFTPC_DENIED, "OPEN of a file this user may not read: DENIED");

    CHECK(ss_ask(ss, sftpc_remove(c, P(path2), NULL)) == SFTPC_OK, "REMOVE");
    CHECK(ss_ask(ss, sftpc_rmdir(c, P(sub), NULL)) == SFTPC_OK, "RMDIR");
    CHECK(ss_ask(ss, sftpc_stat(c, P(sub), 0, NULL)) == SFTPC_NOT_FOUND, "and it is gone");
    CHECK(!ss->ended, "the conversation still going");
    free(out);
    free(back);
#undef CHECK
}

/* The Mac's sftp-server, spawned over two pipes. */
static void sftp_pipes(void)
{
    static struct sside ss;
    int in[2], out[2];
    memset(&ss, 0, sizeof ss);
    if (pipe(in) || pipe(out)) {
        check(0, "pipes for sftp-server");
        return;
    }
    pid_t pid = fork();
    if (pid == 0) {
        dup2(in[0], 0);
        dup2(out[1], 1);
        int null = open("/dev/null", O_WRONLY);
        dup2(null, 2);
        close(in[1]);
        close(out[0]);
        if (chdir(dir) != 0)
            _exit(126);
        execl("/usr/libexec/sftp-server", "sftp-server", (char *)NULL);
        _exit(127);
    }
    close(in[0]);
    close(out[1]);
    ss.to = in[1];
    ss.from = out[0];
    ss.pid = pid;
    ss_opened(&ss);
    sftp_checks(&ss, "sftp-server", 3u * 1024 * 1024 + 12345, 1);
    close(ss.to);
    close(ss.from);
    int st;
    waitpid(pid, &st, 0);
    check(WIFEXITED(st) && WEXITSTATUS(st) == 0, "sftp-server: ended cleanly when its input closed");
}

/* The client fed what no server should send: each must end the
 * conversation, and answer what was in flight. */
static uint8_t fake_buf[SFTPC_BUF_MIN];
static int fake_ended, fake_err, fake_answered, fake_answer_err;

static void fake_send(void *ctx, const uint8_t *b, size_t n)
{
    (void)ctx;
    (void)b;
    (void)n;
}

static void fake_reply(void *ctx, const struct sftpc_reply *r)
{
    (void)ctx;
    if (r->req == 0) {
        fake_ended = 1;
        fake_err = r->err;
    } else if (r->req != SFTP_VERSION) {
        fake_answered++;
        fake_answer_err = r->err;
    }
}

static void fake_server(const uint8_t *bytes, size_t n, int ask_first, const char *what)
{
    static struct sftpc c;
    static const uint8_t version[] = { 0, 0, 0, 5, SFTP_VERSION, 0, 0, 0, 3 };
    static uint8_t dst[64];
    fake_ended = fake_err = fake_answered = fake_answer_err = 0;
    sftpc_init(&c, fake_buf, sizeof fake_buf, fake_send, NULL, fake_reply, NULL);
    sftpc_input(&c, version, sizeof version);
    if (ask_first)
        (void)sftpc_read(&c, (const uint8_t *)"h", 1, 0, dst, 16, NULL);   /* id 1 */
    int r = sftpc_input(&c, bytes, n);
    char line[200];
    snprintf(line, sizeof line, "refused: %s", what);
    check(r == -1 && fake_ended && fake_err == SFTPC_PROTOCOL &&
          (!ask_first || (fake_answered == 1 && fake_answer_err == SFTPC_ENDED)), line);
    check(sftpc_stat(&c, P("/"), 0, NULL) == SFTPC_ENDED, "and nothing asked after it");
}

static void sftp_refusals(void)
{
    /* DATA longer than the READ asked (16): a write past its buffer. */
    static const uint8_t longer[] = { 0, 0, 0, 9 + 17, SFTP_DATA, 0, 0, 0, 1, 0, 0, 0, 17,
                                      1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17 };
    fake_server(longer, sizeof longer, 1, "DATA longer than its READ");
    /* DATA whose length disagrees with its packet's. */
    static const uint8_t disagree[] = { 0, 0, 0, 9 + 8, SFTP_DATA, 0, 0, 0, 1, 0, 0, 0, 4 };
    fake_server(disagree, sizeof disagree, 1, "DATA's length not its packet's");
    /* An answer to an id never used. */
    static const uint8_t stray[] = { 0, 0, 0, 13, SFTP_STATUS, 0, 0, 0, 77, 0, 0, 0, 0,
                                     0, 0, 0, 0 };
    fake_server(stray, sizeof stray, 1, "an answer to nothing asked");
    /* A reply larger than the client's buffer. */
    static const uint8_t huge[] = { 0x7f, 0xff, 0xff, 0xff, SFTP_NAME, 0, 0, 0, 1 };
    fake_server(huge, sizeof huge, 1, "a reply of two gigabytes");
    /* A handle past 256 bytes, to an OPEN. */
    static struct sftpc c;
    static const uint8_t version[] = { 0, 0, 0, 5, SFTP_VERSION, 0, 0, 0, 3 };
    uint8_t handle[4 + 1 + 4 + 4 + 300] = { 0, 0, 0, 0, SFTP_HANDLE, 0, 0, 0, 1, 0, 0, 1, 44 };
    handle[2] = (uint8_t)((9 + 300) >> 8);
    handle[3] = (uint8_t)(9 + 300);
    fake_ended = 0;
    sftpc_init(&c, fake_buf, sizeof fake_buf, fake_send, NULL, fake_reply, NULL);
    sftpc_input(&c, version, sizeof version);
    (void)sftpc_open(&c, P("/x"), SFTP_FXF_READ, NULL, NULL);
    check(sftpc_input(&c, handle, sizeof handle) == -1 && fake_err == SFTPC_PROTOCOL,
          "refused: a handle of 300 bytes");
    /* A NAME claiming more entries than its bytes hold. */
    static const uint8_t names[] = { 0, 0, 0, 13, SFTP_NAME, 0, 0, 0, 1, 0x10, 0, 0, 0,
                                     0, 0, 0, 0 };
    sftpc_init(&c, fake_buf, sizeof fake_buf, fake_send, NULL, fake_reply, NULL);
    sftpc_input(&c, version, sizeof version);
    (void)sftpc_realpath(&c, P("."), NULL);
    check(sftpc_input(&c, names, sizeof names) == -1 && fake_err == SFTPC_PROTOCOL,
          "refused: a NAME of 268 million entries in four bytes");
    /* A version other than 3. */
    static const uint8_t v6[] = { 0, 0, 0, 5, SFTP_VERSION, 0, 0, 0, 6 };
    sftpc_init(&c, fake_buf, sizeof fake_buf, fake_send, NULL, fake_reply, NULL);
    check(sftpc_input(&c, v6, sizeof v6) == -1 && fake_err == SFTPC_PROTOCOL,
          "refused: a server speaking version 6");
    /* The control: the same bytes well formed are taken. */
    static const uint8_t fine[] = { 0, 0, 0, 9 + 16, SFTP_DATA, 0, 0, 0, 1, 0, 0, 0, 16,
                                    1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16 };
    static uint8_t dst[64];
    fake_ended = fake_answered = 0;
    sftpc_init(&c, fake_buf, sizeof fake_buf, fake_send, NULL, fake_reply, NULL);
    sftpc_input(&c, version, sizeof version);
    (void)sftpc_read(&c, (const uint8_t *)"h", 1, 0, dst, 16, NULL);
    check(sftpc_input(&c, fine, sizeof fine) == 0 && !fake_ended && fake_answered == 1 &&
          fake_answer_err == SFTPC_OK && dst[15] == 16 && dst[16] == 0,
          "control: a well-formed DATA is taken, into its READ's place and no further");
}

/* Over the kit's own connection to the Mac's sshd: `subsystem sftp`. */
static void sftp_over_ssh(struct cend *ce)
{
    static struct sside ss;
    memset(&ss, 0, sizeof ss);
    ss.to = ss.from = -1;
    ss.ce = ce;
    ce->sftp = &ss;
    ce->sftp_chan = ssh_conn_open_subsystem(&ce->c, "sftp");
    check(ce->sftp_chan >= 0, "sshd: a channel for the sftp subsystem");
    if (ce->sftp_chan < 0)
        return;
    sftp_checks(&ss, "sshd sftp", 2u * 1024 * 1024 + 777, 0);
    ce->sftp = NULL;
    free(ss.q);
}

static int c_authed(struct cend *e) { return e->authed || e->auth_failed; }
static int c_exited(struct cend *e) { return e->closed_chans > 0; }

/* ---- T2: a signer, keepalive, a terminal fed (`docs/sshclient.md`) -------- */

static const uint8_t *signer_seed, *signer_pub;
static int signer_calls;
static size_t signer_len;

/* The keyring's part, played here: signs what it is handed with a key the
 * connection never sees. `ctx` non-NULL: it refuses. */
static int test_signer(void *ctx, const uint8_t *data, size_t n, uint8_t sig[64])
{
    signer_calls++;
    signer_len = n;
    if (ctx)
        return -1;
    ed25519_sign(sig, data, n, signer_seed, signer_pub);
    return 0;
}

static int connect_port(int port)
{
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in a = { 0 };
    a.sin_family = AF_INET;
    a.sin_port = htons((uint16_t)port);
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (connect(fd, (struct sockaddr *)&a, sizeof a)) {
        close(fd);
        return -1;
    }
    return fd;
}

static int c_keepalives_answered(struct cend *e) { return e->c.keepalive_out == 0; }

static void signer_openssh(int port, const char *me)
{
    static struct cend c;
    int fd = connect_port(port);
    if (fd < 0) {
        check(0, "sshd took a second connection");
        return;
    }
    ce_init(&c, SSH_CLIENT, fd);
    check(ssh_conn_keepalive(&c.c) == 0 && c.c.keepalive_out == 0,
          "a keepalive before signing in: not sent");
    signer_calls = 0;
    ssh_conn_auth_signer(&c.c, me, signer_pub, test_signer, NULL);
    check(ce_pump(&c, c_authed, 20) && c.authed, "sshd: the key let in through a signer");
    check(signer_calls == 1 && signer_len > 32 + 64 && signer_len < 512,
          "the signer asked once, for RFC 4252's part");
    check(memcmp(c.c.key_seed, (uint8_t[32]){ 0 }, 32) == 0,
          "no private half was ever in the connection");

    /* Three keepalives, three answers; OpenSSH answers each with FAILURE. */
    check(ssh_conn_keepalive(&c.c) == 0, "a keepalive sent");
    check(ssh_conn_keepalive(&c.c) == 1 && ssh_conn_keepalive(&c.c) == 2,
          "two more, the earlier ones counted as unanswered");
    check(ce_pump(&c, c_keepalives_answered, 20), "sshd answered all three");
    check(!c.ended, "and the connection is still up");

    /* 64 megabytes of a session's output, fed straight to a terminal of
     * 24 by 80 with 2000 rows of scrollback, as `s:bind` feeds the VT Kit. */
    size_t bytes = vt_memsize_lines(24, 80, 2000);
    void *mem = malloc(bytes);
    static struct vt t;
    vt_init_lines(&t, mem, bytes, 24, 80, 24, 80, 2000);
    c.vt = &t;
    c.fed = 0;
    c.closed_chans = 0;
    c.exited = 0;
    const unsigned lines = 4473924;     /* 15 bytes each: 67,108,860 */
    char cmd[200];
    snprintf(cmd, sizeof cmd, "perl -e 'printf \"line %%08d\\r\\n\", $_ for 1..%u'", lines);
    struct timespec t0, t1;
    clock_gettime(CLOCK_MONOTONIC, &t0);
    ssh_conn_open(&c.c, NULL, 0, 0, cmd);
    check(ce_pump(&c, c_exited, 120), "sshd: 64 megabytes, and the channel closed");
    clock_gettime(CLOCK_MONOTONIC, &t1);
    double secs = (double)(t1.tv_sec - t0.tv_sec) + (double)(t1.tv_nsec - t0.tv_nsec) / 1e9;
    check(c.fed == (size_t)lines * 15 && c.exit_code == 0, "every byte reached the terminal");
    char want[32];
    snprintf(want, sizeof want, "line %08u", lines);
    const struct vt_cell *row = vt_row(&t, 22);
    int same = 1;
    for (int i = 0; want[i]; i++)
        same &= row[i].ch == (uint32_t)(unsigned char)want[i];
    check(same, "the last line on the screen, above the cursor");
    snprintf(want, sizeof want, "line %08u", lines - 23);
    row = vt_line(&t, -1);
    same = 1;
    for (int i = 0; want[i]; i++)
        same &= row[i].ch == (uint32_t)(unsigned char)want[i];
    check(same && vt_scrollback(&t) == 2000 && t.sb_pushed == lines - 23,
          "the newest line in the scrollback, and 2000 kept");
    printf("  64 MB into a terminal in %.2f s, %u exchanges\n", secs, c.c.s.exchanges);
    c.vt = NULL;
    free(mem);
    ssh_disconnect(&c.c.s, SSH_DISCONNECT_BY_APPLICATION, "done");
    close(fd);

    /* The control: a signer that refuses. Nothing is sent, and the sign-in
     * is refused here - the connection is not signed in. */
    static struct cend d;
    fd = connect_port(port);
    if (fd < 0) {
        check(0, "sshd took a third connection");
        return;
    }
    ce_init(&d, SSH_CLIENT, fd);
    signer_calls = 0;
    ssh_conn_auth_signer(&d.c, me, signer_pub, test_signer, (void *)1);
    check(ce_pump(&d, c_authed, 20) && !d.authed && d.auth_failed == 1 && signer_calls == 1,
          "control: a signer that refuses is a sign-in refused");
    ssh_disconnect(&d.c.s, SSH_DISCONNECT_BY_APPLICATION, "done");
    close(fd);
    free(c.got);
    free(d.got);
}

/* The kit's client against the Mac's sshd: the key let in through an
 * authorized_keys of the test's own, a command run by this user's shell. */
static void conn_openssh_server(void)
{
    static struct cend c;
    char cfg[300], key[300], cmd[1400], log[300], ak[300];
    const char *me = getenv("USER");
    if (!me)
        me = "nobody";
    snprintf(key, sizeof key, "%s/host2_ed25519", dir);
    snprintf(cfg, sizeof cfg, "%s/sshd2_config", dir);
    snprintf(log, sizeof log, "%s/sshd2.log", dir);
    snprintf(ak, sizeof ak, "%s/authorized_keys", dir);
    snprintf(cmd, sizeof cmd, "/usr/bin/ssh-keygen -q -t ed25519 -N '' -f %s", key);
    run(cmd);
    uint8_t kseed[32], kpub[32];
    drbg_generate(&gen, kseed, 32);
    ed25519_public(kpub, kseed);
    char line[200];
    openssh_pub(kpub, line, sizeof line);
    FILE *f = fopen(ak, "w");
    fprintf(f, "%s kosmos-test\n", line);
    fclose(f);
    int port, probe = listen_on(&port);
    close(probe);
    f = fopen(cfg, "w");
    fprintf(f, "Port %d\nListenAddress 127.0.0.1\nHostKey %s\nPidFile %s/sshd2.pid\n"
               "UsePAM no\nStrictModes no\nAuthorizedKeysFile %s\nPasswordAuthentication no\n"
               "KbdInteractiveAuthentication no\nLogLevel DEBUG1\nRekeyLimit 1M\n"
               "Subsystem sftp /usr/libexec/sftp-server\n",
            port, key, dir, ak);
    fclose(f);
    snprintf(cmd, sizeof cmd, "exec /usr/sbin/sshd -D -e -f %s > %s 2>&1", cfg, log);
    pid_t pid = fork();
    if (pid == 0) {
        execl("/bin/sh", "sh", "-c", cmd, (char *)NULL);
        _exit(127);
    }
    int fd = -1;
    for (int i = 0; i < 100 && fd < 0; i++) {
        usleep(100000);
        fd = socket(AF_INET, SOCK_STREAM, 0);
        struct sockaddr_in a = { 0 };
        a.sin_family = AF_INET;
        a.sin_port = htons((uint16_t)port);
        a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        if (connect(fd, (struct sockaddr *)&a, sizeof a)) {
            close(fd);
            fd = -1;
        }
    }
    if (fd < 0) {
        check(0, "sshd took a connection");
        kill(pid, SIGTERM);
        waitpid(pid, NULL, 0);
        return;
    }
    ce_init(&c, SSH_CLIENT, fd);
    ssh_conn_auth_key(&c.c, me, kseed, kpub);
    check(ce_pump(&c, c_authed, 20) && c.authed, "sshd: the kit's key let in");

    ssh_conn_open(&c.c, NULL, 0, 0, "echo kosmos was here; exit 7");
    check(ce_pump(&c, c_exited, 20), "sshd: a command ran and its channel closed");
    check(c.got_n >= 16 && !memcmp(c.got, "kosmos was here\n", 16), "sshd: its output");
    check(c.exited && c.exit_code == 7, "sshd: its exit status, 7");

    /* Four megabytes back, sshd rekeying every megabyte, and a rekey of the
     * kit's own on the way. */
    c.got_n = 0;
    c.closed_chans = 0;
    c.exited = 0;
    ssh_rekey(&c.c.s);
    ssh_conn_open(&c.c, NULL, 0, 0, "head -c 4194304 /dev/zero");
    check(ce_pump(&c, c_exited, 60), "sshd: four megabytes, and the channel closed");
    size_t zeros = 0;
    for (size_t i = 0; i < c.got_n; i++)
        zeros += c.got[i] == 0;
    check(c.got_n == 4194304 && zeros == c.got_n && c.exit_code == 0, "sshd: all of them zero");
    check(c.c.s.exchanges >= 4, "sshd: rekeyed by both");
    if (c.c.s.exchanges < 4 || !c.authed)
        printf("  exchanges %u, %zu bytes, why '%s'\n", c.c.s.exchanges, c.got_n, c.why);

    /* SFTP on the same connection (T1): the subsystem asked for, and the
     * checks the pipes ran, on a file of two megabytes. */
    sftp_over_ssh(&c);
    ssh_disconnect(&c.c.s, SSH_DISCONNECT_BY_APPLICATION, "done");
    close(fd);

    /* T2: the same key through a signer, as the keyring signs for Remote
     * Terminal; keepalives; and a session's output fed to a terminal. */
    signer_seed = kseed;
    signer_pub = kpub;
    signer_openssh(port, me);
    kill(pid, SIGTERM);
    waitpid(pid, NULL, 0);
    if (failures) {
        snprintf(cmd, sizeof cmd, "tail -15 %s", log);
        run(cmd);
    }
    free(c.got);
}

/*
 * A key pair made here, as `ssh_public_line` and `ssh_private_file` write
 * it, read by OpenSSH: `ssh-keygen -y` gives back the public line from the
 * private file, and `-l` the fingerprint this kit computes. The control is
 * a private file with one byte of its key changed, which OpenSSH must not
 * read as the same key.
 */
static void key_files(void)
{
    uint8_t seed[32], pub[32];
    char line[400], file[1200], path[300], cmd[700], got[400] = "";
    char fp[52];

    for (int i = 0; i < 32; i++)
        seed[i] = (uint8_t)(i * 7 + 3);
    ed25519_public(pub, seed);
    ssh_fingerprint_text(pub, fp);

    size_t ln = ssh_public_line(pub, "test@kosmos", line, sizeof line);
    size_t fn = ssh_private_file(seed, pub, "test@kosmos", 0x5eed5eedu, file, sizeof file);
    check(ln > 0 && fn > 0, "a key pair written");
    check(ssh_public_line(pub, "test@kosmos", line, 20) == 0, "a short buffer refused");
    check(strncmp(file, "-----BEGIN OPENSSH PRIVATE KEY-----\n", 36) == 0
          && strstr(file, "-----END OPENSSH PRIVATE KEY-----\n") != NULL, "in its armour");

    for (int changed = 0; changed < 2; changed++) {
        snprintf(path, sizeof path, "%s/made%d", dir, changed);
        if (changed) {
            /* A character of the base64 that holds the public half. */
            char *at = file + 36 + 120;
            *at = *at == 'A' ? 'B' : 'A';
        }
        FILE *f = fopen(path, "w");
        if (!f) {
            check(0, "the key file written to disk");
            return;
        }
        fwrite(file, 1, strlen(file), f);
        fclose(f);
        chmod(path, 0600);
        snprintf(cmd, sizeof cmd, "/usr/bin/ssh-keygen -y -f %s 2>/dev/null", path);
        FILE *p = popen(cmd, "r");
        got[0] = 0;
        if (p) {
            if (!fgets(got, sizeof got, p))
                got[0] = 0;
            pclose(p);
        }
        if (!changed) {
            /* ssh-keygen -y prints the line with the comment it found. */
            check(strcmp(got, line) == 0, "ssh-keygen read the private key as our public line");
            snprintf(cmd, sizeof cmd, "/usr/bin/ssh-keygen -l -E sha256 -f %s 2>/dev/null", path);
            p = popen(cmd, "r");
            got[0] = 0;
            if (p) {
                if (!fgets(got, sizeof got, p))
                    got[0] = 0;
                pclose(p);
            }
            check(strstr(got, fp) != NULL, "ssh-keygen's fingerprint is ours");
        } else {
            check(strcmp(got, line) != 0, "control: a changed key is not read as ours");
        }
    }
}

int main(void)
{
    signal(SIGPIPE, SIG_IGN);
    in_memory();
    printf("ssh: in memory, %d checks, %d failed\n", checks, failures);

    snprintf(dir, sizeof dir, "/tmp/test_ssh.%d", (int)getpid());
    mkdir(dir, 0700);
    int before = checks;
    openssh_client();
    openssh_server();
    printf("ssh: against OpenSSH, %d checks\n", checks - before);
    before = checks;
    conn_in_memory();
    printf("ssh: sign-in and channels in memory, %d checks\n", checks - before);
    before = checks;
    conn_openssh_client();
    conn_openssh_server();
    printf("ssh: sign-in and channels against OpenSSH, %d checks\n", checks - before);
    before = checks;
    key_files();
    printf("ssh: a key pair's files, read by ssh-keygen, %d checks\n", checks - before);
    before = checks;
    sftp_refusals();
    sftp_pipes();
    printf("ssh: SFTP's client against the Mac's sftp-server, %d checks\n", checks - before);
    char cmd[300];
    if (!failures) {
        snprintf(cmd, sizeof cmd, "rm -rf %s", dir);
        run(cmd);
    }
    printf("%s: %d checks, %d failed\n", failures ? "FAIL" : "ok", checks, failures);
    return failures ? 1 : 0;
}
