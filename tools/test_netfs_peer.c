/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * An SFTP server on the Mac for Kosmos to sign into (`docs/transfer.md`,
 * *How it is tested*): the SSH Kit's own server half, which lets in one
 * account by its password, and behind `subsystem sftp` the Mac's own
 * `/usr/libexec/sftp-server`, run as this user over two pipes.
 *
 * Why not the Mac's `sshd`: it signs a password in through PAM and this
 * user's real password, which a suite does not have and must not ask for,
 * and the `/Network` file server signs in by password until this
 * computer's key (T2) is the keyring's. So the transport is the kit's -
 * which `tools/test_ssh.c` already holds to OpenSSH both ways - and every
 * SFTP answer is OpenSSH's own.
 *
 *   test_netfs_peer --port P --user U --password W --key FILE
 *                   [--root DIR] [--cut-after BYTES]
 *
 * `--key`: the host key's 32-byte seed, made when the file is not there,
 * so a peer started again is the same server and one started with another
 * file is a server whose key changed. `--root`: the folder `sftp-server`
 * starts in - its REALPATH "." - so the suite's files are the account's
 * home. `--cut-after`: each connection dropped, the TCP connection closed
 * without a word, once that many bytes of SFTP have passed either way - the
 * network going away in the middle of a copy.
 *
 * It prints "ready PORT SHA256:..." once it listens, and serves until
 * killed, a process a connection.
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
#include <sys/wait.h>
#include <unistd.h>

#include <ssh.h>
#include <crypto.h>

static const char *user = "kosmos", *password = "kosmos", *root = NULL;
static long long cut_after = -1;
static uint8_t seed[32], pub[32];
static struct drbg gen;

struct peer {
    struct ssh_conn c;
    int fd;
    int verdict;                    /* a password's: 1 no, 2 yes, 0 none waiting */
    int chan;                       /* the sftp channel, or -1 */
    int spawn;                      /* a subsystem asked for, to start */
    pid_t child;
    int to, from;                   /* sftp-server's stdin and stdout */
    uint8_t *q;                     /* what its stdin has not taken */
    size_t q_n, q_cap;
    int from_done;
    long long moved;
    int over;
};

static void p_send(void *ctx, const uint8_t *b, size_t n)
{
    struct peer *p = ctx;

    while (n && !p->over) {
        ssize_t w = write(p->fd, b, n);

        if (w <= 0) {
            if (w < 0 && errno == EINTR) continue;
            p->over = 1;
            return;
        }

        b += w;
        n -= (size_t)w;
    }
}

static void p_random(void *ctx, void *out, size_t n)
{
    (void)ctx;
    drbg_generate(&gen, out, n);
}

static int p_sign(void *ctx, const uint8_t *data, size_t n, uint8_t sig[64])
{
    (void)ctx;
    ed25519_sign(sig, data, n, seed, pub);
    return 0;
}

static int p_host_key(void *ctx, const uint8_t k[32])
{
    (void)ctx; (void)k;
    return -1;                      /* a server is shown no key */
}

static void p_closed(void *ctx, unsigned reason, const char *why)
{
    struct peer *p = ctx;

    (void)reason; (void)why;
    p->over = 1;
}

static void counted(struct peer *p, size_t n)
{
    p->moved += (long long)n;

    if (cut_after >= 0 && p->moved >= cut_after) {
        /*
         * Closed with no DISCONNECT. A plain close is sent again until it
         * is acknowledged; a reset is sent once and can be lost.
         */
        shutdown(p->fd, SHUT_RDWR);
        close(p->fd);
        p->fd = -1;
        p->over = 1;
    }
}

static void q_flush(struct peer *p)
{
    size_t at = 0;

    while (at < p->q_n) {
        ssize_t w = write(p->to, p->q + at, p->q_n - at);

        if (w <= 0) break;
        at += (size_t)w;
    }

    memmove(p->q, p->q + at, p->q_n - at);
    p->q_n -= at;
}

static int p_event(void *ctx, const struct ssh_event *ev)
{
    struct peer *p = ctx;

    if (getenv("PEER_DEBUG")) fprintf(stderr, "[%d] event %d chan %u n %zu\n", (int)getpid(), ev->type, ev->chan, ev->n);

    switch (ev->type) {
    case SSH_EV_PASSWORD:
        p->verdict = 1 + (ev->user_n == strlen(user) && !memcmp(ev->user, user, ev->user_n)
                          && ev->n == strlen(password) && !memcmp(ev->data, password, ev->n));
        return 0;
    case SSH_EV_KEY:
        return 0;
    case SSH_EV_SUBSYSTEM:
        if (ev->n == 4 && !memcmp(ev->data, "sftp", 4) && p->chan < 0) {
            p->chan = (int)ev->chan;
            p->spawn = 1;
            return 1;
        }
        return 0;
    case SSH_EV_DATA:
        /* Kept until sftp-server takes it: the subsystem's first bytes can
         * arrive in the same read as the request that starts it. */
        if ((int)ev->chan == p->chan) {
            if (p->q_cap - p->q_n < ev->n) {
                p->q_cap = (p->q_n + ev->n) * 2;
                p->q = realloc(p->q, p->q_cap);
            }

            memcpy(p->q + p->q_n, ev->data, ev->n);
            p->q_n += ev->n;
            if (p->to >= 0) q_flush(p);
            counted(p, ev->n);
        }
        return 0;
    case SSH_EV_EOF:
    case SSH_EV_CLOSE:
        if ((int)ev->chan == p->chan && p->to >= 0) {
            q_flush(p);
            close(p->to);
            p->to = -1;
        }
        return 0;
    default:
        return 0;
    }
}

