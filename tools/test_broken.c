/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * Broken files and packets, given to the code that reads them
 * (`docs/security.md` X3).
 *
 *     test_broken INPUTS KEPT SECONDS [SEED [READER]]
 *     test_broken --one READER FILE
 *
 * Each reader has a folder of good inputs in INPUTS. It is given them changed,
 * SECONDS long, in a process of its own. A read or a write past the end, an
 * undefined operation, memory never given back and a round over `SLOW_MS` are
 * faults: the input goes into INPUTS/../faults. Those kept from earlier faults,
 * in KEPT, are given first, as they are.
 */
#include <dirent.h>
#include <errno.h>
#include <execinfo.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include "broken/broken.h"

#define PAGE       16384u               /* of an Apple processor, and a multiple of Intel's */
#define INPUT_MOST (4u << 20)
#define ROOMS      8u
#define ROOM_MOST  (4u << 20)
#define MEMORY_MOST (256u << 20)        /* a reader's memory at one time */
#define FAULTS_MOST 5u                  /* of one reader, then it is left */
#define SLOW_MS    4000
#define MOST_AT_ONCE 10u

/* What a reader's process and the one that watches it both see. */
struct shared {
    volatile uint64_t round;
    volatile uint64_t inputs;           /* given to it whole */
    volatile size_t   length;
    volatile int      reading;
    char              said[128];
    uint8_t           input[INPUT_MOST];
};

struct input { uint8_t *bytes; size_t n; };

/* A signal ends the process at once: the checks' own handler can hang in it. */
const char *__ubsan_default_options(void);
const char *__ubsan_default_options(void)
{
    return "handle_segv=0:handle_sigbus=0:handle_abort=0:handle_sigill=0:handle_sigfpe=0:handle_sigtrap=0";
}

static struct shared *now;
static uint64_t       dice;

static uint64_t rnd(void)
{
    dice ^= dice << 13;
    dice ^= dice >> 7;
    dice ^= dice << 17;
    return dice;
}

static size_t below(size_t n) { return n == 0 ? 0 : (size_t)(rnd() % n); }

static void stop(const char *why)
{
    snprintf(now->said, sizeof now->said, "%s", why);
    abort();
}

/* ---- Memory that ends at a page nobody may touch. ---- */

static uint8_t *guarded(size_t bytes)
{
    size_t   whole = (bytes + PAGE - 1) / PAGE * PAGE;
    uint8_t *at = mmap(NULL, whole + PAGE, PROT_READ | PROT_WRITE,
                       MAP_PRIVATE | MAP_ANON, -1, 0);

    if (at == MAP_FAILED || mprotect(at + whole, PAGE, PROT_NONE) != 0) {
        perror("test_broken: memory");
        _exit(3);
    }

    return at + whole;
}

static uint8_t *room_end[ROOMS];
static unsigned rooms_used;

void *broken_room(size_t bytes)
{
    if (rooms_used == ROOMS || bytes > ROOM_MOST) stop("the test asked for too much room");

    if (room_end[rooms_used] == NULL) room_end[rooms_used] = guarded(ROOM_MOST);

    uint8_t *p = room_end[rooms_used++] - (bytes + 15) / 16 * 16;

    memset(p, 0xa5, bytes < 4096 ? bytes : 4096);
    return p;
}

void broken_look(const void *p, size_t bytes)
{
    static volatile uint8_t sum;
    const uint8_t *b = p;

    for (size_t i = 0; i < bytes; i++) sum += b[i];
}

const uint8_t *broken_piece(const uint8_t *in, size_t n, size_t *at, size_t *length)
{
    if (n - *at < 2) return NULL;

    size_t want = (size_t)in[*at] | (size_t)in[*at + 1] << 8;

    *at += 2;
    if (want > n - *at) want = n - *at;

    /* Copied, so the piece ends at an unreadable page as a whole input does. */
    static uint8_t *end;

    if (end == NULL) end = guarded(65536);

    uint8_t *piece = end - want;

    memcpy(piece, in + *at, want);
    *at += want;
    *length = want;
    return piece;
}

