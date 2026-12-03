/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **The FTP Kit and FTP under `/Network`, on the Mac** (`docs/transfer.md`
 * T7).
 *
 * Two halves:
 *
 *   - **The kit** (`user/kits/ftp/`): replies read whole and a byte at a
 *     time, multi-line ones, the reading stopped at the end of a reply so
 *     TLS's first byte is not taken for words; commands refused with a line
 *     end in them; EPSV's and PASV's ports, PWD's folder, MDTM's time, MLSD's
 *     facts and `ls -l`'s columns - a link, a year, a time, a name with
 *     spaces, `total`.
 *   - **`ftpfs.c` against `tools/ftppeer.py`**, the peer started here on a
 *     port of its own over a scratch folder, through sockets standing in for
 *     the Network Kit's rings - the same code the file server runs:
 *       - in the clear: a probe that says TLS was refused, a wrong password
 *         refused, signed in, a listing with sizes and dates, a stat, a file
 *         of every byte value read whole, from an offset, and straight
 *         through in two reads on one RETR; a file written whole, written on
 *         at an offset (REST and STOR), a folder made, a rename, a delete of
 *         a file and of a folder, a missing file said as that, NOOP;
 *       - an older server - no MLSD, no MLST, no EPSV, no REST for a store:
 *         the listing by LIST and PASV, the stat by SIZE, MDTM and CWD, a
 *         write at an offset by APPE;
 *       - explicit FTPS (AUTH TLS): a probe that names the certificate's key,
 *         signed in with that key expected, a listing, a read and a write over
 *         encrypted data connections (PROT P); another key expected, refused
 *         as changed;
 *       - implicit FTPS (port 990's way): signed in, a read;
 *       - ftps:// asked of a server with no TLS: refused, nothing sent.
 *
 * The TLS Kit's core is compiled into this file (`tls_core.c` with the two
 * calls it makes of the system answered here), against the anchors the build
 * makes in `build/host/tls_anchors.c`.
 *
 * Usage: test_ftp [PEER]   (PEER: tools/ftppeer.py, the default)
 */

/* `kosmos.h` as `tls_core.c` sees it: its two calls, answered on the Mac. */
#define KOSMOS_H
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

struct sysinfo {
    uint64_t epoch;
};

static long kosmos_sysinfo(struct sysinfo *out)
{
    out->epoch = (uint64_t)time(NULL);
    return 0;
}

static long kosmos_entropy(void *out, unsigned long len)
{
    FILE *f = fopen("/dev/urandom", "rb");
    size_t got;

    if (f == NULL) {
        return -1;
    }

    got = fread(out, 1, len, f);
    fclose(f);
    return (long)got;
}

#include "../user/kits/tls/tls_core.c"

#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>
#include <poll.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#include "kits/ftp/ftp.h"
#include "kits/ssh/sftp_client.h"
#include "ftpfs.h"

static int checks, failures;

#define CHECK(cond, ...) do {                                   \
        checks++;                                               \
        if (!(cond)) {                                          \
            failures++;                                         \
            printf("FAIL %s:%d: ", __FILE__, __LINE__);         \
            printf(__VA_ARGS__);                                \
            printf("\n");                                       \
        }                                                       \
    } while (0)

/*------------------------------------------------------------------------
 * The kit.
 *----------------------------------------------------------------------*/

static int feed_all(struct ftp_reader *r, const char *s, struct ftp_reply *out, long *used)
{
    int got = 0;

    *used = ftp_reader_feed(r, (const uint8_t *)s, strlen(s), out, &got);
    return got;
}

