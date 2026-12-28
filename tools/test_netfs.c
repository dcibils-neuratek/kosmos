/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * SFTP under `/Network`, its protocol half, on the Mac (`docs/transfer.md`
 * T3 and T4): `user/servers/sftpfs.c` - the same file the `/Network` file
 * server runs - on a socket rather than the network stack's ring, against
 * `tools/test_netfs_peer.c`, which is the SSH Kit's server with the Mac's
 * own `sftp-server` behind it.
 *
 *   - a probe: the server proves its key, the one the peer printed, and
 *     nothing is signed into;
 *   - a wrong password is refused as that, and a key that is not the one
 *     expected is refused as that - never as "not answering";
 *   - signed in: home is the peer's folder, as the server says it;
 *   - a folder listed, sorted, each name with its kind, size and date;
 *   - a file of every byte value read whole into one buffer, as a region
 *     is, and a piece at an offset;
 *   - a file written whole, then a second half written at an offset into a
 *     `.part` and the file cut where the bytes end - a resumed copy - each
 *     held to the bytes on the Mac's disk; a new folder, a rename, a
 *     delete, a folder deleted;
 *   - refusals in their own words: a missing file, a folder opened to be
 *     read;
 *   - **the controls**: a peer that cuts the connection in the middle of a
 *     read ends it as gone, with the read answered and not left hanging;
 *     and an address nobody answers at is gone, nothing took it.
 *
 * Built and run by hand in a lane, or by the Makefile beside test_ssh:
 *   cc -std=c11 -Wall -Wextra -Werror -O1 -Iuser/include -Iuser \
 *      -Iruntime/upstream/bearssl/inc -Iruntime/upstream/bearssl/src \
 *      tools/test_netfs.c user/servers/sftpfs.c <the SSH Kit and Crypto
 *      Kit, as TEST_SSH_SRCS> -o build/host/test_netfs
 * with the peer built from tools/test_netfs_peer.c the same way, and its
 * path in NETFS_PEER (default: beside this binary).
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
#include "../user/kits/ssh/sftp_client.h"
#include "../user/servers/sftpfs.h"

static int failures, checks;

static void check(int ok, const char *what)
{
    checks++;

    if (!ok) {
        failures++;
        printf("FAIL: %s\n", what);
    }
}

/* ---- the wire: a socket, answered at once ------------------------------- */

static long s_write(void *ctx, const uint8_t *b, size_t n)
{
    int fd = *(int *)ctx;
    ssize_t w = write(fd, b, n);

    if (w < 0) return (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) ? 0 : -1;
    return (long)w;
}

static long s_read(void *ctx, uint8_t *b, size_t n)
{
    int fd = *(int *)ctx;
    ssize_t r = read(fd, b, n);

    if (r < 0) return (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) ? 0 : -1;
    if (r == 0) return -1;
    return (long)r;
}

static int dial(int port)
{
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in a = { 0 };

    a.sin_family = AF_INET;
    a.sin_port = htons((uint16_t)port);
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

    if (connect(fd, (struct sockaddr *)&a, sizeof a)) {
        /* Refused at once: a socket that reads as over, as a ring closed
         * before anything arrived does in the guest. */
        int p[2];

        close(fd);
        if (pipe(p)) return -1;
        close(p[1]);
        fcntl(p[0], F_SETFL, O_NONBLOCK);
        return p[0];
    }

    fcntl(fd, F_SETFL, O_NONBLOCK);
    return fd;
}

/* ---- answers ------------------------------------------------------------ */

struct got {
    int done;
    struct sftpfs_result r;
    char says[200];
    char names[64][64];
    uint32_t kinds[64];
    uint64_t sizes[64], mtimes[64];
};

static void on_done(void *ctx, void *cookie, const struct sftpfs_result *r)
{
    struct got *g = cookie;

    (void)ctx;
    g->done = 1;
    g->r = *r;
    g->r.entries = NULL;
    snprintf(g->says, sizeof g->says, "%s", r->says ? r->says : "");

    for (unsigned i = 0; i < r->count && i < 64; i++) {
        snprintf(g->names[i], sizeof g->names[i], "%s", r->entries[i].name);
        g->kinds[i] = r->entries[i].kind;
        g->sizes[i] = r->entries[i].size;
        g->mtimes[i] = r->entries[i].mtime;
    }
}

struct conn {
    int fd;
    struct sftpfs *fs;
};