/* In front of each piece: how long it is, and that it is one of ours. */
struct piece { size_t bytes; uint64_t mark; };

#define MARK 0x6b6f736d6f732121ull

static size_t held, pieces, last_bytes;

void *broken_malloc(size_t bytes)
{
    if (bytes > MEMORY_MOST || held + bytes > MEMORY_MOST) return NULL;

    size_t   body = (bytes + 15) / 16 * 16;
    size_t   whole = (body + sizeof(struct piece) + PAGE - 1) / PAGE * PAGE;
    uint8_t *end = guarded(whole);
    uint8_t *p = end - body;
    struct piece *head = (struct piece *)(void *)p - 1;

    head->bytes = bytes;
    head->mark = MARK;
    memset(p, 0xa5, bytes < 4096 ? bytes : 4096);
    held += bytes;
    pieces++;
    last_bytes = bytes;
    return p;
}

void broken_free(void *p)
{
    if (p == NULL) return;

    struct piece *head = (struct piece *)p - 1;

    if (head->mark != MARK) stop("freed something that is not a piece of memory");

    size_t   body = (head->bytes + 15) / 16 * 16;
    size_t   whole = (body + sizeof *head + PAGE - 1) / PAGE * PAGE;
    uint8_t *base = (uint8_t *)p + body - whole;

    held -= head->bytes;
    pieces--;
    munmap(base, whole + PAGE);
}

void *broken_calloc(size_t count, size_t bytes)
{
    if (bytes != 0 && count > MEMORY_MOST / bytes) return NULL;

    void *p = broken_malloc(count * bytes);

    if (p != NULL) memset(p, 0, count * bytes);
    return p;
}

void *broken_realloc(void *p, size_t bytes)
{
    if (p == NULL) return broken_malloc(bytes);

    void *to = broken_malloc(bytes);

    if (to == NULL) return NULL;

    size_t had = ((struct piece *)p - 1)->bytes;

    memcpy(to, p, had < bytes ? had : bytes);
    broken_free(p);
    return to;
}

/* ---- Changing an input. ---- */

static const uint32_t telling[] = {
    0, 1, 2, 7, 8, 0x3f, 0x40, 0x7f, 0x80, 0xfe, 0xff, 0x100, 0x7fff, 0x8000, 0xfffe, 0xffff,
    0x10000, 0x7ffffff0, 0x7fffffff, 0x80000000, 0xfffffff0, 0xfffffffe, 0xffffffff,
};

/* A place to change: most of a disk is empty, and nothing reads that. */
static size_t place(const uint8_t *b, size_t n)
{
    size_t at = below(n);

    for (unsigned i = 0; i < 40 && b[at] == 0; i++) at = below(n);

    /* Beside what is there as often as on it. */
    if (rnd() % 3 == 0) at = (at + below(16)) % n;
    return at;
}

static void put(uint8_t *b, size_t n, size_t at, uint32_t v, unsigned bytes, bool big)
{
    for (unsigned i = 0; i < bytes && at + i < n; i++) {
        b[at + i] = (uint8_t)(v >> 8 * (big ? bytes - 1 - i : i));
    }
}