static void kit_replies(void)
{
    struct ftp_reader r;
    struct ftp_reply rep;
    long used;
    int got;
    size_t i;
    const char *multi = "211-Features:\r\n MLST type*;size*;\r\n211-SIZE\r\n211 End\r\n";

    ftp_reader_init(&r);
    got = feed_all(&r, "220 Hello there\r\n", &rep, &used);
    CHECK(got && rep.code == 220 && strcmp(rep.text, "Hello there") == 0 && used == 17,
          "a one-line reply: %d %d %s", got, rep.code, got ? rep.text : "");

    /* A multi-line reply, a byte at a time: one reply, at the last byte. */
    ftp_reader_init(&r);
    got = 0;
    for (i = 0; i < strlen(multi); i++) {
        int g = 0;
        long u = ftp_reader_feed(&r, (const uint8_t *)multi + i, 1, &rep, &g);

        CHECK(u == 1, "a byte was not taken");
        if (g) {
            CHECK(i == strlen(multi) - 1, "the reply ended early, at %zu", i);
            got = 1;
        }
    }
    CHECK(got && rep.code == 211
          && strcmp(rep.text, "Features:\n MLST type*;size*;\nSIZE\nEnd") == 0,
          "a multi-line reply: %s", got ? rep.text : "");

    /* Two replies in one read: the first, and the bytes it used. */
    ftp_reader_init(&r);
    got = feed_all(&r, "331 Password\r\n230 In\r\n", &rep, &used);
    CHECK(got && rep.code == 331 && used == 14, "two replies: the first first");
    got = 0;
    used = ftp_reader_feed(&r, (const uint8_t *)"230 In\r\n", 8, &rep, &got);
    CHECK(got && rep.code == 230, "two replies: the second");

    /* After 234, TLS's bytes: not read. */
    ftp_reader_init(&r);
    got = feed_all(&r, "234 Go ahead\r\n\x16\x03\x03", &rep, &used);
    CHECK(got && rep.code == 234 && used == 14, "a reply read past its end: %ld", used);

    /* A bare LF is a line end; the code alone is a reply. */
    ftp_reader_init(&r);
    got = feed_all(&r, "200\n", &rep, &used);
    CHECK(got && rep.code == 200 && rep.text_n == 0, "the code alone");

    /* Not a reply. */
    ftp_reader_init(&r);
    got = feed_all(&r, "hello\r\n", &rep, &used);
    CHECK(!got && used == FTP_E_BAD_REPLY, "words with no code were taken: %ld", used);
    got = feed_all(&r, "200 fine\r\n", &rep, &used);
    CHECK(!got && used == FTP_E_BAD_REPLY, "a reader that failed went on");

    ftp_reader_init(&r);
    got = feed_all(&r, "600 nope\r\n", &rep, &used);
    CHECK(used == FTP_E_BAD_REPLY, "a code past 5xx was taken");

    {
        char big[FTP_LINE_MAX + 10];

        memset(big, 'a', sizeof(big) - 1);
        memcpy(big, "200 ", 4);
        big[sizeof(big) - 1] = '\0';
        ftp_reader_init(&r);
        got = feed_all(&r, big, &rep, &used);
        CHECK(used == FTP_E_TOO_LONG, "a line past its most was taken");
    }
}

static void kit_commands(void)
{
    char out[64];
    long n;

    n = ftp_command(out, sizeof(out), "RETR", "/a b/c.txt");
    CHECK(n == 17 && strcmp(out, "RETR /a b/c.txt\r\n") == 0, "a command: %s", out);
    n = ftp_command(out, sizeof(out), "PWD", NULL);
    CHECK(n == 5 && strcmp(out, "PWD\r\n") == 0, "a command alone");
    CHECK(ftp_command(out, sizeof(out), "DELE", "x\r\nRMD /") == FTP_E_FORBIDDEN,
          "a second command in a path was let through");
    CHECK(ftp_command(out, sizeof(out), "DELE", "x\ny") == FTP_E_FORBIDDEN,
          "a LF in a path was let through");
    CHECK(ftp_command(out, 8, "RETR", "/long/path") == FTP_E_ROOM, "no room said");
}

static void kit_words(void)
{
    uint16_t port = 0;
    uint8_t ip[4] = { 0 };
    char path[64];
    uint64_t t = 0;
    const char *e1 = "Entering Extended Passive Mode (|||6446|)";
    const char *p1 = "Entering Passive Mode (192,168,1,40,25,46).";

    CHECK(ftp_parse_epsv(e1, strlen(e1), &port) == FTP_OK && port == 6446, "EPSV: %u", port);
    CHECK(ftp_parse_epsv("(!!!21!)", 8, &port) == FTP_OK && port == 21, "EPSV with !");
    CHECK(ftp_parse_epsv("(|||0|)", 7, &port) != FTP_OK, "EPSV port 0 taken");
    CHECK(ftp_parse_epsv("(|||70000|)", 11, &port) != FTP_OK, "EPSV past 65535 taken");
    CHECK(ftp_parse_pasv(p1, strlen(p1), ip, &port) == FTP_OK && port == 25 * 256 + 46
          && ip[0] == 192 && ip[3] == 40, "PASV");
    CHECK(ftp_parse_pasv("=10,0,0,1,4,1", 13, ip, &port) == FTP_OK && port == 1025,
          "PASV without brackets");
    CHECK(ftp_parse_pasv("(1,2,3,4,5)", 11, ip, &port) != FTP_OK, "five numbers taken");
    CHECK(ftp_parse_pwd("\"/home/di\"\"ego\" is here", 22, path, sizeof(path)) == FTP_OK
          && strcmp(path, "/home/di\"ego") == 0, "PWD: %s", path);
    CHECK(ftp_parse_pwd("no quotes", 9, path, sizeof(path)) != FTP_OK, "PWD with none");
    CHECK(ftp_parse_time("20261202101200", 14, &t) == FTP_OK && t == 1796206320u,
          "a time: %llu", (unsigned long long)t);
    CHECK(ftp_parse_time("19700101000000.123", 18, &t) == FTP_OK && t == 0, "a fraction");
    CHECK(ftp_parse_time("20260230101200", 14, &t) != FTP_OK, "30 February taken");
    CHECK(ftp_parse_time("2026120210120", 13, &t) != FTP_OK, "a short time taken");
}