static void start_sftp(struct peer *p)
{
    int in[2], out[2];

    p->spawn = 0;

    if (pipe(in) || pipe(out)) {
        ssh_conn_exit(&p->c, (uint32_t)p->chan, 127);
        return;
    }

    p->child = fork();

    if (p->child == 0) {
        dup2(in[0], 0);
        dup2(out[1], 1);
        close(in[0]); close(in[1]); close(out[0]); close(out[1]);

        if (root != NULL && chdir(root) != 0) {
            _exit(126);
        }

        execl("/usr/libexec/sftp-server", "sftp-server", (char *)NULL);
        _exit(127);
    }

    close(in[0]);
    close(out[1]);
    p->to = in[1];
    p->from = out[0];
    fcntl(p->to, F_SETFL, O_NONBLOCK);
    fcntl(p->from, F_SETFL, O_NONBLOCK);
}

/* sftp-server's answers, to the channel as far as its window takes them. */
static void relay_out(struct peer *p)
{
    static uint8_t b[65536];

    while (p->from >= 0 && !p->over) {
        size_t room = ssh_conn_room(&p->c, (uint32_t)p->chan);
        ssize_t n;

        if (room == 0) return;
        if (room > sizeof b) room = sizeof b;

        n = read(p->from, b, room);

        if (n == 0) {
            close(p->from);
            p->from = -1;
            ssh_conn_exit(&p->c, (uint32_t)p->chan, 0);
            return;
        }

        if (n < 0) return;

        (void)ssh_conn_write(&p->c, (uint32_t)p->chan, b, (size_t)n, 0);
        counted(p, (size_t)n);
    }
}

static void serve(int fd)
{
    static struct peer p;
    struct ssh_io io = { &p, p_send, p_random, p_sign, p_host_key, NULL, p_closed };
    uint8_t s[32];
    int fdr = open("/dev/urandom", O_RDONLY);

    if (fdr < 0 || read(fdr, s, 32) != 32) _exit(1);
    close(fdr);
    drbg_seed(&gen, s);

    memset(&p, 0, sizeof p);
    p.fd = fd;
    p.chan = -1;
    p.to = p.from = -1;
    ssh_conn_init(&p.c, SSH_SERVER, &io, pub, p_event, &p);

    while (!p.over) {
        struct pollfd pf[2] = { { fd, POLLIN, 0 }, { p.from, POLLIN, 0 } };
        int n = poll(pf, p.from >= 0 ? 2 : 1, 200);

        if (n < 0 && errno != EINTR) break;

        if (n > 0 && (pf[0].revents & (POLLIN | POLLHUP | POLLERR))) {
            uint8_t b[65536];
            ssize_t got = read(fd, b, sizeof b);

            if (getenv("PEER_DEBUG")) fprintf(stderr, "[%d] read %zd\n", (int)getpid(), got);

            if (got <= 0) break;
            ssh_conn_input(&p.c, b, (size_t)got);
        }

        if (p.verdict) {
            int ok = p.verdict == 2;

            p.verdict = 0;
            ssh_conn_auth(&p.c, ok);
        }

        if (p.spawn) start_sftp(&p);
        if (p.to >= 0 && p.q_n) q_flush(&p);
        if (p.chan >= 0) relay_out(&p);
    }

    if (p.child > 0) {
        kill(p.child, SIGTERM);
        waitpid(p.child, NULL, 0);
    }

    _exit(0);
}

int main(int argc, char **argv)
{
    const char *key = NULL;
    int port = 0, lfd, one = 1;
    struct sockaddr_in a;
    socklen_t al = sizeof a;
    char fp[52];

    for (int i = 1; i + 1 < argc; i += 2) {
        if (!strcmp(argv[i], "--port")) port = atoi(argv[i + 1]);
        else if (!strcmp(argv[i], "--user")) user = argv[i + 1];
        else if (!strcmp(argv[i], "--password")) password = argv[i + 1];
        else if (!strcmp(argv[i], "--key")) key = argv[i + 1];
        else if (!strcmp(argv[i], "--root")) root = argv[i + 1];
        else if (!strcmp(argv[i], "--cut-after")) cut_after = atoll(argv[i + 1]);
    }

    if (key == NULL) {
        fprintf(stderr, "test_netfs_peer: --key FILE is needed\n");
        return 2;
    }

    {
        int f = open(key, O_RDONLY);

        if (f < 0 || read(f, seed, 32) != 32) {
            int r = open("/dev/urandom", O_RDONLY);

            if (f >= 0) close(f);
            if (r < 0 || read(r, seed, 32) != 32) return 1;
            close(r);
            f = open(key, O_WRONLY | O_CREAT | O_TRUNC, 0600);
            if (f < 0 || write(f, seed, 32) != 32) return 1;
        }

        close(f);
    }

    ed25519_public(pub, seed);
    ssh_fingerprint_text(pub, fp);
    signal(SIGCHLD, SIG_IGN);
    signal(SIGPIPE, SIG_IGN);

    lfd = socket(AF_INET, SOCK_STREAM, 0);
    setsockopt(lfd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    memset(&a, 0, sizeof a);
    a.sin_family = AF_INET;
    a.sin_port = htons((uint16_t)port);
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

    if (bind(lfd, (struct sockaddr *)&a, sizeof a) || listen(lfd, 8)
        || getsockname(lfd, (struct sockaddr *)&a, &al)) {
        fprintf(stderr, "test_netfs_peer: cannot listen on %d: %s\n", port, strerror(errno));
        return 1;
    }

    printf("ready %d %s\n", ntohs(a.sin_port), fp);
    fflush(stdout);

    for (;;) {
        int fd = accept(lfd, NULL, NULL);

        if (fd < 0) {
            if (errno == EINTR) continue;
            return 1;
        }

        if (fork() == 0) {
            close(lfd);
            serve(fd);
        }

        close(fd);
    }
}