static size_t change(uint8_t *b, size_t n, const struct input *others, unsigned count)
{
    unsigned times = 1u + (unsigned)below(rnd() % 4 == 0 ? 24 : 4);

    while (times-- > 0) {
        if (n == 0) {
            b[0] = (uint8_t)rnd();
            n = 1;
        }

        size_t at = place(b, n);
        size_t run = 1 + below(rnd() % 4 == 0 ? 300 : 12);

        switch (rnd() % 12) {
        case 0: case 1: b[at] ^= (uint8_t)(1u << below(8)); break;
        case 2: b[at] = (uint8_t)rnd(); break;
        case 3: b[at] = (uint8_t)(b[at] + 1 - below(3)); break;
        case 4: case 5: case 6: {
            uint32_t v = telling[below(sizeof telling / sizeof *telling)];

            if (rnd() % 4 == 0) v = (uint32_t)(n - at + below(5) - 2);
            put(b, n, at, v, 1u << below(3), rnd() % 2 == 0);
            break;
        }
        case 7:                                     /* cut short */
            n = rnd() % 3 == 0 ? at : n - (run < n ? run : n);
            break;
        case 8:                                     /* a run taken out */
            if (run > n - at) run = n - at;
            memmove(b + at, b + at + run, n - at - run);
            n -= run;
            break;
        case 9:                                     /* a run said twice */
            if (run > n - at) run = n - at;
            if (n + run > INPUT_MOST) break;
            memmove(b + at + run, b + at, n - at);
            n += run;
            break;
        case 10: {                                  /* a run from another */
            const struct input *o = &others[below(count)];
            size_t from = below(o->n);

            if (run > n - at) run = n - at;
            if (run > o->n - from) run = o->n - from;
            memcpy(b + at, o->bytes + from, run);
            break;
        }
        default:
            if (run > n - at) run = n - at;
            memset(b + at, rnd() % 2 == 0 ? 0xff : (int)below(256), run);
            break;
        }
    }

    return n;
}

/* ---- The inputs. ---- */

static unsigned load(const char *folder, const char *name, struct input **out)
{
    char path[1024];
    unsigned count = 0;

    *out = NULL;
    snprintf(path, sizeof path, "%s/%s", folder, name);

    DIR *d = opendir(path);

    if (d == NULL) return 0;

    for (struct dirent *e; (e = readdir(d)) != NULL;) {
        struct stat st;

        if (e->d_name[0] == '.') continue;
        snprintf(path, sizeof path, "%s/%s/%s", folder, name, e->d_name);

        int fd = open(path, O_RDONLY);

        if (fd < 0) continue;

        if (fstat(fd, &st) == 0 && st.st_size > 0 && st.st_size <= (off_t)INPUT_MOST) {
            uint8_t *b = malloc((size_t)st.st_size);

            if (read(fd, b, (size_t)st.st_size) == st.st_size) {
                *out = realloc(*out, (count + 1) * sizeof **out);
                (*out)[count].bytes = b;
                (*out)[count++].n = (size_t)st.st_size;
            }
        }
        close(fd);
    }

    closedir(d);
    return count;
}

/* ---- One reader's process. ---- */

static uint8_t *input_end;

static void give(const struct broken_reader *r, const uint8_t *b, size_t n)
{
    uint8_t *in = input_end - n;

    if (b != now->input) memcpy(now->input, b, n);
    now->length = n;
    memcpy(in, now->input, n);
    rooms_used = 0;
    now->reading = 1;
    r->read(in, n);

    if (pieces != 0) {
        char why[100];

        snprintf(why, sizeof why, "%zu pieces of memory not given back, %zu bytes, the last taken %zu",
                 pieces, held, last_bytes);
        stop(why);
    }
    if (memcmp(in, now->input, n) != 0) stop("the input was written over");
    now->reading = 0;
    now->round++;
}

static void run(const struct broken_reader *r, const char *inputs, const char *kept,
                double seconds, uint64_t seed)
{
    struct input *good, *old;
    unsigned goods = load(inputs, r->name, &good), olds = load(kept, r->name, &old);
    uint64_t first = now->round;

    input_end = guarded(INPUT_MOST);
    now->inputs = goods + olds;

    for (uint64_t i = first; i < goods + olds; i++) {
        const struct input *in = i < olds ? &old[i] : &good[i - olds];

        give(r, in->bytes, in->n);
    }

    if (goods == 0) _exit(2);

    struct timespec t0, t;

    clock_gettime(CLOCK_MONOTONIC, &t0);

    for (;;) {
        /* Each round's changes follow from its number, whatever stopped before. */
        dice = (seed + 1) * 0x9e3779b97f4a7c15ull ^ (now->round + 1) * 0xbf58476d1ce4e5b9ull;
        if (dice == 0) dice = 1;
        rnd();
        rnd();

        const struct input *in = &good[below(goods)];

        memcpy(now->input, in->bytes, in->n);
        give(r, now->input, change(now->input, in->n, good, goods));

        if (now->round % 16 == 0) {
            clock_gettime(CLOCK_MONOTONIC, &t);
            if ((double)(t.tv_sec - t0.tv_sec) + (double)(t.tv_nsec - t0.tv_nsec) / 1e9 > seconds) _exit(0);
        }
    }
}