static int name_is(const struct ftp_fact *f, const char *want)
{
    return f->name_n == strlen(want) && memcmp(f->name, want, f->name_n) == 0;
}

static void kit_listings(void)
{
    struct ftp_fact f;
    const char *m1 = "type=file;size=1024;modify=20261202101200;perm=r; notes 2.txt";
    const char *m2 = " Type=dir;Modify=20261202101200; /home/diego";
    const char *m3 = "type=cdir; .";
    const char *l1 = "-rw-r--r--   1 diego staff      1024 Dec  2 10:12 notes 2.txt";
    const char *l2 = "drwxr-xr-x   2 diego staff      4096 Nov 30  2025 Old Things";
    const char *l3 = "lrwxrwxrwx   1 diego staff         7 Jan  5  2024 latest -> v1.2";
    const char *l4 = "-rw-r--r--   1 ftp            42 Mar  1 09:00 nogroup.bin";
    const char *l5 = "total 12";
    uint64_t now = 1796206320u + 3600;      /* 2 December 2026, 11:12 */

    CHECK(ftp_parse_mlsx(m1, strlen(m1), &f) == FTP_OK && f.kind == FTP_KIND_FILE
          && f.size == 1024 && f.mtime == 1796206320u && name_is(&f, "notes 2.txt"),
          "MLSD's file");
    CHECK(ftp_parse_mlsx(m2, strlen(m2), &f) == FTP_OK && f.kind == FTP_KIND_DIR
          && name_is(&f, "/home/diego"), "MLST's fact line");
    CHECK(ftp_parse_mlsx(m3, strlen(m3), &f) == FTP_OK && f.kind == FTP_KIND_SKIP,
          "cdir is not a name");
    CHECK(ftp_parse_mlsx("size=3 name", 11, &f) != FTP_OK, "a fact without ';' taken");

    CHECK(ftp_parse_list(l1, strlen(l1), now, &f) == FTP_OK && f.kind == FTP_KIND_FILE
          && f.size == 1024 && name_is(&f, "notes 2.txt") && f.mtime == 1796206320u,
          "ls -l's file: %llu", (unsigned long long)f.mtime);
    CHECK(ftp_parse_list(l2, strlen(l2), now, &f) == FTP_OK && f.kind == FTP_KIND_DIR
          && name_is(&f, "Old Things") && f.size == 0, "ls -l's folder, with a year");
    CHECK(ftp_parse_list(l3, strlen(l3), now, &f) == FTP_OK && f.kind == FTP_KIND_OTHER
          && name_is(&f, "latest"), "ls -l's link");
    CHECK(ftp_parse_list(l4, strlen(l4), now, &f) == FTP_OK && f.size == 42
          && name_is(&f, "nogroup.bin"), "ls -l with no group");
    CHECK(ftp_parse_list(l5, strlen(l5), now, &f) != FTP_OK, "total taken for a name");

    /* A time in December read on 2 January is last year's. */
    CHECK(ftp_parse_list(l1, strlen(l1), 1798848000u, &f) == FTP_OK
          && f.mtime == 1796206320u, "a time without a year, after New Year");

    {
        const char *buf = "a\r\nb\nc";
        size_t at = 0, n;
        const char *line;
        int k = 0;

        while (ftp_next_line(buf, strlen(buf), &at, &line, &n, 0)) k++;
        CHECK(k == 2, "lines before the end: %d", k);
        CHECK(ftp_next_line(buf, strlen(buf), &at, &line, &n, 1) && n == 1 && line[0] == 'c',
              "the last line, once final");
    }
}

/*------------------------------------------------------------------------
 * ftpfs against the peer, through sockets.
 *----------------------------------------------------------------------*/

struct wire {
    int ctl, data;
};

static int connect_to(uint16_t port)
{
    struct sockaddr_in sa;
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    int one = 1;

    if (fd < 0) {
        return -1;
    }

    memset(&sa, 0, sizeof(sa));
    sa.sin_family = AF_INET;
    sa.sin_port = htons(port);
    sa.sin_addr.s_addr = htonl(0x7f000001);

    if (connect(fd, (struct sockaddr *)&sa, sizeof(sa)) != 0) {
        close(fd);
        return -1;
    }

    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
    fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
    return fd;
}

static long w_write(void *ctx, int slot, const uint8_t *b, size_t n)
{
    struct wire *w = ctx;
    int fd = slot == FTPFS_CONTROL ? w->ctl : w->data;
    ssize_t r;

    if (fd < 0) {
        return -1;
    }

    r = send(fd, b, n, 0);

    if (r < 0) {
        return (errno == EAGAIN || errno == EWOULDBLOCK) ? 0 : -1;
    }

    return (long)r;
}

