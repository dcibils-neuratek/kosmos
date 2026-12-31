/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **`/Running/llm`: the one process that holds a language model**
 * (`docs/xavier.md` X3, `llmproto.h`). Xavier asks it, and so will anything
 * else that wants an answer from a model: there is one model in memory and
 * one attention cache, rather than a copy of either in every application -
 * the premise in `CLAUDE.md`, kits and servers supplying and applications
 * orchestrating.
 *
 * What it is made of is the system's: the LLM Kit (`user/kits/llm/`) does
 * the arithmetic, and the disk server's own door reaches `/Home/Models` and
 * nothing else (`diskfs.c`'s doors), so the server can read a model and no
 * other file on the disk.
 *
 * **It never makes a caller wait behind work.** A LOAD's reply is held while
 * the file comes in, a piece at a time; an ASK is answered at once with the
 * answer's region, and the tokens are made one at a time between messages;
 * a WAIT is held until the answer has moved. The loop receives without
 * waiting while there is work, and blocks only when there is none - `design.md`
 * §2's rule, that nothing on the desktop waits on a server.
 *
 * **The answer never travels in a message** (`CLAUDE.md`, *Control by
 * message, data by shared memory*): tokens recur at the model's rate, so
 * their text accumulates in a region (`llmring.h`) the asker maps, and WAIT
 * carries only how far it has got.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "ended.h"
#include "kosmos.h"
#include "appproto.h"
#include "diskproto.h"
#include "diskask.h"
#include "llmproto.h"
#include "llmring.h"
#include "llminside.h"
#include "../init/say.h"
#include "kits/llm/llm_core.h"
#include "kits/llm/llm_gpu.h"
#include "kits/compute/compute_core.h"
#include "gpuproto.h"
#ifdef LLM_VK
#include "kits/llm/llm_vk.h"
#endif

void llm_server(long running_cap, long models_disk_ep, long console_ep, long models_drive_ep,
                long gpu_ep);

/*
 * **Where the models are** (`docs/xavier.md`, *Where the models live*):
 * `/Models`, a drive of their own, on a machine started with one - and
 * `/Home/Models`, through the disk server's door, on a machine without, as
 * every machine with one disk is. init decides, by which it hands over.
 */
static const char *models_root = "/Home/Models";
#define PIECE_BYTES   (4u * 1024u * 1024u)  /* a model read this much at a time */
#define DEFAULT_TOKENS 128u
#define WAITERS       16u                   /* WAITs held at once; more answered now */
#define ALLOCS        64u                   /* the kit's tables, a region each */

_Static_assert(sizeof(struct llm_request) == 1696, "llm_request is 1696 bytes");
_Static_assert(sizeof(struct llm_reply) == 1040, "llm_reply is 1040 bytes, as llm.lua reads it");
_Static_assert(__builtin_offsetof(struct llm_reply, read_stage_us) == 912, "the stages at 912");
_Static_assert(sizeof(struct llm_asker) == 56, "an asker is 56 bytes");
_Static_assert(LLM_LOOPS_AUTO == LLM_KIT_LOOPS_AUTO && LLM_LOOPS_PLAIN == LLM_KIT_LOOPS_PLAIN
               && LLM_LOOPS_BASE == LLM_KIT_LOOPS_BASE && LLM_LOOPS_AVX2 == LLM_KIT_LOOPS_AVX2,
               "the protocol's loops are the kit's");

/* ------------------------------------------------------------------------
 * **Where the model runs** (`docs/xavier.md`, *Settings*): the server's, for
 * every application that asks, kept in a file beside the models - the one
 * folder this server can reach - and in force from the next question.
 * --------------------------------------------------------------------- */

#define SETTINGS_FILE  "llm.settings"
#define SETTINGS_MAGIC 0x534d4c4cu          /* "LLMS", then the struct */

struct settings_file {
    uint32_t magic, size;
    struct llm_settings s;
};

static struct llm_settings settings;        /* zero: Auto everywhere */
static uint32_t processors = 1, cores = 1;  /* this machine */
static uint32_t ran_cores = 1, ran_loops;   /* the last answer */
static uint32_t ran_gpu;                    /* LLM_GPU_* bits the last answer used */

/* Where an answer's GPU time went, said in the log when it ends: the runs,
 * the time from asking to the fence reached, the part of it spent asking,
 * and the polls. */
static struct { uint64_t runs, run_us, ask_us, polls, product_us, feed_us, already; } gpu_time;
static uint32_t run_fence;                   /* the run begun, and when */
static unsigned long run_began;
static uint32_t gpu_have;                   /* LLM_GPU_* bits there is a GPU for */

static long console = -1;
static unsigned long counter_hz = 62500000ul;
static struct diskask disk = { .ep = -1 };

static uint64_t micros(unsigned long counts)
{
    return (uint64_t)(counts / counter_hz) * 1000000ull
           + (uint64_t)(counts % counter_hz) * 1000000ull / counter_hz;
}

/* The kit's clock for its stages (`llm_clock`): the counter, in counts,
 * which `micros` turns into time when a reply carries them. */
static uint64_t stage_clock(void)
{
    return kosmos_ticks();
}

/* ------------------------------------------------------------------------
 * Memory: every table the kit asks for is a region of its own, so a model
 * let go gives every page back - the kit's tables, the attention cache and
 * the file - without a heap to fragment between one model and the next.
 * --------------------------------------------------------------------- */

struct block {
    long          cap;
    unsigned long at, pages;
};

static struct block blocks[ALLOCS];
static unsigned n_blocks;

static bool region(struct block *b, uint64_t bytes)
{
    long at;

    b->pages = (unsigned long)((bytes + 4095u) / 4096u);

    if (b->pages == 0) b->pages = 1;

    if ((b->cap = kosmos_mem_create(b->pages)) < 0) return false;

    if ((at = kosmos_mem_map(b->cap)) < 0) {
        kosmos_cap_drop(b->cap);
        b->cap = -1;
        return false;
    }

    b->at = (unsigned long)at;
    return true;
}

static void region_drop(struct block *b)
{
    if (b->cap >= 0) {
        kosmos_share_unmap(b->at, b->pages);
        kosmos_cap_drop(b->cap);
    }

    b->cap = -1;
}

/* The kit's allocator: zeroed pages, as a fresh region always is. */
static void *kit_alloc(void *ctx, size_t bytes)
{
    (void)ctx;

    if (n_blocks == ALLOCS || !region(&blocks[n_blocks], bytes)) return NULL;

    return (void *)(uintptr_t)blocks[n_blocks++].at;
}

/* ------------------------------------------------------------------------
 * The model, and what is being done with it.
 * --------------------------------------------------------------------- */

static struct {
    uint32_t state;
    struct llm_model m;
    struct block file;
    char     name[LLM_NAME_MAX];
    char     why[LLM_WHY_MAX];
    uint64_t size, loaded;
    unsigned long load_began;
    uint64_t load_us;
    uint64_t loader;                    /* the caller held in LOAD, or 0 */
} model = { .file = { .cap = -1 } };

static struct block piece = { .cap = -1 };

static struct {
    bool     on;                        /* an answer is being made */
    uint32_t process;                   /* the one that asked; 0: not known */
    struct block region;
    struct llm_answer *head;
    char    *data;
    int32_t *prompt;                    /* the model's n_ctx, from the kit's room */
    uint32_t prompt_n, prompt_at;       /* tokens, and how many are read */
    uint32_t kept;                      /* of the conversation, already held */
    uint32_t max_tokens, flags, made;
    uint32_t seed;                      /* 0: the likeliest each time */
    uint64_t rng;                       /* `llm_sample`'s state, from it */

    /*
     * The answer's bytes as made, and as shown. They part only while the
     * end of what is made could be the start of a stop text: that much is
     * held back, so text a stop would take away was never in `written`,
     * which only grows (`llmring.h`).
     */
    uint32_t made_bytes, searched;
    char     stop[LLM_STOPS][LLM_STOP_MAX];
    uint32_t stop_n[LLM_STOPS];
    int32_t  next;                      /* the token to feed next, or -1 */
    unsigned long asked, began_answer, first_at;
    uint64_t prompt_us, answer_us, first_us;
    uint64_t stage_at_ask[LLM_STAGES_MAX];      /* the kit's stage counts as it was asked */
    uint64_t stage_at_answer[LLM_STAGES_MAX];   /* ... and as its question was read      */
    uint64_t answers;
} ans = { .region = { .cap = -1 } };

/*
 * What the cache holds (`llm_core.h`, `struct llm_held`), from the kit's
 * own allocator, so it goes with the model; and a conversation handed in a
 * region, copied here before it is read, so the asker cannot change it
 * under the tokenizer.
 */
static struct llm_held held;
static struct block conversation = { .cap = -1 };

static uint64_t waiters[WAITERS];
static uint32_t waiting_since[WAITERS];

/* ------------------------------------------------------------------------
 * **Who has asked, and how much** (the LLM Monitor): by the kernel's name
 * for the process each message came from, never the message's own word.
 * --------------------------------------------------------------------- */

static unsigned long started;               /* the counter, at the start  */
static uint64_t read_total, written_total, refused_total;
static struct llm_asker askers[LLM_ASKERS];
static int answering = -1, loading_for = -1; /* `askers` index, or -1 */
static struct sender_info last_sender;      /* of the message being answered */
static bool last_sender_known;

static uint64_t up_us(void);

/* The row for the process that sent the message being answered: found by
 * name, or made, in place of the one asked longest ago. */
static int asker(void)
{
    int slot = -1, oldest = 0;

    if (!last_sender_known) return -1;

    for (unsigned i = 0; i < LLM_ASKERS; i++) {
        if (askers[i].name[0] == '\0') {
            if (slot < 0) slot = (int)i;
            continue;
        }

        if (strncmp(askers[i].name, last_sender.name, LLM_ASKER_NAME) == 0) {
            askers[i].id = last_sender.id;
            askers[i].last_us = up_us();
            return (int)i;
        }

        if (askers[i].last_us < askers[oldest].last_us) oldest = (int)i;
    }

    if (slot < 0) {
        slot = oldest;
        if (slot == answering) answering = -1;
        if (slot == loading_for) loading_for = -1;
    }

    memset(&askers[slot], 0, sizeof askers[slot]);
    memcpy(askers[slot].name, last_sender.name,
           sizeof last_sender.name < LLM_ASKER_NAME ? sizeof last_sender.name : LLM_ASKER_NAME);
    askers[slot].name[LLM_ASKER_NAME - 1] = '\0';
    askers[slot].id = last_sender.id;
    askers[slot].last_us = up_us();
    return slot;
}

static uint64_t up_us(void)
{
    return micros(kosmos_ticks() - started);
}

static const char *vk_name(void);      /* the Vulkan device's name, or NULL */
static void vk_said(void);

static void put(char *to, size_t room, const char *from, size_t n)
{
    memset(to, 0, room);
    memcpy(to, from, n < room - 1 ? n : room - 1);
}

/* Everything a reply says about the server, the model and the last answer. */
static void describe(struct llm_reply *rp)
{
    rp->state = model.state;
    put(rp->model, sizeof rp->model, model.name, strlen(model.name));
    put(rp->why, sizeof rp->why, model.why, strlen(model.why));
    rp->model_bytes = model.size;
    rp->loaded_bytes = model.loaded;
    rp->load_us = model.load_us;

    if (model.state == LLM_STATE_READY || model.state == LLM_STATE_ANSWERING) {
        put(rp->title, sizeof rp->title, model.m.name.s ? model.m.name.s : "", model.m.name.n);
        put(rp->arch, sizeof rp->arch, model.m.arch.s ? model.m.arch.s : "", model.m.arch.n);
        rp->n_layer = model.m.n_layer;
        rp->n_embd = model.m.n_embd;
        rp->n_vocab = model.m.n_vocab;
        rp->n_ctx = model.m.n_ctx;
    }

    if (model.state == LLM_STATE_READY || model.state == LLM_STATE_ANSWERING) {
        rp->held_tokens = model.m.n_past;
    }

    rp->settings = settings;
    rp->processors = processors;
    rp->cores = cores;
    rp->loops_have = llm_loops_have();
    rp->gpu_have = gpu_have;
    if (vk_name()) put(rp->gpu, sizeof rp->gpu, vk_name(), strlen(vk_name()));
    else if (gpu_have) put(rp->gpu, sizeof rp->gpu, "Intel HD Graphics", 17);
    rp->ran_cores = ran_cores;
    rp->ran_loops = ran_loops;
    rp->ran_gpu = ran_gpu;

    rp->kept_tokens = ans.kept;
    rp->prompt_tokens = ans.prompt_n;
    rp->answer_tokens = ans.made;
    rp->prompt_us = ans.prompt_us;
    rp->answer_us = ans.answer_us;
    rp->first_us = ans.first_us;
    rp->answers = ans.answers;

    /* The stages: the question's from the ask to its last batch, and the
     * answer's from there - or to now, while it is still being read. */
    for (uint32_t s = 0; s < LLM_STAGES_MAX; s++) {
        uint64_t now = model.m.stage_counts[s];
        uint64_t answer_at = ans.began_answer != 0 ? ans.stage_at_answer[s] : now;

        rp->read_stage_us[s] = micros((unsigned long)(answer_at - ans.stage_at_ask[s]));
        rp->write_stage_us[s] = micros((unsigned long)(now - answer_at));
    }

    if (ans.head != NULL) {
        rp->written = ans.head->written;
        rp->ended = ans.head->ended;
    }

    rp->up_us = up_us();
    rp->read_tokens = read_total;
    rp->written_tokens = written_total;
    rp->answering = ans.on && answering >= 0 ? (uint32_t)answering + 1u : 0u;
    rp->loading_for = model.state == LLM_STATE_LOADING && loading_for >= 0
                      ? (uint32_t)loading_for + 1u : 0u;
    rp->refused = (uint32_t)refused_total;
    memcpy(rp->askers, askers, sizeof askers);
}

static void send(uint64_t to, uint32_t error, long cap)
{
    static struct message out;
    struct llm_reply *rp = (struct llm_reply *)(void *)out.data;

    memset(&out, 0, sizeof out);
    out.length = sizeof *rp;
    out.cap_plus_one = cap >= 0 ? (uint32_t)cap + 1u : 0u;
    rp->error = error;
    describe(rp);
    (void)kosmos_reply(to, &out);
}

/* Every WAIT whose answer has moved past where it was, or ended. */
static void wake_waiters(bool all)
{
    for (unsigned i = 0; i < WAITERS; i++) {
        if (waiters[i] != 0
            && (all || ans.head == NULL || ans.head->written > waiting_since[i]
                || ans.head->ended)) {
            send(waiters[i], ans.head ? LLM_OK : LLM_ERR_NO_ANSWER, -1);
            waiters[i] = 0;
        }
    }
}

/* ------------------------------------------------------------------------
 * Loading: the file into one region, a piece at a time, then the kit.
 * --------------------------------------------------------------------- */

static void gpu_unload(void);
static void streams_forget(void);
static void vk_unload(void);

static void unload(void)
{
    gpu_unload();                       /* the GPU let go of the weights first */
    vk_unload();
    for (unsigned i = 0; i < n_blocks; i++) region_drop(&blocks[i]);

    n_blocks = 0;
    region_drop(&model.file);
    memset(&model.m, 0, sizeof model.m);
    memset(&held, 0, sizeof held);
    streams_forget();
    ans.prompt = NULL;
    model.state = LLM_STATE_EMPTY;
    model.size = model.loaded = 0;
}

static void load_done(uint32_t error)
{
    if (error != LLM_OK) {
        unload();
    } else {
        model.state = LLM_STATE_READY;
        model.load_us = micros(kosmos_ticks() - model.load_began);
        say_joined(console, "llm: ", model.name,
                   model.m.loops == LLM_KIT_LOOPS_AVX2 ? " is ready, its loops in "
                                                         "AVX2\n"
                                                       : " is ready\n");
    }

    if (model.loader != 0) {
        send(model.loader, error, -1);
        model.loader = 0;
    }
}

/* A name in /Home/Models: one name, never a path out of it. */
static bool good_name(const char *name)
{
    size_t n = 0;

    while (n < LLM_NAME_MAX && name[n] != '\0') n++;

    if (n == 0 || n == LLM_NAME_MAX) return false;

    if (strcmp(name, ".") == 0 || strcmp(name, "..") == 0) return false;

    return memchr(name, '/', n) == NULL;
}

static uint32_t load_begin(const char *name)
{
    char path[DISK_PATH_MAX];
    uint64_t size;
    uint32_t e;

    if (!good_name(name)) {
        snprintf(model.why, sizeof model.why, "a model is a file's name in %s, not a path",
                 models_root);
        return LLM_ERR_NO_FILE;
    }

    /*
     * The folder, made where it is not - a disk that has never held a model
     * - here rather than at start: the disk is asked only when somebody
     * wants a model, so a server that asks for nothing never waits on it.
     */
    if (strcmp(models_root, "/Home/Models") == 0) {
        (void)diskask(&disk, DISK_OP_MKDIR, "/Home", 0, 0, 0, -1, NULL, 0);
    }
    (void)diskask(&disk, DISK_OP_MKDIR, models_root, 0, 0, 0, -1, NULL, 0);
    snprintf(path, sizeof path, "%s/%s", models_root, name);

    /* The file is looked for before the model held is let go: a name
     * mistyped costs a refusal, not the model already loaded. */
    e = diskask(&disk, DISK_OP_GETATTR, path, 0, 0, 0, -1, NULL, 0);

    if (e != DISK_OK || diskask_said(&disk)->node.kind != DISK_KIND_FILE) {
        const struct disk_reply *rp = diskask_said(&disk);

        /* The disk's own words when it has some - a door shut, say - and
         * otherwise the file is simply not there. */
        if (e == DISK_ERR_NO_DISK && rp->length > 0 && rp->length < DISK_DATA_MAX) {
            put(model.why, sizeof model.why, rp->u.data, rp->length);
        } else {
            snprintf(model.why, sizeof model.why, "no %s in %s", name, models_root);
        }

        return LLM_ERR_NO_FILE;
    }

    size = diskask_said(&disk)->node.size;
    unload();
    put(model.name, sizeof model.name, name, strlen(name));
    model.why[0] = '\0';
    model.size = size;

    if (!region(&model.file, model.size)
        || (piece.cap < 0 && !region(&piece, PIECE_BYTES))) {
        region_drop(&model.file);
        snprintf(model.why, sizeof model.why, "no room for %llu bytes",
                 (unsigned long long)model.size);
        return LLM_ERR_NO_MEMORY;
    }

    model.state = LLM_STATE_LOADING;
    model.loaded = 0;
    model.load_began = kosmos_ticks();
    return LLM_OK;
}

/* ------------------------------------------------------------------------
 * **The GPU** (`docs/xavier.md`, *X7, the GPU: the design*, G3): the kit's
 * GPU path (`llm_gpu.c`) given a device that is the GPU's driver, behind
 * `/Devices/gpu`. The weights stay in the model's region and the GPU reads
 * them there, each one imported the first time a product needs it - a run
 * of the region's pages, not all of them (G2); the inputs and the sums are
 * small buffers of this server's own. A product is one message and a fence.
 *
 * **Which products go**: a question's (more than one input) when Settings
 * says to read questions there, an answer's (one) when it says to write
 * them - and whatever the kernel cannot take stays on the processor. The
 * sums are the processor's to the bit, so the answer is the same either
 * way; only where the time goes differs.
 * --------------------------------------------------------------------- */

static long gpu_ep = -1;
static struct llm_gpu gpu;
static bool gpu_began;

static uint32_t gpu_ask(const void *req, size_t len, long pass, struct gpu_reply *out)
{
    static struct message msg, rep;

    memset(&msg, 0, sizeof msg);
    memset(out, 0, sizeof *out);
    msg.length = (uint32_t)len;
    msg.cap_plus_one = pass >= 0 ? (uint32_t)pass + 1u : 0u;
    memcpy(msg.data, req, len);

    if (gpu_ep < 0 || kosmos_call(gpu_ep, &msg, &rep) != 0 || rep.length < sizeof *out) {
        out->error = ~0u;
        return ~0u;
    }

    memcpy(out, rep.data, sizeof *out);
    return out->error;
}

static uint32_t gpu_simple(uint32_t op, int32_t x, struct gpu_reply *out)
{
    struct gpu_request rq;

    memset(&rq, 0, sizeof rq);
    rq.op = op;
    rq.x = x;
    return gpu_ask(&rq, sizeof rq, -1, out);
}

static const char *gpu_said(uint32_t e)
{
    return e == ~0u ? "the GPU's driver did not answer" : e == GPU_ERR_NO_DEVICE ? "no GPU"
         : e == GPU_ERR_GTT_BUSY ? "the GPU's table is full" : e == GPU_ERR_NO_MEMORY ? "no memory for it"
         : e == GPU_ERR_KERNEL ? "the driver refused the kernel" : "the GPU's driver refused";
}

static const char *dev_kernel(void *ctx, const uint8_t *code, size_t bytes, uint32_t *id)
{
    struct gpu_request rq;
    struct gpu_reply rp;
    unsigned long pages = (bytes + 4095u) / 4096u;
    long region = kosmos_mem_create(pages), at;
    uint32_t e;

    (void)ctx;
    if (region < 0) return "no memory for the kernel";

    if ((at = kosmos_mem_map(region)) < 0) {
        (void)kosmos_cap_drop(region);
        return "no memory for the kernel";
    }

    memcpy((void *)at, code, bytes);
    memset(&rq, 0, sizeof rq);
    rq.op = GPU_OP_KERNEL;
    rq.x = (int32_t)bytes;
    e = gpu_ask(&rq, sizeof rq, region, &rp);
    (void)kosmos_share_unmap((unsigned long)at, pages);
    (void)kosmos_cap_drop(region);

    if (e != GPU_OK) return gpu_said(e);

    *id = rp.buffer.id;
    return NULL;
}


static const char *dev_buffer(void *ctx, size_t bytes, int read_back, uint32_t *id, void **cpu)
{
    struct compute_shape shape;
    struct gpu_request rq;
    struct gpu_reply rp;
    const char *no;
    long region, at;
    uint32_t e;

    (void)ctx;
    if ((no = compute_bytes_shape(bytes, &shape)) != NULL) return no;
    /* Write-combining for what the processor writes and the GPU reads;
     * ordinary memory for what it reads back, which on a GPU sharing the
     * processor's LLC is coherent, as i915 has it on such machines - and
     * read from write-combining a word at a time, the sums cost more than
     * a third of the products' time on the processor (18.729). */
    region = kosmos_mem_create_flags(shape.pages, read_back ? 0 : MEM_WRITE_COMBINE);
    if (region < 0) return "no memory";

    if ((at = kosmos_mem_map(region)) < 0) {
        (void)kosmos_cap_drop(region);
        return "no memory";
    }

    memset(&rq, 0, sizeof rq);
    rq.op = GPU_OP_BUFFER_IMPORT;
    rq.x = (int32_t)shape.width;
    rq.y = (int32_t)shape.height;
    rq.pitch = shape.pitch;

    if ((e = gpu_ask(&rq, sizeof rq, region, &rp)) != GPU_OK) {
        (void)kosmos_share_unmap((unsigned long)at, shape.pages);
        (void)kosmos_cap_drop(region);
        return gpu_said(e);
    }

    *id = rp.buffer.id;
    *cpu = (void *)at;
    return NULL;
}

static void dev_forget(void *ctx, uint32_t id)
{
    struct gpu_reply rp;

    (void)ctx;
    (void)gpu_simple(GPU_OP_BUFFER_FORGET, (int32_t)id, &rp);
}

/* A run, and its fence waited for - asked again, the core given up
 * between, since the driver says when the GPU is done only when asked. */
static const char *dev_run(void *ctx, uint32_t kernel, uint32_t simd, uint32_t groups,
                           const uint32_t *buffers, uint32_t nbuffers, const void *constants,
                           size_t nconstants)
{
    static struct gpu_run q;
    struct compute_binding bind[GPU_RUN_BUFFERS];
    struct gpu_reply rp;
    const char *no;
    uint32_t e;
    unsigned long began = kosmos_ticks();

    (void)ctx;
    gpu_time.runs++;
    for (uint32_t i = 0; i < nbuffers; i++) {
        bind[i].id = buffers[i];
        bind[i].view = GPU_VIEW_BYTES;
    }

    if ((no = compute_pack_run(&q, kernel, simd, groups, 1, bind, nbuffers, constants, nconstants)) != NULL)
        return no;

    if ((e = gpu_ask(&q, sizeof q, -1, &rp)) != GPU_OK) return gpu_said(e);

    run_fence = rp.engine.value;
    run_began = began;
    gpu_time.ask_us += micros(kosmos_ticks() - began);
    return NULL;
}

/* The run begun waited for: whether it had finished when this was asked,
 * and the time from asking to done - as near as a poll can tell. */
static const char *dev_wait(void *ctx, int *already)
{
    struct gpu_reply rp;

    (void)ctx;
    *already = 1;

    for (;;) {
        gpu_time.polls++;
        if (gpu_simple(GPU_OP_FENCE, 1, &rp) != GPU_OK) return "the GPU's driver did not answer";
        if ((int32_t)(rp.engine.value - run_fence) >= 0) {
            gpu_time.run_us += micros(kosmos_ticks() - run_began);
            if (*already) gpu_time.already++;
            return NULL;
        }
        *already = 0;
        if (micros(kosmos_ticks() - run_began) > 2000000u) return "the GPU did not finish in two seconds";
        kosmos_yield();
    }
}

static const struct llm_gpu_device gpu_device = { NULL, dev_kernel, dev_buffer, dev_forget, dev_run,
                                                  dev_wait };

/* What the kit offers: a question's products or an answer's, as Settings
 * says, and the kernel's say on the rest. */
static int64_t gpu_product(void *ctx, const struct llm_tensor *w, const uint8_t *xq, size_t xq_room,
                           const float *xs, size_t xs_room, uint32_t n, const float *bias, float *out,
                           size_t out_room)
{
    uint32_t want = n > 1 ? LLM_GPU_READ : LLM_GPU_WRITE;
    unsigned long began = kosmos_ticks();
    int64_t begun;

    if ((settings.gpu & want) == 0) return -1;

    begun = llm_gpu_product(ctx, w, xq, xq_room, xs, xs_room, n, bias, out, out_room);
    gpu_time.product_us += micros(kosmos_ticks() - began);
    if (begun > 0) ran_gpu |= want;
    return begun;
}

static int gpu_done(void *ctx)
{
    unsigned long began = kosmos_ticks();
    int no = llm_gpu_done(ctx);

    gpu_time.product_us += micros(kosmos_ticks() - began);
    return no;
}

/* Whether there is a GPU, asked once at start: the driver always answers,
 * and says when there is no device. */
static void gpu_look(void)
{
    struct gpu_reply rp;

    if (gpu_ep >= 0 && gpu_simple(GPU_OP_STATS, 0, &rp) == GPU_OK) gpu_have = LLM_GPU_READ | LLM_GPU_WRITE;
}

/* A model loaded: offered to the GPU, its kernel handed over the first time. */
static void gpu_offer(void)
{
    char why[160];

    if (!gpu_have) return;

    if (!gpu_began) {
        if (llm_gpu_begin(&gpu, &gpu_device, why, sizeof why) != 0) {
            say_joined(console, "llm: the GPU refused the kernel: ", why, "\n");
            gpu_have = 0;
            return;
        }

        gpu_began = true;
    }

    llm_offload(&model.m, gpu_product, gpu_done, &gpu);
}

/* A model let go: the GPU's buffers of its weights first. */
static void gpu_unload(void)
{
    if (gpu_began) llm_gpu_forget(&gpu);
}

/*
 * **The whole pass on Vulkan** (`docs/xavier.md` X12): in `llm-vk.elf`,
 * with lavapipe, and `llm-anv.elf`, with Intel's driver, this file is
 * compiled with `LLM_VK`, and a loaded model's weights and cache go to
 * the device and every step is handed to `llm_vk_step`. Where the device
 * will not open or the model will not go up, the processor's pass, and a
 * line saying why. The plain server, in the system's image, has neither.
 */
#ifdef LLM_VK
static struct kvk vk_dev;
static struct llm_vk vk_ops;
static struct llm_vk_model vk_model;
static int vk_state;                    /* 0 not tried, 1 open, -1 refused */
static bool vk_holding;

/* The POSIX layer's console (`runtime/posix/fd.c`): Mesa's standard error,
 * and a panic's last words, are this server's console's lines. */
void posix_console(long capability);

/* The GPU Kit (`kosmos_gpu.h`), linked with `anv`: the GPU's endpoint init
 * gave this server, which it has no namespace to look up. */
void kg_device_given(long capability);

static bool vk_active;                  /* the model's steps Vulkan's, as Settings says */
static bool vk_lost;                    /* a step failed: the processor's until a restart */
static long vk_fail_after = -1;         /* `opt/kosmos/llm_vk_fail`: steps before one fails */

/* Whether this step is the one a test asked to fail, as a hung GPU's does. */
static bool vk_failing(void)
{
    if (vk_fail_after < 0 || vk_fail_after-- > 0) return false;

    snprintf(vk_model.why, sizeof vk_model.why, "failed as asked");
    return true;
}

static int vk_forward(void *ctx, int32_t token)
{
    ran_gpu |= LLM_GPU_WRITE;
    return vk_failing() ? -1 : llm_vk_step(ctx, token);
}

static int vk_forward_batch(void *ctx, const int32_t *tokens, uint32_t n)
{
    ran_gpu |= LLM_GPU_READ;
    return vk_failing() ? -1 : llm_vk_batch(ctx, tokens, n);
}

/* The device and its pipelines, once, at start, beside `gpu_look`: so that
 * Settings can say there is a GPU, and where `llm_vk_by_default` says so
 * the model goes to it unasked - a file of settings kept says otherwise. */
static void vk_look(void)
{
    if (vk_state == 0) {
        posix_console(console);
        kg_device_given(gpu_ep);        /* anv's way to the GPU, where it is Intel's */
        if (!kvk_open(&vk_dev, "llm", KVK_COMPUTE)) {
            say_joined(console, "llm: no Vulkan device: ", vk_dev.why, "\n");
            vk_state = -1;
            return;
        }
        if (!llm_vk_open(&vk_ops, &vk_dev)) {
            say_joined(console, "llm: Vulkan's pipelines: ", vk_ops.why, "\n");
            kvk_close(&vk_dev);
            vk_state = -1;
            return;
        }
        vk_state = 1;
        {
            char word[8] = "";

            if (kosmos_boot_option("opt/kosmos/llm_vk_fail", word, sizeof word - 1) > 0
                && word[0] >= '0' && word[0] <= '9') {
                vk_fail_after = word[0] - '0';
            }
        }
        gpu_have |= LLM_GPU_READ | LLM_GPU_WRITE;
        settings.gpu = llm_vk_by_default(vk_dev.device_name) ? LLM_GPU_READ | LLM_GPU_WRITE : 0;
    }
}

/*
 * Settings' GPU switches, with the model on Vulkan: either on, every step
 * there; both off, the processor's. Vulkan takes a whole step or none, so
 * the two switches are one here; and each side keeps a cache of its own,
 * so a change forgets the conversation, which the next question reads
 * again. Taken between answers, as a question begins.
 */
static void vk_apply(void)
{
    bool on = vk_holding && !vk_lost && settings.gpu != 0;

    if (on == vk_active) return;

    if (on) {
        llm_forward(&model.m, vk_forward, &vk_model);
        llm_forward_batch(&model.m, vk_forward_batch);
    } else {
        llm_forward(&model.m, NULL, NULL);
    }
    vk_active = on;
    llm_held_reset(&model.m, &held);
}

static void vk_tuned(void *ctx, const char *line)
{
    (void)ctx;
    say_joined(console, "llm: shapes: ", line, "\n");
}

static void vk_offer(void)
{
    if (vk_state != 1) return;
    if (vk_lost) {
        llm_offload(&model.m, NULL, NULL, NULL);    /* and not X7's way to the same GPU */
        return;
    }

    if (!llm_vk_model_open(&vk_model, &vk_ops, &model.m)) {
        say_joined(console, "llm: the model stays on the processor: ", vk_model.why, "\n");
        return;
    }
    vk_holding = true;
    {
        char word[8] = "";
        long n = kosmos_boot_option("opt/kosmos/llm_profile", word, sizeof word - 1);
        /* V6's two: 1, where a step's GPU time goes; 2, that and the sweep
         * of the products' shapes, a minute and more a load. */
        vk_model.profile = n > 0 && (word[0] == '1' || word[0] == '2');
        if (n > 0 && word[0] == '2') llm_vk_tune(&vk_model, vk_tuned, NULL);
    }
    vk_apply();
    say_joined(console, vk_active ? "llm: the model on Vulkan, " : "llm: the model on Vulkan, Settings has it on the processor: ",
               vk_dev.device_name, "\n");
}

static void vk_unload(void)
{
    if (vk_holding) llm_vk_model_close(&vk_model);
    vk_holding = vk_active = false;
}

/* After an answer on Vulkan: where its steps' time went. */
static void vk_said(void)
{
    char line[200];

    if (!vk_active || vk_model.steps == 0) return;

    snprintf(line, sizeof line, "llm: on Vulkan, %llu steps: %llu us a step recording, %llu us "
             "submitted to done, the GPU's own %llu us\n",
             (unsigned long long)vk_model.steps,
             (unsigned long long)(micros(vk_model.record_ticks) / vk_model.steps),
             (unsigned long long)(micros(vk_model.submit_ticks) / vk_model.steps),
             (unsigned long long)(vk_model.gpu_ms * 1000 / (double)vk_model.steps));
    say(console, line);
    for (uint32_t i = 0; i < vk_model.prof_n; i++) {
        snprintf(line, sizeof line, "llm: on Vulkan, llm_vk.c:%u's step, %llu us a step\n",
                 vk_model.prof_line[i],
                 (unsigned long long)(vk_model.prof_ms[i] * 1000 / (double)vk_model.steps));
        say(console, line);
    }
    vk_model.steps = vk_model.record_ticks = vk_model.submit_ticks = 0;
    vk_model.gpu_ms = 0;
    vk_model.prof_n = 0;
}

/*
 * **A step failed on Vulkan** - a hung GPU, reset, has lost the context -
 * and the answer goes on: the processor from here until the server starts
 * again, reading what the conversation holds and then the tokens `rest`,
 * a batch a pass as any question is, so the server still hears STOP. An
 * answer used to end there with no words and no error (`testing.md`
 * 18.992). False where the step was not Vulkan's.
 */
static void pool_start(void);

static bool vk_failed(const int32_t *rest, uint32_t n)
{
    uint32_t had = held.n;

    if (!vk_active || had + n > model.m.n_ctx) return false;

    say_joined(console, "llm: Vulkan stopped, the processor takes over: ",
               vk_model.why[0] ? vk_model.why : "no reason given", "\n");

    memmove(ans.prompt + had, rest, n * sizeof *rest);     /* may be the prompt's own tail */
    memcpy(ans.prompt, held.tokens, had * sizeof *held.tokens);
    ans.prompt_n = had + n;
    ans.prompt_at = 0;
    ans.kept = 0;
    vk_lost = true;
    llm_offload(&model.m, NULL, NULL, NULL);    /* X7's products are the same GPU's */
    vk_apply();                         /* forgets the conversation, which is now the prompt */
    pool_start();                       /* the processor's now, on every core asked for */
    return true;
}

static const char *vk_name(void)
{
    return vk_state == 1 ? vk_dev.device_name : NULL;
}

/* Whether a step is Vulkan's whole, so the processor's workers have none. */
static bool vk_steps(void)
{
    return vk_active;
}
#else
static bool vk_steps(void) { return false; }
static void vk_look(void) {}
static void vk_apply(void) {}
static bool vk_failed(const int32_t *rest, uint32_t n) { (void)rest; (void)n; return false; }
static void vk_offer(void) {}
static void vk_unload(void) {}
static const char *vk_name(void) { return NULL; }
static void vk_said(void) {}
#endif

/* One piece of the file; then, when it is all in, the kit's turn. */
static void load_step(void)
{
    char path[DISK_PATH_MAX];
    uint64_t want = model.size - model.loaded;
    uint32_t e;

    if (want > PIECE_BYTES) want = PIECE_BYTES;

    if (want > 0) {
        snprintf(path, sizeof path, "%s/%s", models_root, model.name);
        e = diskask(&disk, DISK_OP_READ, path, DISK_REGION, model.loaded, want, piece.cap,
                    NULL, 0);

        if (e != DISK_OK || diskask_said(&disk)->bytes != want) {
            snprintf(model.why, sizeof model.why, "the disk stopped at %llu of %llu bytes",
                     (unsigned long long)model.loaded, (unsigned long long)model.size);
            load_done(LLM_ERR_NO_FILE);
            return;
        }

        memcpy((uint8_t *)(uintptr_t)model.file.at + model.loaded,
               (const void *)(uintptr_t)piece.at, (size_t)want);
        model.loaded += want;
        return;
    }

    if (llm_open(&model.m, (const void *)(uintptr_t)model.file.at, (size_t)model.size, 0,
                 kit_alloc, NULL, model.why, sizeof model.why) != 0) {
        load_done(n_blocks == ALLOCS ? LLM_ERR_NO_MEMORY : LLM_ERR_BAD_MODEL);
        return;
    }

    llm_clock(&model.m, stage_clock);

    /* The room a conversation needs, beside the model and gone with it: a
     * prompt of the whole cache, and the cache's tokens and text held. */
    ans.prompt = kit_alloc(NULL, ((size_t)model.m.n_ctx + 1) * sizeof(int32_t));
    held.tokens = kit_alloc(NULL, (size_t)model.m.n_ctx * sizeof(int32_t));
    held.text = kit_alloc(NULL, LLM_CONVERSATION_MAX);
    held.text_room = LLM_CONVERSATION_MAX;

    if (ans.prompt == NULL || held.tokens == NULL || held.text == NULL) {
        snprintf(model.why, sizeof model.why, "no room for a conversation beside the model");
        load_done(LLM_ERR_NO_MEMORY);
        return;
    }

    llm_held_reset(&model.m, &held);
    gpu_offer();
    vk_offer();

    load_done(LLM_OK);
}

/* ------------------------------------------------------------------------
 * Every core (`docs/xavier.md`, *Making it fast*): a worker a core, for as
 * long as an answer is being made.
 *
 * The kit cuts each product's rows into one part a worker and hands them
 * here (`llm_parallel`); the server's own thread hands them out and waits.
 * A product is about two milliseconds, and there are a hundred and thirty
 * of them a token, so a part is handed over by a counter in memory rather
 * than by a message or a new thread: the server's thread adds one to
 * `gen`, each worker sees it, does its rows and adds one to `finished`.
 * Between products a worker looks again with `kosmos_yield`, which gives
 * its core to anything else that wants it - and when the answer ends the
 * workers end, so a server with nothing to answer runs nothing at all.
 * --------------------------------------------------------------------- */

#define WORKERS_MAX 64

static struct {
    llm_part_fn *fn;
    void *job;
    uint32_t gen, finished, quit;       /* touched only atomically */
    uint32_t base;                      /* `gen` when this answer's workers began */
    uint32_t n;
    long thread[WORKERS_MAX];
    uint32_t said_n;                    /* how many the log was last told */
} pool;

static void pool_worker(unsigned long part)
{
    /* **From the count as it stood when the workers were made**, never 0:
     * `gen` counts every product of every answer, so a worker of the second
     * answer that began at 0 saw a product at once - the first answer's
     * last, through a pointer to a `struct product` long gone - and wrote
     * through it (`testing.md` 18.719). `base` is set before any worker is
     * made and `gen` does not move until all of them are. */
    uint32_t seen = pool.base, g;

    for (;;) {
        while ((g = __atomic_load_n(&pool.gen, __ATOMIC_ACQUIRE)) == seen) {
            if (__atomic_load_n(&pool.quit, __ATOMIC_ACQUIRE)) kosmos_thread_exit(0);
            kosmos_yield();
        }

        seen = g;
        pool.fn(pool.job, (uint32_t)part, pool.n);
        __atomic_add_fetch(&pool.finished, 1, __ATOMIC_RELEASE);
    }
}

/* The kit's way to run a product's parts: one a worker, and wait for all. */
static void pool_run(void *ctx, llm_part_fn *fn, void *job, uint32_t parts)
{
    (void)ctx;
    (void)parts;                        /* always `pool.n`: `llm_parallel` said so */

    pool.fn = fn;
    pool.job = job;
    __atomic_store_n(&pool.finished, 0, __ATOMIC_RELAXED);
    __atomic_add_fetch(&pool.gen, 1, __ATOMIC_RELEASE);

    while (__atomic_load_n(&pool.finished, __ATOMIC_ACQUIRE) < pool.n) kosmos_yield();
}

/* A worker on each core the settings ask for, where that is more than one. */
static void pool_start(void)
{
    uint32_t want = settings.cores ? settings.cores : cores;

    if (want > processors) want = processors;
    if (want < 2) return;
    if (want > WORKERS_MAX) want = WORKERS_MAX;

    __atomic_store_n(&pool.quit, 0, __ATOMIC_RELEASE);
    pool.base = __atomic_load_n(&pool.gen, __ATOMIC_ACQUIRE);
    pool.n = 0;

    for (uint32_t i = 0; i < want; i++) {
        long t = kosmos_thread_start_on(pool_worker, i, i);

        if (t < 0) t = kosmos_thread_start(pool_worker, i);
        if (t < 0) break;               /* as many as the machine would give */
        pool.thread[pool.n++] = t;
    }

    if (pool.n < 2) {
        /* One worker is no faster than this thread: let it go. */
        __atomic_store_n(&pool.quit, 1, __ATOMIC_RELEASE);
        for (uint32_t i = 0; i < pool.n; i++) (void)kosmos_thread_wait((unsigned long)pool.thread[i]);
        pool.n = 0;
        return;
    }

    llm_parallel(&model.m, pool_run, NULL, pool.n);

    /* Said once, and again whenever the settings change how many. */
    if (pool.said_n != pool.n) {
        char line[96];

        snprintf(line, sizeof line, "llm: each product cut across %u cores\n", pool.n);
        say(console, line);
        pool.said_n = pool.n;
    }
}

static void pool_stop(void)
{
    if (pool.n == 0) return;

    llm_parallel(&model.m, NULL, NULL, 1);
    __atomic_store_n(&pool.quit, 1, __ATOMIC_RELEASE);

    for (uint32_t i = 0; i < pool.n; i++) (void)kosmos_thread_wait((unsigned long)pool.thread[i]);

    pool.n = 0;
}

/* ------------------------------------------------------------------------
 * Inside: each token's passage, for whoever watches (`llminside.h`).
 * --------------------------------------------------------------------- */

static struct block inside_region = { .cap = -1 };
static struct llm_inside *inside;
static unsigned long inside_until;          /* the lease's end, in counts */

/* What the kit records a batch into, before it goes into the ring: a
 * region beside it rather than 282 KB in the image, made with it. */
static struct block passage_region = { .cap = -1 };
static struct llm_passage *passages;

static bool watched(void)
{
    return inside != NULL && (long)(inside_until - kosmos_ticks()) > 0;
}

/*
 * **The streams** (`llminside.h`, LLM_STREAM_SLOTS; `docs/xavier.md`, *The
 * Story page*): a batch's, as the kit writes them, then each token's copied
 * into the slot of its record, `seq % LLM_STREAM_SLOTS`, which says whose it
 * holds; and room for a lens's scores. Made the first time the ring is
 * filled with this model, as the kit's own tables are, and let go with it.
 */
static float *stream_batch, *stream_slots, *lens_scores;
static uint32_t stream_seq[LLM_STREAM_SLOTS];
static bool stream_kept[LLM_STREAM_SLOTS];
static bool streams_refused;                 /* no room for them, this model */

static void streams_forget(void)
{
    stream_batch = stream_slots = lens_scores = NULL;
    streams_refused = false;
    memset(stream_kept, 0, sizeof stream_kept);
}

static bool streams_ready(void)
{
    if (stream_batch != NULL) return true;
    if (streams_refused) return false;

    const uint64_t S = llm_stream_floats(&model.m);

    stream_batch = kit_alloc(NULL, (size_t)(LLM_BATCH * S * sizeof(float)));
    stream_slots = stream_batch ? kit_alloc(NULL, (size_t)(LLM_STREAM_SLOTS * S * sizeof(float))) : NULL;
    lens_scores = stream_slots ? kit_alloc(NULL, (size_t)LLM_BATCH * model.m.n_vocab * sizeof(float)) : NULL;

    if (lens_scores == NULL) {
        /* What was made goes with the model's other tables. */
        stream_batch = stream_slots = NULL;
        streams_refused = true;
        return false;
    }
    return true;
}

/* INSIDE: the ring, made the first time, and the lease renewed. */
static uint32_t inside_begin(long *cap)
{
    if (inside == NULL) {
        if (passages == NULL) {
            if (!region(&passage_region, sizeof(struct llm_passage) * LLM_BATCH)) return LLM_ERR_NO_MEMORY;

            passages = (struct llm_passage *)(uintptr_t)passage_region.at;
        }

        if (!region(&inside_region, LLM_INSIDE_REGION)) return LLM_ERR_NO_MEMORY;

        inside = (struct llm_inside *)(uintptr_t)inside_region.at;
        inside->magic = LLM_INSIDE_MAGIC;
        inside->record_bytes = LLM_INSIDE_RECORD_BYTES;
        inside->records = LLM_INSIDE_RECORDS;
    }

    inside_until = kosmos_ticks() + (unsigned long)(counter_hz * (LLM_INSIDE_LEASE_US / 1000u) / 1000u);
    *cap = inside_region.cap;
    return LLM_OK;
}

static void token_text(int32_t token, char out[LLM_INSIDE_TEXT])
{
    char text[64];
    int n = token >= 0 ? llm_token_text(&model.m, token, text, (int)sizeof text) : 0;

    if (n < 0) n = 0;
    memset(out, 0, LLM_INSIDE_TEXT);
    memcpy(out, text, (size_t)n < LLM_INSIDE_TEXT ? (size_t)n : LLM_INSIDE_TEXT);
}

/* Before a step: the kit handed somewhere to record, or nothing. */
static void inside_ready(void)
{
    const bool w = watched();

    llm_watch(&model.m, w ? passages : NULL);
    llm_watch_streams(&model.m, w && streams_ready() ? stream_batch : NULL);
}

/* A step that failed: nothing more recorded. */
static void inside_off(void)
{
    llm_watch(&model.m, NULL);
    llm_watch_streams(&model.m, NULL);
}

/* After a step of `n` tokens that took `us`: each one's record into the
 * ring, the last one's with what may follow it. */
static void inside_written(uint32_t n, bool reading, uint64_t us, uint64_t rows_gpu, uint64_t rows_all)
{
    const float *streams = model.m.streams;

    llm_watch_streams(&model.m, NULL);
    if (model.m.passage == NULL) return;

    llm_watch(&model.m, NULL);
    llm_candidates(&model.m, &passages[n - 1]);

    const uint64_t S = llm_stream_floats(&model.m);

    for (uint32_t t = 0; t < n; t++) {
        uint32_t seq = inside->written;
        struct llm_inside_record *r = (struct llm_inside_record *)(uintptr_t)
            (inside_region.at + LLM_INSIDE_DATA + (seq % LLM_INSIDE_RECORDS) * LLM_INSIDE_RECORD_BYTES);

        memset(r, 0, sizeof *r);
        r->seq = seq;
        r->reading = reading ? 1u : 0u;
        r->batch = n;
        r->us = us > 0xffffffffu ? 0xffffffffu : (uint32_t)us;
        r->rows_gpu = (uint32_t)rows_gpu;
        r->rows_all = (uint32_t)rows_all;
        r->p = passages[t];
        token_text(r->p.token, r->text);

        for (uint32_t k = 0; k < r->p.n_cand; k++) token_text(r->p.cand[k], r->cand_text[k]);

        if (streams != NULL) {
            const uint32_t slot = seq % LLM_STREAM_SLOTS;

            memcpy(stream_slots + slot * S, streams + t * S, (size_t)(S * sizeof(float)));
            stream_seq[slot] = seq;
            stream_kept[slot] = true;
        }

        llm_answer_publish(&inside->written, seq + 1);
    }
}

/* ------------------------------------------------------------------------
 * Answering: the prompt read a batch at a time, then the answer made a
 * token at a time.
 * --------------------------------------------------------------------- */

static void answer_end(void)
{
    if (!ans.on) return;

    ans.on = false;
    pool_stop();

    if (ans.began_answer != 0) ans.answer_us = micros(kosmos_ticks() - ans.began_answer);
    vk_said();

    if (gpu_time.runs != 0) {
        char line[320];

        snprintf(line, sizeof line, "llm: the GPU ran %llu products, %llu ms "
                                    "from asking to done (%llu ms asking), %llu "
                                    "polls, %llu ms in the products with their "
                                    "inputs and sums and waiting, %llu ms "
                                    "feeding the answer's tokens; the GPU had "
                                    "%llu%% of the rows, and finished first "
                                    "%llu times; the answer %llu ms; %llu MB "
                                    "laid out for it; %llu left (%s)\n",
                 (unsigned long long)gpu_time.runs, (unsigned long long)(gpu_time.run_us / 1000),
                 (unsigned long long)(gpu_time.ask_us / 1000), (unsigned long long)gpu_time.polls, (unsigned long long)(gpu_time.product_us / 1000), (unsigned long long)(gpu_time.feed_us / 1000),
                 (unsigned long long)(gpu.rows_all ? gpu.rows_gpu * 100 / gpu.rows_all : 0),
                 (unsigned long long)gpu_time.already,
                 (unsigned long long)((ans.prompt_us + ans.answer_us) / 1000),
                 (unsigned long long)(gpu.tiled_bytes >> 20), (unsigned long long)gpu.declined,
                 gpu.declined ? gpu.why : "none");
        say(console, line);
        memset(&gpu_time, 0, sizeof gpu_time);
        gpu.rows_gpu = gpu.rows_all = 0;
    }

    /* Whatever was held back for a stop that did not come is shown now. */
    if (ans.made_bytes > ans.head->written) llm_answer_publish(&ans.head->written, ans.made_bytes);

    llm_answer_publish(&ans.head->ended, 1);
    model.state = LLM_STATE_READY;
    ans.answers++;
    wake_waiters(true);
}

/*
 * The conversation an ASK hands over in a region: `length` bytes from its
 * start, copied out and the mapping let go at once.
 */
static uint32_t take_conversation(long given, uint32_t length, const char **text)
{
    long pages, at;

    if (given < 0) return LLM_ERR_BAD_OP;

    if (length == 0 || length > LLM_CONVERSATION_MAX) return LLM_ERR_TOO_LONG;

    if ((pages = kosmos_mem_size(given)) <= 0 || (uint64_t)length > (uint64_t)pages * 4096u) {
        return LLM_ERR_TOO_LONG;
    }

    if (conversation.cap < 0 && !region(&conversation, LLM_CONVERSATION_MAX)) {
        return LLM_ERR_NO_MEMORY;
    }

    if ((at = kosmos_mem_map(given)) < 0) return LLM_ERR_BAD_OP;

    memcpy((void *)(uintptr_t)conversation.at, (const void *)(uintptr_t)at, length);
    kosmos_share_unmap((unsigned long)at, (unsigned long)pages);
    *text = (const char *)(uintptr_t)conversation.at;
    return LLM_OK;
}

static uint32_t ask_begin(const struct llm_request *rq, long given, long *cap)
{
    const char *text = rq->text;
    uint32_t length = rq->length < LLM_TEXT_MAX ? rq->length : LLM_TEXT_MAX;
    uint32_t e, kept;
    int n;

    if (model.state == LLM_STATE_EMPTY) return LLM_ERR_NO_MODEL;

    if (model.state != LLM_STATE_READY) return LLM_ERR_BUSY;

    if (rq->flags & LLM_TEXT_IN_REGION) {
        if ((e = take_conversation(given, rq->length, &text)) != LLM_OK) return e;

        length = rq->length;
    }

    vk_apply();                         /* Settings' GPU switches, between answers */

    /* What the cache holds of it is kept; only the rest is to be read. */
    n = llm_prompt(&model.m, &held, text, length, ans.prompt, (int)model.m.n_ctx + 1, &kept);

    if (n <= 0) return LLM_ERR_TOO_LONG;

    /* A new region each time: the last asker may still be reading its own. */
    region_drop(&ans.region);

    if (!region(&ans.region, LLM_ANSWER_REGION)) return LLM_ERR_NO_MEMORY;

    ans.head = (struct llm_answer *)(uintptr_t)ans.region.at;
    ans.data = (char *)(uintptr_t)ans.region.at + LLM_ANSWER_DATA;
    ans.head->magic = LLM_ANSWER_MAGIC;
    ans.head->bytes = LLM_ANSWER_BYTES;

    for (unsigned i = 0; i < LLM_STOPS; i++) {
        memcpy(ans.stop[i], rq->stop[i], LLM_STOP_MAX);
        ans.stop_n[i] = 0;

        while (ans.stop_n[i] < LLM_STOP_MAX && ans.stop[i][ans.stop_n[i]] != '\0') ans.stop_n[i]++;
    }

    ans.on = true;
    ans.process = last_sender_known ? last_sender.id : 0;
    ans.prompt_n = (uint32_t)n;
    ans.prompt_at = 0;
    ans.kept = kept;
    ans.max_tokens = rq->max_tokens == 0 ? DEFAULT_TOKENS
                     : rq->max_tokens > LLM_ANSWER_TOKENS_MAX ? LLM_ANSWER_TOKENS_MAX
                     : rq->max_tokens;
    ans.flags = rq->flags;
    ans.seed = rq->seed;
    ans.rng = llm_seed(rq->seed);
    ans.made = 0;
    ans.made_bytes = ans.searched = 0;
    ans.next = -1;
    ans.asked = kosmos_ticks();
    ans.began_answer = 0;
    ans.prompt_us = ans.answer_us = ans.first_us = 0;
    memcpy(ans.stage_at_ask, model.m.stage_counts, sizeof ans.stage_at_ask);
    memcpy(ans.stage_at_answer, model.m.stage_counts, sizeof ans.stage_at_answer);
    model.state = LLM_STATE_ANSWERING;

    /* The settings as they stand now, for this whole answer. */
    if (llm_use_loops(&model.m, settings.loops) < 0) (void)llm_use_loops(&model.m, LLM_LOOPS_AUTO);
    ran_loops = model.m.loops;
    /* **No workers while Vulkan takes the steps** (`testing.md` 18.1008):
     * a worker waits for its next product by yielding, which is right
     * between the processor's products, a fraction of a millisecond
     * apart, and wrong for a whole answer with none - every core of the
     * machine was busy waiting while the GPU worked. `vk_failed` starts
     * them when the processor takes over. */
    if (!vk_steps()) pool_start();
    ran_cores = pool.n ? pool.n : 1;
    ran_gpu = 0;
    *cap = ans.region.cap;
    return LLM_OK;
}

/*
 * After the answer has grown: whether a stop text has appeared in it, and
 * how far it may be shown - to where the stop begins, or short of whatever
 * at its end could still become one.
 */
static bool stopped(uint32_t *show)
{
    uint32_t made = ans.made_bytes, hold = 0;

    for (unsigned s = 0; s < LLM_STOPS; s++) {
        uint32_t L = ans.stop_n[s];

        if (L == 0) continue;

        for (uint32_t i = ans.searched >= L - 1 ? ans.searched - (L - 1) : 0; i + L <= made; i++) {
            if (memcmp(ans.data + i, ans.stop[s], L) == 0) {
                *show = i;
                return true;
            }
        }

        for (uint32_t k = L - 1 < made ? L - 1 : made; k > hold; k--) {
            if (memcmp(ans.data + made - k, ans.stop[s], k) == 0) {
                hold = k;
                break;
            }
        }
    }

    ans.searched = made;
    *show = made - hold;
    return false;
}

/* Whether the bytes from `from` on hold a blank line, counting the byte
 * before them: a token may end one line and the next begin the blank. */
static bool blank_line(uint32_t from)
{
    uint32_t w = ans.made_bytes;

    for (uint32_t i = from > 0 ? from - 1 : 0; i + 1 < w; i++) {
        if (ans.data[i] == '\n' && ans.data[i + 1] == '\n') return true;
    }

    return false;
}

/* A batch of the prompt, or one token of the answer. **The prompt a batch
 * at a time** (`docs/xavier.md`, *Making it fast*): its tokens are all
 * known, so up to `LLM_BATCH` of them go through the model together, each
 * weight read once for the batch. Between batches the loop looks for STOP
 * as it does between tokens of the answer. */
/* The next word: the likeliest, or drawn from the answer's seed with what
 * the cache holds as what was said lately (`docs/xavier.md`, *Answers that
 * make sense*). `tools/llm_answer.c --chain` draws it the same way. */
static int32_t choose(void)
{
    if (ans.seed == 0) return llm_greedy(&model.m);

    return llm_sample(&model.m, held.tokens, held.n, &llm_sampling_default, &ans.rng);
}

static void ask_step(void)
{
    int32_t token;
    uint32_t last = 0;

    if (ans.prompt_at < ans.prompt_n) {
        uint32_t n = ans.prompt_n - ans.prompt_at;

        if (n > LLM_BATCH) n = LLM_BATCH;

        unsigned long began = kosmos_ticks();
        uint64_t gpu_rows = gpu.rows_gpu, all_rows = gpu.rows_all;

        inside_ready();

        if (llm_feed_batch(&model.m, &held, ans.prompt + ans.prompt_at, n) != 0) {
            inside_off();
            if (!vk_failed(ans.prompt + ans.prompt_at, ans.prompt_n - ans.prompt_at)) answer_end();
            return;
        }

        inside_written(n, true, micros(kosmos_ticks() - began), gpu.rows_gpu - gpu_rows,
                       gpu.rows_all - all_rows);

        ans.prompt_at += n;
        read_total += n;
        if (answering >= 0) askers[answering].read_tokens += n;

        if (ans.prompt_at == ans.prompt_n) {
            if (ans.made == 0) {        /* not a conversation read again mid-answer */
                ans.prompt_us = micros(kosmos_ticks() - ans.asked);
                ans.began_answer = kosmos_ticks();
                memcpy(ans.stage_at_answer, model.m.stage_counts, sizeof ans.stage_at_answer);
            }
            ans.next = choose();
        }

        return;
    }

    token = ans.next;

    if (token < 0 || token == model.m.eos || ans.made >= ans.max_tokens
        || model.m.n_past >= model.m.n_ctx) {
        answer_end();
        return;
    }

    {
        char text[256];
        int n = llm_token_text(&model.m, token, text, (int)sizeof text);

        uint32_t w = ans.made_bytes, show;

        last = n > 0 ? (uint32_t)n : 0;

        if (n < 0 || (uint32_t)n > LLM_ANSWER_BYTES - w) {
            answer_end();
            return;
        }

        memcpy(ans.data + w, text, (size_t)n);
        ans.made++;
        written_total++;
        if (answering >= 0) askers[answering].written_tokens++;
        ans.made_bytes = w + (uint32_t)n;
        ans.head->tokens = ans.made;

        if (stopped(&show)) {
            ans.made_bytes = show;      /* the stop and after it, never shown */
            answer_end();
            return;
        }

        if (show > ans.head->written) llm_answer_publish(&ans.head->written, show);
    }

    if (ans.made == 1) ans.first_us = micros(kosmos_ticks() - ans.asked);

    ans.answer_us = micros(kosmos_ticks() - ans.began_answer);
    wake_waiters(false);

    if ((ans.flags & LLM_STOP_AT_BLANK_LINE) && blank_line(ans.made_bytes - last)) {
        answer_end();
        return;
    }

    if (ans.made >= ans.max_tokens) {
        answer_end();
        return;
    }

    {
        unsigned long began = kosmos_ticks();
        uint64_t gpu_rows = gpu.rows_gpu, all_rows = gpu.rows_all;
        int no;

        inside_ready();
        no = llm_feed(&model.m, &held, token);

        gpu_time.feed_us += micros(kosmos_ticks() - began);
        if (no != 0) {
            inside_off();
            if (!vk_failed(&token, 1)) answer_end();
            return;
        }

        inside_written(1, false, micros(kosmos_ticks() - began), gpu.rows_gpu - gpu_rows,
                       gpu.rows_all - all_rows);
    }

    ans.next = choose();
}

/* ------------------------------------------------------------------------
 * The door.
 * --------------------------------------------------------------------- */

static void hold_wait(uint64_t sender, uint32_t since)
{
    if (ans.head == NULL) {
        send(sender, LLM_ERR_NO_ANSWER, -1);
        return;
    }

    if (ans.head->written > since || ans.head->ended) {
        send(sender, LLM_OK, -1);
        return;
    }

    for (unsigned i = 0; i < WAITERS; i++) {
        if (waiters[i] == 0) {
            waiters[i] = sender;
            waiting_since[i] = since;
            return;
        }
    }

    send(sender, LLM_OK, -1);           /* full: asked again, which is a poll */
}

/*
 * **How many cores the processors are on.** A core's second processor
 * shares its arithmetic and its way to memory, so Auto is one worker a
 * core: on x86 CPUID leaf 0xB's first level, when it is the SMT level, says
 * how many processors a core has; every ARM core here has one.
 */
static uint32_t processors_a_core(void)
{
#if defined(__x86_64__)
    uint32_t a, b, c, d;

    __asm__ volatile("cpuid" : "=a"(a), "=b"(b), "=c"(c), "=d"(d) : "a"(0u), "c"(0u));
    if (a < 0xbu) return 1;

    __asm__ volatile("cpuid" : "=a"(a), "=b"(b), "=c"(c), "=d"(d) : "a"(0xbu), "c"(0u));
    if (((c >> 8) & 0xffu) == 1u && (b & 0xffffu) > 1u) return b & 0xffffu;
#endif
    return 1;
}

/* Whether this machine can run `s`. */
static bool settings_possible(const struct llm_settings *s)
{
    return s->cores <= processors
        && s->loops <= LLM_LOOPS_AVX2
        && (s->loops == LLM_LOOPS_AUTO || (llm_loops_have() & 1u << s->loops))
        && (s->gpu & ~gpu_have) == 0;   /* only where there is a GPU for it (X7) */
}

static void settings_path(char *path, size_t room)
{
    snprintf(path, room, "%s/%s", models_root, SETTINGS_FILE);
}

/* The file beside the models, when there is one this machine can run; Auto
 * otherwise, and a file from another machine is left as it is. */
static void settings_read(void)
{
    char path[96];
    struct settings_file f;

    settings_path(path, sizeof path);

    if (diskask(&disk, DISK_OP_READ, path, 0, 0, sizeof f, -1, NULL, 0) != 0
        || diskask_said(&disk)->length != sizeof f) {
        return;
    }

    memcpy(&f, diskask_said(&disk)->u.data, sizeof f);
    f.s.reserved = 0;

    if (f.magic == SETTINGS_MAGIC && f.size == sizeof f && settings_possible(&f.s)) settings = f.s;
}

static bool settings_write(void)
{
    char path[96];
    struct settings_file f = { .magic = SETTINGS_MAGIC, .size = sizeof f, .s = settings };

    settings_path(path, sizeof path);
    (void)diskask(&disk, DISK_OP_MKDIR, models_root, 0, 0, 0, -1, NULL, 0);
    return diskask(&disk, DISK_OP_WRITE, path, 0, 0, 0, -1, &f, sizeof f) == 0;
}

/* SETTINGS: changed when asked and possible, kept, and said back. */
static void settings_request(const struct llm_request *rq, uint64_t sender)
{
    struct llm_settings want = rq->settings;

    if (!(rq->flags & LLM_SETTINGS_CHANGE)) {
        send(sender, LLM_OK, -1);
        return;
    }

    want.reserved = 0;

    if (!settings_possible(&want)) {
        send(sender, LLM_ERR_CANNOT, -1);
        return;
    }

    settings = want;
    send(sender, settings_write() ? LLM_OK : LLM_ERR_NOT_KEPT, -1);
}

/*
 * LENS: record `seq`'s streams read as though each layer were the last
 * (`llm_lens`), and what each would have answered written after the ring
 * before the reply. Between answers only - it uses the kit's working
 * vectors - so while one runs it is BUSY, and the window asks again.
 */
static uint32_t lens(uint32_t seq)
{
    static int32_t token[512];
    static float odds[512];
    const uint32_t slot = seq % LLM_STREAM_SLOTS;

    if (inside == NULL || stream_slots == NULL || !stream_kept[slot] || stream_seq[slot] != seq
        || model.m.n_layer > 512)
        return LLM_ERR_NO_STREAM;

    if (llm_lens(&model.m, stream_slots + slot * llm_stream_floats(&model.m), lens_scores, token, odds) != 0)
        return LLM_ERR_NO_STREAM;

    struct llm_inside_lens *out = (struct llm_inside_lens *)(uintptr_t)(inside_region.at + LLM_INSIDE_LENS);
    const uint32_t n = model.m.n_layer < LLM_PASSAGE_LAYERS ? model.m.n_layer : LLM_PASSAGE_LAYERS;

    out->seq = seq;
    out->n_layer = n;
    for (uint32_t l = 0; l < n; l++) {
        out->layer[l].token = token[l];
        out->layer[l].odds = odds[l];
        token_text(token[l], out->layer[l].text);
    }
    return LLM_OK;
}

static void handle(const struct llm_request *in, long given, uint64_t sender)
{
    struct llm_request rq = *in;
    long cap = -1;
    uint32_t e;

    rq.name[LLM_NAME_MAX - 1] = '\0';

    switch (rq.op) {
    case LLM_OP_LOAD:
        if (model.state == LLM_STATE_LOADING || model.state == LLM_STATE_ANSWERING) {
            send(sender, LLM_ERR_BUSY, -1);
            return;
        }

        if ((e = load_begin(rq.name)) != LLM_OK) {
            send(sender, e, -1);
            return;
        }

        loading_for = asker();

        /* Answered when it is in - or now, for a window that watches
         * STATS on its own clock rather than wait. */
        if (rq.flags & LLM_LOAD_NOWAIT) {
            send(sender, LLM_OK, -1);
        } else {
            model.loader = sender;
        }

        return;

    case LLM_OP_ASK: {
        int who = asker();

        e = ask_begin(&rq, given, &cap);

        if (e == LLM_OK) {
            answering = who;
            if (who >= 0) askers[who].answers++;
        } else if (e == LLM_ERR_BUSY) {
            refused_total++;
            if (who >= 0) askers[who].refused++;
        }

        send(sender, e, e == LLM_OK ? cap : -1);
        return;
    }

    case LLM_OP_WAIT:
        hold_wait(sender, rq.since);
        return;

    case LLM_OP_STOP:
        if (ans.head == NULL) {
            send(sender, LLM_ERR_NO_ANSWER, -1);
            return;
        }

        answer_end();
        send(sender, LLM_OK, -1);
        return;

    case LLM_OP_STATS:
        send(sender, LLM_OK, -1);
        return;

    case LLM_OP_SETTINGS:
        settings_request(&rq, sender);
        return;

    case LLM_OP_INSIDE:
        e = inside_begin(&cap);
        send(sender, e, e == LLM_OK ? cap : -1);
        return;

    case LLM_OP_LENS:
        if (model.state == LLM_STATE_LOADING || model.state == LLM_STATE_ANSWERING) {
            send(sender, LLM_ERR_BUSY, -1);
            return;
        }
        send(sender, model.state == LLM_STATE_READY ? lens(rq.record) : LLM_ERR_NO_MODEL, -1);
        return;

    default:
        send(sender, LLM_ERR_BAD_OP, -1);
        return;
    }
}

/*
 * A request, whole or refused, and whatever capability came with it let
 * go after: only an ASK with its conversation in a region has a use for
 * one, and it copies the text out before it returns.
 */
static void answer(const struct message *in, uint64_t sender)
{
    struct llm_request rq;
    long given = in->cap_plus_one != 0 ? (long)in->cap_plus_one - 1 : -1;

    last_sender_known = kosmos_sender(&last_sender) == 0;
    if (last_sender_known) last_sender.name[sizeof last_sender.name - 1] = '\0';

    if (in->length != sizeof rq) {
        send(sender, LLM_ERR_BAD_OP, -1);
    } else {
        memcpy(&rq, in->data, sizeof rq);
        handle(&rq, given, sender);
    }

    if (given >= 0) kosmos_cap_drop(given);
}

static long register_name(long running)
{
    struct message msg, rep;
    struct app_request *req = (struct app_request *)msg.data;
    const struct app_reply *got = (const struct app_reply *)rep.data;
    long endpoint = kosmos_endpoint();

    if (endpoint < 0) return -1;

    memset(&msg, 0, sizeof msg);
    msg.length = sizeof *req;
    msg.cap_plus_one = (uint32_t)endpoint + 1;
    req->op = APP_OP_REGISTER;
    memcpy(req->name, "llm", 4);

    if (kosmos_call(running, &msg, &rep) < 0 || got->error != APP_OK
        || strncmp(got->name, "llm", APP_NAME_MAX) != 0) {
        return -1;
    }

    return endpoint;
}

void llm_server(long running_cap, long models_disk_ep, long console_ep, long models_drive_ep,
                long gpu_endpoint)
{
    static struct message in;
    long endpoint;

    console = console_ep;
    disk.ep = models_disk_ep;
    started = kosmos_ticks();

    if (models_drive_ep >= 0) {
        disk.ep = models_drive_ep;
        models_root = "/Models";
    }

    {
        struct sysinfo info;

        memset(&info, 0, sizeof info);

        if (kosmos_sysinfo(&info) == 0 && info.counter_hz != 0) counter_hz = info.counter_hz;
        if (info.cpus > 0) processors = info.cpus;
    }

    cores = processors / processors_a_core();
    if (cores == 0) cores = 1;
    gpu_ep = gpu_endpoint;
    gpu_look();
    vk_look();
    settings_read();

    if ((endpoint = register_name(running_cap)) < 0) {
        say(console, "llm: /Running refused the name; not serving\n");
        kosmos_exit(1);
    }

    say(console, "llm: serving /Running/llm, idle until a program asks for a "
                 "model\n");

    for (;;) {
        uint64_t sender = 0;
        bool busy = model.state == LLM_STATE_LOADING || ans.on;
        long r = kosmos_receive(endpoint, &in, &sender, busy ? 1 : 0, 0);

        /* Nobody is left to read this answer, and the next question waits. */
        if (ans.on && ans.process != 0 && kosmos_process_ended(ans.process)) answer_end();

        if (r == 0 && sender != 0) answer(&in, sender);

        if (model.state == LLM_STATE_LOADING) {
            load_step();
        } else if (ans.on) {
            ask_step();
        }
    }
}