static int open_conn(struct conn *c, int port)
{
    struct sftpfs_hooks h = { NULL, on_done };
    struct sftpfs_wire w;
    uint8_t s[32];
    int r = open("/dev/urandom", O_RDONLY);

    if (r < 0 || read(r, s, 32) != 32) return -1;
    close(r);
    c->fd = dial(port);
    w.ctx = &c->fd;
    w.write = s_write;
    w.read = s_read;
    c->fs = sftpfs_new(&h, &w, s);
    return c->fs ? 0 : -1;
}

static void close_conn(struct conn *c)
{
    sftpfs_free(c->fs);
    close(c->fd);
    c->fs = NULL;
}

/* Pumped until `*flag`, the phase is at least `phase`, or time is up. */
static int wait_for(struct conn *c, int *flag, int phase, int seconds)
{
    time_t until = time(NULL) + seconds;

    for (;;) {
        sftpfs_pump(c->fs);

        if (flag != NULL && *flag) return 1;
        if (flag == NULL && sftpfs_phase(c->fs) >= phase) return 1;
        if (flag != NULL && sftpfs_phase(c->fs) == SFTPFS_ENDED) return 0;
        if (time(NULL) >= until) return 0;

        struct pollfd pf = { c->fd, (short)(POLLIN | (sftpfs_wants_out(c->fs) ? POLLOUT : 0)), 0 };
        (void)poll(&pf, 1, 100);
    }
}

/* ---- the peer ----------------------------------------------------------- */

static char dir[256], peer_path[512];

static pid_t start_peer(const char *key, const char *extra, int *port, char fp[64])
{
    char cmd[2048], out[256], line[200] = "";
    FILE *f;
    pid_t pid;

    snprintf(out, sizeof out, "%s/peer-%d.out", dir, (int)time(NULL) ^ rand());
    snprintf(cmd, sizeof cmd, "exec %s --port 0 --user diego --password 'correct horse' "
             "--key %s --root %s %s > %s 2>&1", peer_path, key, dir, extra, out);
    pid = fork();

    if (pid == 0) {
        execl("/bin/sh", "sh", "-c", cmd, (char *)NULL);
        _exit(127);
    }

    for (int i = 0; i < 100 && line[0] == '\0'; i++) {
        usleep(50000);
        f = fopen(out, "r");

        if (f) {
            if (!fgets(line, sizeof line, f)) line[0] = '\0';
            fclose(f);
        }
    }

    if (sscanf(line, "ready %d %63s", port, fp) != 2) {
        kill(pid, SIGTERM);
        waitpid(pid, NULL, 0);
        return -1;
    }

    return pid;
}

static void stop_peer(pid_t pid)
{
    if (pid > 0) {
        kill(pid, SIGTERM);
        waitpid(pid, NULL, 0);
    }
}

static int file_is(const char *path, const uint8_t *want, size_t n)
{
    FILE *f = fopen(path, "rb");
    uint8_t *b = malloc(n + 1);
    size_t got = f ? fread(b, 1, n + 1, f) : 0;
    int same = f && got == n && memcmp(b, want, n) == 0;

    if (f) fclose(f);
    free(b);
    return same;
}