static long w_read(void *ctx, int slot, uint8_t *b, size_t n)
{
    struct wire *w = ctx;
    int fd = slot == FTPFS_CONTROL ? w->ctl : w->data;
    ssize_t r;

    if (fd < 0) {
        return -1;
    }

    r = recv(fd, b, n, 0);

    if (r == 0) {
        return -1;
    }

    if (r < 0) {
        return (errno == EAGAIN || errno == EWOULDBLOCK) ? 0 : -1;
    }

    return (long)r;
}

static int w_open(void *ctx, uint16_t port)
{
    struct wire *w = ctx;

    w->data = connect_to(port);
    return w->data < 0 ? -1 : 0;
}

static void w_shutdown(void *ctx)
{
    struct wire *w = ctx;

    if (w->data >= 0) {
        shutdown(w->data, SHUT_WR);
    }
}

static void w_close(void *ctx)
{
    struct wire *w = ctx;

    if (w->data >= 0) {
        close(w->data);
        w->data = -1;
    }
}

static uint64_t w_now(void *ctx)
{
    (void)ctx;
    return (uint64_t)time(NULL);
}

/* The last answer, kept. */
struct answer {
    int      got, err, handle, count;
    uint32_t kind;
    uint64_t size, mtime, n;
    char     says[200];
    char     names[64][64];
    uint64_t sizes[64];
    uint32_t kinds[64];
};

static void on_done(void *ctx, void *cookie, const struct sftpfs_result *r)
{
    struct answer *a = cookie;
    unsigned i;

    (void)ctx;
    a->got = 1;
    a->err = r->err;
    a->handle = r->handle;
    a->kind = r->kind;
    a->size = r->size;
    a->mtime = r->mtime;
    a->n = r->n;
    snprintf(a->says, sizeof(a->says), "%s", r->says != NULL ? r->says : "");
    a->count = (int)r->count;

    for (i = 0; i < r->count && i < 64; i++) {
        snprintf(a->names[i], sizeof(a->names[i]), "%s", r->entries[i].name);
        a->sizes[i] = r->entries[i].size;
        a->kinds[i] = r->entries[i].kind;
    }
}

struct conn {
    struct wire   w;
    struct ftpfs *fs;
};

/* The data connection watched for bytes only when `ftpfs_data_wants_in`
 * says, as smbfs's waiter watches it. */
static void wait_on(struct conn *c, int ms)
{
    struct pollfd p[2];
    int n = 0;

    p[n].fd = c->w.ctl;
    p[n].events = POLLIN;
    n++;

    if (c->w.data >= 0) {
        p[n].fd = c->w.data;
        p[n].events = (ftpfs_data_wants_in(c->fs) ? POLLIN : 0)
                      | (ftpfs_data_wants_out(c->fs) ? POLLOUT : 0);
        n++;
    }

    if (ftpfs_wants_out(c->fs)) {
        p[0].events |= POLLOUT;
    }

    (void)poll(p, (nfds_t)n, ms);
}

/* Pumped until `a` is answered or the phase is `phase`, for at most
 * `seconds`: 1 when it was. */
static int run(struct conn *c, struct answer *a, int phase, int seconds)
{
    time_t until = time(NULL) + seconds;

    while (time(NULL) <= until) {
        ftpfs_pump(c->fs);

        if (a != NULL && a->got) {
            return 1;
        }

        if (a == NULL && ftpfs_phase(c->fs) >= phase) {
            return 1;
        }

        if (ftpfs_phase(c->fs) == SFTPFS_ENDED) {
            return a == NULL && phase == SFTPFS_ENDED;
        }

        wait_on(c, 20);
    }

    return 0;
}

static int open_conn(struct conn *c, uint16_t port, const char *user, const char *password,
                     const uint8_t *expect, int probe, int tls)
{
    struct sftpfs_hooks hooks = { NULL, on_done };
    struct ftpfs_net net = { &c->w, w_write, w_read, w_open, w_shutdown, w_close, w_now };

    c->w.data = -1;
    c->w.ctl = connect_to(port);

    if (c->w.ctl < 0) {
        return -1;
    }

    c->fs = ftpfs_new(&hooks, &net, "localhost", tls);

    if (c->fs == NULL) {
        close(c->w.ctl);
        return -1;
    }

    ftpfs_begin(c->fs, user, password, password != NULL ? strlen(password) : 0, expect, probe);
    return 0;
}

static void close_conn(struct conn *c)
{
    if (c->fs != NULL) {
        ftpfs_free(c->fs);
        c->fs = NULL;
    }

    if (c->w.ctl >= 0) {
        close(c->w.ctl);
        c->w.ctl = -1;
    }

    w_close(&c->w);
}