/* ---- Watching them all. ---- */

struct job {
    const struct broken_reader *reader;
    struct shared *shared;
    pid_t    pid;
    unsigned faults;
    uint64_t round;                     /* where it was, and since when */
    int64_t  since, started;
    double   left;                      /* seconds it still has */
    bool     done;
    int      log;
};

static int64_t ms(void)
{
    struct timespec t;

    clock_gettime(CLOCK_MONOTONIC, &t);
    return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

static void start(struct job *j, const char *inputs, const char *kept, uint64_t seed)
{
    int ends[2];

    if (pipe(ends) != 0) { perror("pipe"); exit(3); }

    j->shared->reading = 0;
    j->shared->said[0] = '\0';
    j->round = j->shared->round;
    j->since = j->started = ms();
    j->pid = fork();

    if (j->pid == 0) {
        now = j->shared;
        dup2(ends[1], 2);
        close(ends[0]);
        close(ends[1]);
        run(j->reader, inputs, kept, j->left, seed);
        _exit(0);
    }

    close(ends[1]);
    j->log = ends[0];
}

static void keep(struct job *j, const char *inputs, const char *why)
{
    char path[1024], said[1024] = "";
    ssize_t n = read(j->log, said, sizeof said - 1);

    said[n > 0 ? n : 0] = '\0';
    if (strchr(said, '\n') != NULL) *strchr(said, '\n') = '\0';

    snprintf(path, sizeof path, "%s/../faults", inputs);
    mkdir(path, 0755);
    snprintf(path, sizeof path, "%s/../faults/%s-%llu", inputs, j->reader->name,
             (unsigned long long)j->shared->round);

    FILE *f = fopen(path, "wb");

    if (f != NULL) {
        fwrite(j->shared->input, 1, j->shared->length, f);
        fclose(f);
    }

    printf("FAULT %s, round %llu, %zu bytes: %s%s%s%s%s\n      %s\n", j->reader->name,
           (unsigned long long)j->shared->round, j->shared->length, why,
           said[0] != '\0' ? ": " : "", said, j->shared->said[0] != '\0' ? ": " : "",
           j->shared->said, path);
    fflush(stdout);
}

/* Where it stopped, for `--one`. */
static void where(int sig, siginfo_t *info, void *context)
{
    (void)context;
    void *at[30];

    if (now->said[0] != '\0') fprintf(stderr, "%s\n", now->said);
    fprintf(stderr, "%s at %p\n", strsignal(sig), info->si_addr);
    backtrace_symbols_fd(at, backtrace(at, 30), 2);
    _exit(1);
}

int main(int argc, char **argv)
{
    if (argc == 3 && strcmp(argv[1], "--make") == 0) {
        now = calloc(1, sizeof *now);
        broken_make(argv[2]);
        return 0;
    }

    if (argc == 4 && strcmp(argv[1], "--one") == 0) {
        struct stat st;
        int fd = open(argv[3], O_RDONLY);

        now = calloc(1, sizeof *now);
        if (fd < 0 || fstat(fd, &st) != 0 || st.st_size > (off_t)INPUT_MOST) return 3;
        if (read(fd, now->input, (size_t)st.st_size) != st.st_size) return 3;
        input_end = guarded(INPUT_MOST);
        static const int signals[] = { SIGSEGV, SIGBUS, SIGABRT, SIGALRM };
        struct sigaction act = { .sa_sigaction = where, .sa_flags = SA_SIGINFO };

        for (unsigned i = 0; i < 4; i++) sigaction(signals[i], &act, NULL);
        alarm(SLOW_MS / 1000);

        for (unsigned i = 0; i < broken_reader_count; i++) {
            if (strcmp(broken_readers[i].name, argv[2]) != 0) continue;
            give(&broken_readers[i], now->input, (size_t)st.st_size);
            printf("%s read it\n", argv[2]);
            return 0;
        }
        return 3;
    }

    if (argc < 4) {
        fprintf(stderr, "usage: test_broken INPUTS KEPT SECONDS [SEED [READER]]\n");
        return 3;
    }

    const char *inputs = argv[1], *kept = argv[2];
    double      seconds = atof(argv[3]);
    uint64_t    seed = argc > 4 ? strtoull(argv[4], NULL, 0) : 1;
    struct job *jobs = calloc(broken_reader_count, sizeof *jobs);
    unsigned    count = 0, running = 0, next = 0, left = 0, faults = 0;
    uint64_t    rounds = 0;
    const char *jobs_word = getenv("BROKEN_AT_ONCE");
    unsigned    at_once = jobs_word != NULL ? (unsigned)atoi(jobs_word) : MOST_AT_ONCE;

    if (at_once < 1 || at_once > MOST_AT_ONCE) at_once = MOST_AT_ONCE;

    for (unsigned i = 0; i < broken_reader_count; i++) {
        if (argc > 5 && strcmp(argv[5], broken_readers[i].name) != 0) continue;

        struct job *j = &jobs[count++];

        j->reader = &broken_readers[i];
        j->left = seconds;
        j->shared = mmap(NULL, sizeof *j->shared, PROT_READ | PROT_WRITE,
                         MAP_SHARED | MAP_ANON, -1, 0);
        if (j->shared == MAP_FAILED) { perror("mmap"); return 3; }
    }

    for (left = count; left > 0;) {
        while (running < at_once && next < count) {
            start(&jobs[next++], inputs, kept, seed);
            running++;
        }

        usleep(20000);

        for (unsigned i = 0; i < next; i++) {
            struct job *j = &jobs[i];
            int status;

            if (j->done) continue;

            bool slow = false;

            if (j->shared->round != j->round) {
                j->round = j->shared->round;
                j->since = ms();
            } else if (j->shared->reading && ms() - j->since > SLOW_MS) {
                kill(j->pid, SIGKILL);
                waitpid(j->pid, &status, 0);
                slow = true;
            }

            if (!slow && waitpid(j->pid, &status, WNOHANG) != j->pid) continue;

            bool ended = !slow && WIFEXITED(status) && WEXITSTATUS(status) == 0;

            if (!ended) {
                char why[64];

                if (slow) snprintf(why, sizeof why, "not done after %d ms", SLOW_MS);
                else if (WIFSIGNALED(status)) snprintf(why, sizeof why, "%s", strsignal(WTERMSIG(status)));
                else snprintf(why, sizeof why, WEXITSTATUS(status) == 2 ? "it has no inputs"
                                                                        : "it ended by itself");

                keep(j, inputs, why);
                faults++;
                j->faults++;
                j->left -= (double)(ms() - j->started) / 1000;
                j->shared->round++;
            }

            close(j->log);

            if (!ended && j->faults < FAULTS_MOST && j->left > 0
                && !(WIFEXITED(status) && WEXITSTATUS(status) != 1)) {
                start(j, inputs, kept, seed);
                continue;
            }

            j->done = true;
            running--;
            left--;
            rounds += j->shared->round;
            printf("%-28s %9llu rounds from %3llu inputs%s\n", j->reader->name,
                   (unsigned long long)j->shared->round, (unsigned long long)j->shared->inputs,
                   j->faults > 0 ? "   FAULTS" : "");
            fflush(stdout);
        }
    }

    printf("%s: %llu broken inputs given to %u readers from seed %llu, %u faults\n",
           faults == 0 ? "PASS" : "FAIL", (unsigned long long)rounds, count,
           (unsigned long long)seed, faults);
    return faults == 0 ? 0 : 1;
}