int main(int argc, char **argv)
{
    char key[300], key2[300], path[600], fp[64], cmd[700];
    int port = 0;
    pid_t peer;
    struct conn c;
    struct got g;
    size_t big = 3u * 1024 * 1024 + 12345;
    uint8_t *bytes = malloc(big), *back = calloc(1, big);
    const char *p = getenv("NETFS_PEER");

    (void)argc;
    signal(SIGPIPE, SIG_IGN);
    srand((unsigned)time(NULL));

    if (p) {
        snprintf(peer_path, sizeof peer_path, "%s", p);
    } else {
        snprintf(peer_path, sizeof peer_path, "%s", argv[0]);
        char *slash = strrchr(peer_path, '/');
        snprintf(slash ? slash + 1 : peer_path, sizeof peer_path - (slash ? (size_t)(slash + 1 - peer_path) : 0),
                 "test_netfs_peer");
    }

    snprintf(dir, sizeof dir, "/tmp/kosmos-netfs-%d", (int)getpid());
    mkdir(dir, 0700);
    {
        /* /tmp is a link on the Mac: the folder by the name the server
         * will give it back. */
        char real[256];

        if (realpath(dir, real)) snprintf(dir, sizeof dir, "%s", real);
    }
    snprintf(key, sizeof key, "%s/host.key", dir);
    snprintf(key2, sizeof key2, "%s/other.key", dir);

    for (size_t i = 0; i < big; i++) bytes[i] = (uint8_t)(i * 7 + (i >> 11));
    snprintf(path, sizeof path, "%s/big.bin", dir);
    {
        FILE *f = fopen(path, "wb");

        fwrite(bytes, 1, big, f);
        fclose(f);
    }
    snprintf(path, sizeof path, "%s/inside", dir);
    mkdir(path, 0700);
    snprintf(path, sizeof path, "%s/hello.txt", dir);
    {
        FILE *f = fopen(path, "w");

        fputs("hello from the Mac\n", f);
        fclose(f);
    }

    peer = start_peer(key, "", &port, fp);
    check(peer > 0, "the peer started and said where");

    if (peer <= 0) {
        printf("FAIL: %d of %d (no peer at %s)\n", failures, checks, peer_path);
        return 1;
    }

    /* A probe: the key, and nothing else. */
    open_conn(&c, port);
    sftpfs_begin(c.fs, NULL, NULL, 0, NULL, NULL, 1);
    check(wait_for(&c, NULL, SFTPFS_PROVED, 10), "probe: the server proved a key");
    {
        char text[52];
        const uint8_t *k = sftpfs_host_key(c.fs);

        if (k) sftpfs_fingerprint(k, text);
        check(k && strcmp(text, fp) == 0, "probe: the key is the one the peer printed");
    }
    check(sftpfs_phase(c.fs) == SFTPFS_PROVED, "probe: not signed into");
    close_conn(&c);

    /* A wrong password. */
    open_conn(&c, port);
    sftpfs_begin(c.fs, "diego", "wrong", 5, NULL, NULL, 0);
    wait_for(&c, NULL, SFTPFS_ENDED, 10);
    check(sftpfs_phase(c.fs) == SFTPFS_ENDED && sftpfs_ending(c.fs) == SFTPFS_REFUSED,
          "a wrong password is refused as that");
    close_conn(&c);

    /* A key that is not the one expected. */
    {
        uint8_t other[32];

        memset(other, 0x5a, sizeof other);
        open_conn(&c, port);
        sftpfs_begin(c.fs, "diego", "correct horse", 13, NULL, other, 0);
        wait_for(&c, NULL, SFTPFS_ENDED, 10);
        check(sftpfs_ending(c.fs) == SFTPFS_CHANGED, "a changed key is refused as that");
        check(strstr(sftpfs_why(c.fs), "was expected") != NULL, "and says which was expected");
        close_conn(&c);
    }

    /* Signed in, with the key expected. */
    open_conn(&c, port);
    {
        struct conn probe;
        uint8_t k[32];

        open_conn(&probe, port);
        sftpfs_begin(probe.fs, NULL, NULL, 0, NULL, NULL, 1);
        wait_for(&probe, NULL, SFTPFS_PROVED, 10);
        memcpy(k, sftpfs_host_key(probe.fs) ? sftpfs_host_key(probe.fs) : (const uint8_t *)"", 32);
        close_conn(&probe);
        sftpfs_begin(c.fs, "diego", "correct horse", 13, NULL, k, 0);
    }
    check(wait_for(&c, NULL, SFTPFS_READY, 15) && sftpfs_phase(c.fs) == SFTPFS_READY,
          "signed in, the subsystem open");
    check(strcmp(sftpfs_home(c.fs), dir) == 0, "home is the peer's folder");
    if (strcmp(sftpfs_home(c.fs), dir) != 0)
        printf("  home '%s', phase %d, ending %d, %llu bytes heard, why '%s'\n",
               sftpfs_home(c.fs), sftpfs_phase(c.fs), sftpfs_ending(c.fs),
               (unsigned long long)sftpfs_received(c.fs), sftpfs_why(c.fs));

    /* A folder. */
    memset(&g, 0, sizeof g);
    check(sftpfs_list(c.fs, dir, &g) == 0 && wait_for(&c, &g.done, 0, 10) && g.r.err == 0,
          "the folder listed");
    {
        int at_big = -1, at_inside = -1, sorted = 1;

        for (unsigned i = 0; i < g.r.count; i++) {
            if (!strcmp(g.names[i], "big.bin")) at_big = (int)i;
            if (!strcmp(g.names[i], "inside")) at_inside = (int)i;
            if (i && strcmp(g.names[i - 1], g.names[i]) > 0) sorted = 0;
        }

        check(at_big >= 0 && g.kinds[at_big] == SFTPFS_FILE && g.sizes[at_big] == big
              && g.mtimes[at_big] > 1700000000u, "big.bin: a file, its size and date");
        check(at_inside >= 0 && g.kinds[at_inside] == SFTPFS_DIR, "inside: a folder");
        check(sorted, "the names sorted");
    }

    /* A file read whole, and a piece of it. */
    snprintf(path, sizeof path, "%s/big.bin", dir);
    memset(&g, 0, sizeof g);
    check(sftpfs_open_read(c.fs, path, &g) == 0 && wait_for(&c, &g.done, 0, 10) && g.r.err == 0
          && g.r.size == big && g.r.handle >= 0, "big.bin opened, its size");
    {
        int h = g.r.handle;

        memset(&g, 0, sizeof g);
        check(sftpfs_read(c.fs, h, 0, back, big, &g) == 0 && wait_for(&c, &g.done, 0, 30)
              && g.r.err == 0 && g.r.n == big && memcmp(back, bytes, big) == 0,
              "big.bin read whole: every byte the Mac's");
        memset(&g, 0, sizeof g);
        memset(back, 0, 100000);
        check(sftpfs_read(c.fs, h, 1000001, back, 100000, &g) == 0 && wait_for(&c, &g.done, 0, 10)
              && g.r.n == 100000 && memcmp(back, bytes + 1000001, 100000) == 0,
              "a piece at an offset");
        memset(&g, 0, sizeof g);
        check(sftpfs_read(c.fs, h, big - 10, back, 4096, &g) == 0 && wait_for(&c, &g.done, 0, 10)
              && g.r.err == 0 && g.r.n == 10, "a read past the end: the bytes there are");
        sftpfs_close(c.fs, h);
    }

    /* Writing: whole, then a resumed .part. */
    snprintf(path, sizeof path, "%s/up.bin", dir);
    memset(&g, 0, sizeof g);
    check(sftpfs_write(c.fs, path, SFTPFS_CREATE | SFTPFS_TRUNC, 0, bytes, big, &g) == 0
          && wait_for(&c, &g.done, 0, 30) && g.r.err == 0 && g.r.n == big,
          "a file written whole");
    check(file_is(path, bytes, big), "up.bin: the bytes on the Mac's disk");

    snprintf(path, sizeof path, "%s/half.bin.part", dir);
    memset(&g, 0, sizeof g);
    check(sftpfs_write(c.fs, path, SFTPFS_CREATE | SFTPFS_TRUNC, 0, bytes, big / 2, &g) == 0
          && wait_for(&c, &g.done, 0, 30) && g.r.err == 0, "the first half into a .part");
    memset(&g, 0, sizeof g);
    check(sftpfs_write(c.fs, path, SFTPFS_CUT, big / 2, bytes + big / 2, big - big / 2, &g) == 0
          && wait_for(&c, &g.done, 0, 30) && g.r.err == 0 && g.r.n == big - big / 2,
          "the rest at its offset, the file cut where it ends");
    check(file_is(path, bytes, big), "the resumed .part is whole");
    memset(&g, 0, sizeof g);
    check(sftpfs_write(c.fs, path, SFTPFS_CUT, 4096, NULL, 0, &g) == 0
          && wait_for(&c, &g.done, 0, 10) && g.r.err == 0 && file_is(path, bytes, 4096),
          "a size set: the file cut to 4 KB");

    {
        char to[600];

        snprintf(to, sizeof to, "%s/half.bin", dir);
        memset(&g, 0, sizeof g);
        check(sftpfs_rename(c.fs, path, to, 0, &g) == 0 && wait_for(&c, &g.done, 0, 10)
              && g.r.err == 0 && file_is(to, bytes, 4096), "renamed from its .part");
        memset(&g, 0, sizeof g);
        check(sftpfs_remove(c.fs, to, 0, &g) == 0 && wait_for(&c, &g.done, 0, 10)
              && g.r.err == 0 && access(to, F_OK) != 0, "deleted");
    }

    snprintf(path, sizeof path, "%s/made", dir);
    memset(&g, 0, sizeof g);
    check(sftpfs_mkdir(c.fs, path, &g) == 0 && wait_for(&c, &g.done, 0, 10) && g.r.err == 0,
          "a new folder");
    {
        struct stat st;

        check(stat(path, &st) == 0 && S_ISDIR(st.st_mode), "made: a folder on the Mac");
    }
    memset(&g, 0, sizeof g);
    check(sftpfs_remove(c.fs, path, 1, &g) == 0 && wait_for(&c, &g.done, 0, 10) && g.r.err == 0
          && access(path, F_OK) != 0, "the folder deleted");

    /* Refusals. */
    snprintf(path, sizeof path, "%s/not-here", dir);
    memset(&g, 0, sizeof g);
    check(sftpfs_open_read(c.fs, path, &g) == 0 && wait_for(&c, &g.done, 0, 10)
          && g.r.err == SFTPC_NOT_FOUND, "a missing file: no such file");
    memset(&g, 0, sizeof g);
    check(sftpfs_stat(c.fs, path, &g) == 0 && wait_for(&c, &g.done, 0, 10)
          && g.r.err == SFTPC_NOT_FOUND, "stat of a missing file");
    snprintf(path, sizeof path, "%s/inside", dir);
    memset(&g, 0, sizeof g);
    check(sftpfs_open_read(c.fs, path, &g) == 0 && wait_for(&c, &g.done, 0, 10)
          && g.r.err != 0, "a folder opened to be read is refused");
    memset(&g, 0, sizeof g);
    check(sftpfs_echo(c.fs, &g) == 0 && wait_for(&c, &g.done, 0, 10) && g.r.err == 0,
          "an echo answered");
    close_conn(&c);
    stop_peer(peer);

    /* The control: a peer that cuts the connection mid-read. */
    peer = start_peer(key, "--cut-after 600000", &port, fp);
    open_conn(&c, port);
    sftpfs_begin(c.fs, "diego", "correct horse", 13, NULL, NULL, 0);
    check(wait_for(&c, NULL, SFTPFS_READY, 15), "cut peer: signed in");
    snprintf(path, sizeof path, "%s/big.bin", dir);
    memset(&g, 0, sizeof g);
    sftpfs_open_read(c.fs, path, &g);
    check(wait_for(&c, &g.done, 0, 20) && g.r.err == 0, "cut peer: the file opened");
    {
        int h = g.r.handle;

        memset(&g, 0, sizeof g);
        check(sftpfs_read(c.fs, h, 0, back, big, &g) == 0, "cut peer: the read begun");
        wait_for(&c, &g.done, 0, 20);
        check(g.done && g.r.err == SFTPC_ENDED, "cut peer: the read answered, ended");
        check(sftpfs_phase(c.fs) == SFTPFS_ENDED && sftpfs_ending(c.fs) == SFTPFS_GONE,
              "cut peer: the connection gone");

        if (!g.done || g.r.err != SFTPC_ENDED) {
            printf("  the read: done %d, error %d; phase %d, ending %d, %s\n", g.done,
                   (int)g.r.err, (int)sftpfs_phase(c.fs), (int)sftpfs_ending(c.fs),
                   sftpfs_why(c.fs) != NULL ? sftpfs_why(c.fs) : "no reason");
        }
    }
    close_conn(&c);
    stop_peer(peer);

    /* And nobody there. */
    open_conn(&c, port);
    sftpfs_begin(c.fs, "diego", "x", 1, NULL, NULL, 0);
    wait_for(&c, NULL, SFTPFS_ENDED, 10);
    check(sftpfs_ending(c.fs) == SFTPFS_GONE && strstr(sftpfs_why(c.fs), "nothing") != NULL,
          "nobody at the port: nothing took the connection");
    close_conn(&c);

    /* A second peer with another key is a server whose key changed. */
    {
        char fp2[64];
        int port2;
        pid_t other = start_peer(key2, "", &port2, fp2);

        check(other > 0 && strcmp(fp, fp2) != 0, "another key file, another key");
        stop_peer(other);
    }

    snprintf(cmd, sizeof cmd, "rm -rf %s", dir);
    if (!failures && system(cmd) != 0) printf("  could not remove %s\n", dir);

    if (failures) {
        printf("FAIL: %d of %d checks on SFTP under /Network's protocol half\n", failures, checks);
        return 1;
    }

    printf("PASS: %d checks on SFTP under /Network's protocol half (a probe and its key; a "
           "wrong password and a changed key refused as that; a folder listed; every byte "
           "read back; written whole and resumed at an offset; a folder made and deleted; a "
           "rename; refusals in their words; a cut connection and nobody there)\n", checks);
    return 0;
}