/* A peer started: its process, and the port it says it listens on. */
static pid_t start_peer(const char *peer, const char *root, const char *extra[], uint16_t *port)
{
    int fds[2];
    pid_t pid;
    char line[64] = { 0 };
    FILE *f;

    if (pipe(fds) != 0) {
        return -1;
    }

    pid = fork();

    if (pid == 0) {
        const char *argv[24];
        int n = 0, i;

        dup2(fds[1], 1);
        close(fds[0]);
        argv[n++] = "python3";
        argv[n++] = "-I";
        argv[n++] = peer;
        argv[n++] = "--port";
        argv[n++] = "0";
        argv[n++] = "--root";
        argv[n++] = root;
        argv[n++] = "--user";
        argv[n++] = "kosmos";
        argv[n++] = "--password";
        argv[n++] = "right-one";

        for (i = 0; extra != NULL && extra[i] != NULL && n < 23; i++) {
            argv[n++] = extra[i];
        }

        argv[n] = NULL;
        execvp("python3", (char *const *)argv);
        _exit(127);
    }

    close(fds[1]);
    f = fdopen(fds[0], "r");

    if (f == NULL || fgets(line, sizeof(line), f) == NULL
        || sscanf(line, "ready %hu", port) != 1) {
        kill(pid, SIGKILL);
        waitpid(pid, NULL, 0);
        return -1;
    }

    return pid;
}

/* Asked to stop, so it removes its scratch folder on the way out - the
 * certificate it made (`scratch.py`); SIGKILL left one behind a run. */
static void stop_peer(pid_t pid)
{
    if (pid > 0) {
        kill(pid, SIGTERM);
        waitpid(pid, NULL, 0);
    }
}

static void write_file(const char *path, const uint8_t *b, size_t n)
{
    FILE *f = fopen(path, "wb");

    if (f != NULL) {
        fwrite(b, 1, n, f);
        fclose(f);
    }
}

static size_t read_file(const char *path, uint8_t *b, size_t room)
{
    FILE *f = fopen(path, "rb");
    size_t n;

    if (f == NULL) {
        return (size_t)-1;
    }

    n = fread(b, 1, room, f);
    fclose(f);
    return n;
}

static int has_name(const struct answer *a, const char *name, uint32_t kind, uint64_t size)
{
    int i;

    for (i = 0; i < a->count; i++) {
        if (strcmp(a->names[i], name) == 0) {
            return a->kinds[i] == kind && (kind != SFTPFS_FILE || a->sizes[i] == size);
        }
    }

    return 0;
}

#define BYTES_N  (300u * 1024u + 77u)
static uint8_t bytes[BYTES_N], back[BYTES_N + 16];

