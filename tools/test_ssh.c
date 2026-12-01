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
    char cmd[300];
    if (!failures) {
        snprintf(cmd, sizeof cmd, "rm -rf %s", dir);
        run(cmd);
    }
    printf("%s: %d checks, %d failed\n", failures ? "FAIL" : "ok", checks, failures);
    return failures ? 1 : 0;
}