/* The operations a disk answers, on one signed-in connection. */
static void operations(struct conn *c, const char *root, const char *what, int older)
{
    struct answer a;
    char path[512];
    int h;
    size_t n;

    /* A listing. */
    memset(&a, 0, sizeof(a));
    CHECK(ftpfs_list(c->fs, "/", &a) == 0, "%s: a listing was not begun", what);
    CHECK(run(c, &a, 0, 15) && a.err == 0, "%s: no listing: %d %s", what, a.err, a.says);
    CHECK(has_name(&a, "bytes.bin", SFTPFS_FILE, BYTES_N) && has_name(&a, "tree", SFTPFS_DIR, 0)
          && has_name(&a, "doomed.txt", SFTPFS_FILE, 20) && !has_name(&a, ".", SFTPFS_OTHER, 0),
          "%s: the listing is not the folder's (%d names)", what, a.count);

    /* A stat: a file's size and date, a folder, nothing. */
    memset(&a, 0, sizeof(a));
    ftpfs_stat(c->fs, "/bytes.bin", &a);
    CHECK(run(c, &a, 0, 10) && a.err == 0 && a.kind == SFTPFS_FILE && a.size == BYTES_N
          && a.mtime > 1700000000u, "%s: a stat: %d %u %llu", what, a.err, a.kind,
          (unsigned long long)a.size);
    memset(&a, 0, sizeof(a));
    ftpfs_stat(c->fs, "/tree", &a);
    CHECK(run(c, &a, 0, 10) && a.err == 0 && a.kind == SFTPFS_DIR, "%s: a folder's stat", what);
    memset(&a, 0, sizeof(a));
    ftpfs_stat(c->fs, "/nothing-here", &a);
    CHECK(run(c, &a, 0, 10) && a.err == SFTPC_NOT_FOUND, "%s: a missing file: %d %s", what,
          a.err, a.says);

    /* Read: whole, from an offset, and straight through in two. */
    memset(&a, 0, sizeof(a));
    ftpfs_open_read(c->fs, "/bytes.bin", &a);
    CHECK(run(c, &a, 0, 10) && a.err == 0 && a.handle >= 0 && a.size == BYTES_N,
          "%s: not opened", what);
    h = a.handle;
    memset(back, 0, sizeof(back));
    memset(&a, 0, sizeof(a));
    ftpfs_read(c->fs, h, 0, back, BYTES_N, &a);
    CHECK(run(c, &a, 0, 15) && a.err == 0 && a.n == BYTES_N
          && memcmp(back, bytes, BYTES_N) == 0, "%s: not read whole: %d %llu %s", what, a.err,
          (unsigned long long)a.n, a.says);
    memset(&a, 0, sizeof(a));
    ftpfs_read(c->fs, h, 1000, back, 5000, &a);
    CHECK(run(c, &a, 0, 15) && a.err == 0 && a.n == 5000
          && memcmp(back, bytes + 1000, 5000) == 0, "%s: not read from an offset", what);
    /* The stream is kept open for the next read, and nobody is reading it:
     * a waiter watching it for bytes would be woken for nothing, again and
     * again. */
    CHECK(ftpfs_data_open(c->fs) && !ftpfs_data_wants_in(c->fs),
          "%s: an idle stream is still watched for bytes", what);
    {
        uint64_t before = ftpfs_requests(c->fs);

        memset(&a, 0, sizeof(a));
        ftpfs_read(c->fs, h, 6000, back, 7000, &a);
        CHECK(run(c, &a, 0, 15) && a.err == 0 && a.n == 7000
              && memcmp(back, bytes + 6000, 7000) == 0, "%s: the next read", what);
        CHECK(ftpfs_requests(c->fs) == before, "%s: a read where the last ended asked "
              "again (%llu commands)", what, (unsigned long long)(ftpfs_requests(c->fs) - before));
    }
    memset(&a, 0, sizeof(a));
    ftpfs_read(c->fs, h, BYTES_N - 100, back, 100, &a);
    CHECK(run(c, &a, 0, 15) && a.err == 0 && a.n == 100
          && memcmp(back, bytes + BYTES_N - 100, 100) == 0, "%s: the last bytes", what);
    ftpfs_close(c->fs, h);

    /* Written whole, then on at an offset. */
    memset(&a, 0, sizeof(a));
    ftpfs_write(c->fs, "/from-kosmos.bin", SFTPFS_CREATE | SFTPFS_TRUNC, 0, bytes, 70000, &a);
    CHECK(run(c, &a, 0, 15) && a.err == 0 && a.n == 70000, "%s: not written: %d %s", what,
          a.err, a.says);
    memset(&a, 0, sizeof(a));
    ftpfs_write(c->fs, "/from-kosmos.bin", SFTPFS_CREATE, 70000, bytes + 70000,
                BYTES_N - 70000, &a);
    CHECK(run(c, &a, 0, 15) && a.err == 0 && a.n == BYTES_N - 70000,
          "%s: not written on: %d %s", what, a.err, a.says);
    snprintf(path, sizeof(path), "%s/from-kosmos.bin", root);
    n = read_file(path, back, sizeof(back));
    CHECK(n == BYTES_N && memcmp(back, bytes, BYTES_N) == 0,
          "%s: the written file is not the bytes (%zu)", what, n);
    (void)older;

    /* An empty file made: the copy job's `.part`. */
    memset(&a, 0, sizeof(a));
    ftpfs_write(c->fs, "/empty.part", SFTPFS_CREATE | SFTPFS_CUT, 0, bytes, 0, &a);
    snprintf(path, sizeof(path), "%s/empty.part", root);
    CHECK(run(c, &a, 0, 15) && a.err == 0 && read_file(path, back, 10) == 0,
          "%s: an empty file was not made", what);
    CHECK(ftpfs_write(c->fs, "/empty.part", SFTPFS_CUT, 10, bytes, 0, &a)
          == SFTPC_UNSUPPORTED, "%s: a size set past nothing was not refused", what);

    /* A folder, a rename into it, deletes. */
    memset(&a, 0, sizeof(a));
    ftpfs_mkdir(c->fs, "/made", &a);
    CHECK(run(c, &a, 0, 10) && a.err == 0, "%s: no folder: %s", what, a.says);
    memset(&a, 0, sizeof(a));
    ftpfs_rename(c->fs, "/from-kosmos.bin", "/made/moved.bin", 1, &a);
    CHECK(run(c, &a, 0, 10) && a.err == 0, "%s: no rename: %s", what, a.says);
    snprintf(path, sizeof(path), "%s/made/moved.bin", root);
    CHECK(read_file(path, back, sizeof(back)) == BYTES_N, "%s: the rename is not there", what);
    memset(&a, 0, sizeof(a));
    ftpfs_remove(c->fs, "/doomed.txt", 0, &a);
    CHECK(run(c, &a, 0, 10) && a.err == 0, "%s: no delete", what);
    snprintf(path, sizeof(path), "%s/doomed.txt", root);
    CHECK(access(path, F_OK) != 0, "%s: the deleted file is there", what);
    memset(&a, 0, sizeof(a));
    ftpfs_remove(c->fs, "/made/moved.bin", 0, &a);
    run(c, &a, 0, 10);
    memset(&a, 0, sizeof(a));
    ftpfs_remove(c->fs, "/made", 1, &a);
    CHECK(run(c, &a, 0, 10) && a.err == 0, "%s: a folder not deleted: %s", what, a.says);
    memset(&a, 0, sizeof(a));
    ftpfs_remove(c->fs, "/doomed.txt", 0, &a);
    CHECK(run(c, &a, 0, 10) && a.err == SFTPC_NOT_FOUND, "%s: a delete of nothing: %d", what,
          a.err);

    memset(&a, 0, sizeof(a));
    ftpfs_echo(c->fs, &a);
    CHECK(run(c, &a, 0, 10) && a.err == 0, "%s: NOOP", what);

    /* Put back for the next server. */
    snprintf(path, sizeof(path), "%s/doomed.txt", root);
    write_file(path, (const uint8_t *)"deleted from Kosmos\n", 20);
    snprintf(path, sizeof(path), "%s/empty.part", root);
    unlink(path);
}

static void make_root(char *root, size_t room)
{
    char path[512];

    snprintf(root, room, "/tmp/kosmos-test-ftp-%d", (int)getpid());
    mkdir(root, 0700);
    snprintf(path, sizeof(path), "%s/bytes.bin", root);
    write_file(path, bytes, BYTES_N);
    snprintf(path, sizeof(path), "%s/doomed.txt", root);
    write_file(path, (const uint8_t *)"deleted from Kosmos\n", 20);
    snprintf(path, sizeof(path), "%s/tree", root);
    mkdir(path, 0700);
    snprintf(path, sizeof(path), "%s/tree/inner.txt", root);
    write_file(path, (const uint8_t *)"inside\n", 7);
}

static void clear_root(const char *root)
{
    char cmd[600];

    snprintf(cmd, sizeof(cmd), "rm -rf '%s'", root);
    if (system(cmd) != 0) {
        printf("note: %s was not removed\n", root);
    }
}

static void against_peer(const char *peer)
{
    char root[256];
    struct conn c;
    uint16_t port;
    pid_t pid;
    size_t i;
    uint8_t key[32], wrong[32];
    int keyed = 0;

    for (i = 0; i < BYTES_N; i++) {
        bytes[i] = (uint8_t)i;
    }

    make_root(root, sizeof(root));

    /* In the clear. */
    {
        const char *extra[] = { NULL };

        pid = start_peer(peer, root, extra, &port);
        CHECK(pid > 0, "the plain peer did not start");

        if (pid > 0) {
            memset(&c, 0, sizeof(c));
            CHECK(open_conn(&c, port, NULL, NULL, NULL, 1, FTPFS_TLS_IF_OFFERED) == 0, "no probe");
            CHECK(run(&c, NULL, SFTPFS_PROVED, 10) && ftpfs_phase(c.fs) == SFTPFS_PROVED
                  && ftpfs_refused_tls(c.fs) && ftpfs_host_key(c.fs) == NULL
                  && !ftpfs_encrypted(c.fs), "a probe in the clear: phase %d, %s",
                  ftpfs_phase(c.fs), ftpfs_why(c.fs));
            close_conn(&c);

            CHECK(open_conn(&c, port, "kosmos", "not-it", NULL, 0, FTPFS_TLS_IF_OFFERED) == 0,
                  "no connection");
            CHECK(run(&c, NULL, SFTPFS_ENDED, 10) && ftpfs_ending(c.fs) == SFTPFS_REFUSED,
                  "a wrong password: %d %s", ftpfs_ending(c.fs), ftpfs_why(c.fs));
            close_conn(&c);

            CHECK(open_conn(&c, port, "kosmos", "right-one", NULL, 0, FTPFS_TLS_IF_OFFERED) == 0,
                  "no connection");
            CHECK(run(&c, NULL, SFTPFS_READY, 10) && ftpfs_phase(c.fs) == SFTPFS_READY
                  && strcmp(ftpfs_home(c.fs), "/") == 0, "not signed in: %s",
                  ftpfs_why(c.fs));

            if (ftpfs_phase(c.fs) == SFTPFS_READY) {
                operations(&c, root, "plain", 0);
            }

            close_conn(&c);

            CHECK(open_conn(&c, port, "kosmos", "right-one", NULL, 0, FTPFS_TLS_EXPLICIT) == 0,
                  "no connection");
            CHECK(run(&c, NULL, SFTPFS_ENDED, 10) && ftpfs_ending(c.fs) == SFTPFS_REFUSED,
                  "ftps:// to a server with no TLS was not refused: %s", ftpfs_why(c.fs));
            close_conn(&c);
            stop_peer(pid);
        }
    }

    /* An older server. */
    {
        const char *extra[] = { "--no-mlsd", "--no-mlst", "--no-epsv", "--no-rest-stor", NULL };

        pid = start_peer(peer, root, extra, &port);
        CHECK(pid > 0, "the older peer did not start");

        if (pid > 0) {
            memset(&c, 0, sizeof(c));
            open_conn(&c, port, "kosmos", "right-one", NULL, 0, FTPFS_TLS_IF_OFFERED);
            CHECK(run(&c, NULL, SFTPFS_READY, 10), "older: not signed in: %s", ftpfs_why(c.fs));

            if (ftpfs_phase(c.fs) == SFTPFS_READY) {
                operations(&c, root, "older", 1);
            }

            close_conn(&c);
            stop_peer(pid);
        }
    }

    /* Explicit FTPS. */
    {
        const char *extra[] = { "--tls", "explicit", NULL };

        pid = start_peer(peer, root, extra, &port);
        CHECK(pid > 0, "the FTPS peer did not start");

        if (pid > 0) {
            memset(&c, 0, sizeof(c));
            open_conn(&c, port, NULL, NULL, NULL, 1, FTPFS_TLS_IF_OFFERED);
            CHECK(run(&c, NULL, SFTPFS_PROVED, 15) && ftpfs_phase(c.fs) == SFTPFS_PROVED
                  && ftpfs_encrypted(c.fs) && ftpfs_host_key(c.fs) != NULL,
                  "an FTPS probe: phase %d, %s", ftpfs_phase(c.fs), ftpfs_why(c.fs));

            if (ftpfs_host_key(c.fs) != NULL) {
                char fp[52];

                memcpy(key, ftpfs_host_key(c.fs), 32);
                keyed = 1;
                ftpfs_fingerprint(key, fp);
                CHECK(strncmp(fp, "SHA256:", 7) == 0 && strlen(fp) == 50, "a fingerprint: %s",
                      fp);
            }

            close_conn(&c);

            if (keyed) {
                open_conn(&c, port, "kosmos", "right-one", key, 0, FTPFS_TLS_EXPLICIT);
                CHECK(run(&c, NULL, SFTPFS_READY, 15) && ftpfs_encrypted(c.fs),
                      "FTPS: not signed in with its key expected: %s", ftpfs_why(c.fs));

                if (ftpfs_phase(c.fs) == SFTPFS_READY) {
                    operations(&c, root, "ftps", 0);
                }

                close_conn(&c);

                memcpy(wrong, key, 32);
                wrong[0] ^= 1;
                open_conn(&c, port, "kosmos", "right-one", wrong, 0, FTPFS_TLS_EXPLICIT);
                CHECK(run(&c, NULL, SFTPFS_ENDED, 15) && ftpfs_ending(c.fs) == SFTPFS_CHANGED,
                      "another key expected was not refused as changed: %d %s",
                      ftpfs_ending(c.fs), ftpfs_why(c.fs));
                close_conn(&c);
            }

            stop_peer(pid);
        }
    }

    /* Implicit FTPS. */
    {
        const char *extra[] = { "--tls", "implicit", NULL };

        pid = start_peer(peer, root, extra, &port);
        CHECK(pid > 0, "the implicit FTPS peer did not start");

        if (pid > 0) {
            struct answer a;

            memset(&c, 0, sizeof(c));
            open_conn(&c, port, "kosmos", "right-one", NULL, 0, FTPFS_TLS_IMPLICIT);
            CHECK(run(&c, NULL, SFTPFS_READY, 15) && ftpfs_encrypted(c.fs),
                  "implicit FTPS: not signed in: %s", ftpfs_why(c.fs));

            if (ftpfs_phase(c.fs) == SFTPFS_READY) {
                memset(&a, 0, sizeof(a));
                ftpfs_open_read(c.fs, "/bytes.bin", &a);
                run(&c, &a, 0, 10);

                if (a.err == 0) {
                    int h = a.handle;

                    memset(&a, 0, sizeof(a));
                    ftpfs_read(c.fs, h, 0, back, BYTES_N, &a);
                    CHECK(run(&c, &a, 0, 15) && a.err == 0 && a.n == BYTES_N
                          && memcmp(back, bytes, BYTES_N) == 0, "implicit FTPS: not read: %s",
                          a.says);
                }
            }

            close_conn(&c);
            stop_peer(pid);
        }
    }

    clear_root(root);
}

int main(int argc, char **argv)
{
    const char *peer = argc > 1 ? argv[1] : "tools/ftppeer.py";

    signal(SIGPIPE, SIG_IGN);

    kit_replies();
    kit_commands();
    kit_words();
    kit_listings();

    if (access(peer, R_OK) == 0) {
        against_peer(peer);
    } else {
        printf("SKIP: no peer at %s\n", peer);
    }

    if (failures > 0) {
        printf("FAIL: %d of %d checks on the FTP Kit and ftpfs\n", failures, checks);
        return 1;
    }

    printf("PASS: %d checks on the FTP Kit and ftpfs (replies, commands, EPSV, PASV, PWD, "
           "times, MLSD and ls -l; FTP in the clear, an older server, explicit and implicit "
           "FTPS against tools/ftppeer.py)\n", checks);
    return 0;
}
