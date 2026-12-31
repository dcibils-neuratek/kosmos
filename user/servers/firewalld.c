/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * `firewalld`: who may reach this machine (`docs/firewall.md`, F2).
 *
 * It keeps the settings, `/Home/Preferences/firewall`, and hands them to the
 * network stack as rules, whole, through a door only it holds. The stack
 * decides about every packet. Once a second this asks the stack what it
 * knows: which network the machine is on, which programs wait for others,
 * and who was stopped, which is kept here for seven days.
 *
 * `/Network/Firewall` is its own door, for the Firewall window and the `fw`
 * program. The keyring and `smbd` pulse it for each wrong password, with the
 * address as the pulse's code; the stack counts those of a server that
 * checks its own.
 */
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "bytes.h"
#include "kosmos.h"
#include "clock_epoch.h"
#include "diskask.h"
#include "fwconf.h"
#include "fwproto.h"
#include "fwrules.h"
#include "netproto.h"
#include "notifyproto.h"
#include "init/say.h"

void firewalld_server(long endpoint, long stack_door, long disk_cap, long devices_cap,
                      long console_cap, long notify_cap);

#define SETTINGS "/Home/Preferences/firewall"
#define UNREAD   "/Home/Preferences/firewall.unread"
#define ACTIVITY "/Home/Preferences/firewall.activity"

#define SEEN_PAGES       64u
#define KEPT_SECONDS     (7u * 86400u)
#define KEPT_MOST        2000u      /* rows of activity, the oldest let go */
#define SAME_SECONDS     3600u      /* one row for the same thing within an hour */
#define SAVE_SECONDS     60u

/* Ten wrong passwords in a minute block an address for fifteen. */
#define GUARD_TRIES      10u
#define GUARD_WITHIN     60u
#define GUARD_SECONDS    900u
#define GUARDED          64u

struct event {
    uint64_t at_unix;
    struct net_addr from;
    uint32_t why, count, ports, port;
    char     program[FW_PROGRAM_MAX];
};

static long door = -1, stack = -1, devices = -1, console = -1, notifications = -1;
static uint64_t hz = 62500000u, tick_hz = 250u;
static struct diskask disk = { .ep = -1 };

static struct fwconf conf;
static uint32_t bad_line;           /* the settings' line that could not be read */
static bool first_home;             /* the first network is to be marked Home */
static bool every_home;             /* `opt/kosmos/network=home`: each new one is */

static long seen_cap = -1;
static struct fw_seen *seen;

static struct event *events;        /* the oldest first */
static uint32_t event_count;
static bool events_changed;
static uint64_t events_saved;

static struct { struct net_addr from; uint64_t at[GUARD_TRIES]; uint32_t next; } tries[GUARDED];
static struct { struct net_addr from; uint64_t until; } held[GUARDED];

static uint64_t seconds(void)
{
    return kosmos_ticks() / hz + 1u;
}

static void note(const char *a, const struct net_addr *who, const char *b)
{
    struct say_line line;
    int i;

    say_begin(&line);
    say_text(&line, "firewall: ");
    say_text(&line, a);

    for (i = 0; who != NULL && i < 4; i++) {
        say_text(&line, i > 0 ? "." : "");
        say_dec(&line, who->byte[i]);
    }

    say_text(&line, b);
    say_send(console, &line);
}

/*
 * ------------------------------------------------------------------------
 * The disk.
 * ------------------------------------------------------------------------
 */

/* A file whole, ended with a zero, which the caller frees. NULL without one. */
static char *file_read(const char *path, size_t *length)
{
    uint64_t size, had = 0;
    char *text;

    if (diskask(&disk, DISK_OP_GETATTR, path, 0, 0, 0, -1, NULL, 0) != DISK_OK
        || diskask_said(&disk)->node.kind != DISK_KIND_FILE) {
        return NULL;
    }

    size = diskask_said(&disk)->node.size;
    text = size < 16u * 1024u * 1024u ? malloc((size_t)size + 1u) : NULL;

    while (text != NULL && had < size) {
        uint64_t want = size - had < DISK_DATA_MAX ? size - had : DISK_DATA_MAX;
        const struct disk_reply *rp;

        if (diskask(&disk, DISK_OP_READ, path, 0, had, want, -1, NULL, 0) != DISK_OK
            || (rp = diskask_said(&disk))->length == 0 || rp->length > want) {
            free(text);
            return NULL;
        }

        memcpy(text + had, rp->u.data, rp->length);
        had += rp->length;
    }

    if (text != NULL) {
        text[size] = '\0';
        *length = (size_t)size;
    }

    return text;
}

static bool file_write(const char *path, const char *text, size_t length)
{
    long region = -1;
    uint8_t *at = NULL;
    bool ok;

    if (length == 0 || !diskask_region(&region, &at, length)) {
        return false;
    }

    memcpy(at, text, length);
    ok = diskask(&disk, DISK_OP_WRITE, path, DISK_REGION, 0, length, region, NULL, 0) == DISK_OK;
    (void)kosmos_share_unmap((unsigned long)(uintptr_t)at, (length + 4095u) / 4096u);
    diskask_drop(&region);
    return ok;
}

/* Whether /Home is on a disk. In memory it keeps nothing, which init says. */
static bool on_disk(void)
{
    return diskask(&disk, DISK_OP_GETATTR, "/", 0, 0, 0, -1, NULL, 0) == DISK_OK;
}

static void save_settings(void)
{
    size_t length = 0;
    char *text = fwconf_text(&conf, &length);

    if (text == NULL || (!file_write(SETTINGS, text, length) && on_disk())) {
        note("couldn't save the settings", NULL, "");
    }

    free(text);
}

/* Whether a service of this machine was already set to start with it, so the
 * network it is reached on is Home after an update. */
static bool was_reached(void)
{
    static const char *const WORDS[] = { "opt/kosmos/telnetd", "opt/kosmos/sshd", "opt/kosmos/vnc",
                                         "opt/kosmos/ircd" };
    char word[16];
    size_t length, i;
    char *text = file_read("/Home/Preferences/servers", &length);
    const char *at = text;
    bool yes = false;

    while (!yes && at != NULL && (at = strstr(at, "at_start")) != NULL) {
        at += strlen("at_start");
        at += strspn(at, "\"] =");
        yes = strncmp(at, "true", 4) == 0;
    }

    free(text);

    for (i = 0; i < sizeof(WORDS) / sizeof(WORDS[0]) && !yes; i++) {
        yes = kosmos_boot_option(WORDS[i], word, sizeof(word)) > 0;
    }

    return yes;
}

static void load_settings(void)
{
    size_t length = 0;
    char *text = file_read(SETTINGS, &length);
    char word[8];
    int line;

    fwconf_init(&conf);
    every_home = kosmos_boot_option("opt/kosmos/network", word, sizeof(word)) == 4
              && memcmp(word, "home", 4) == 0;

    if (text == NULL) {
        first_home = was_reached();
        return;
    }

    line = fwconf_read(&conf, text, length);
    free(text);

    if (line != 0) {
        fwconf_free(&conf);
        fwconf_init(&conf);
        bad_line = line > 0 ? (uint32_t)line : 1u;
        note("can't read the settings, so nobody can connect", NULL, "");
    }
}

/*
 * ------------------------------------------------------------------------
 * The stack.
 * ------------------------------------------------------------------------
 */

static bool stack_ask(uint32_t op, long cap)
{
    static struct message msg, back;
    struct net_request *rq = (struct net_request *)(void *)msg.data;
    const struct net_reply *rp = (const struct net_reply *)(const void *)back.data;

    memset(&msg, 0, sizeof(msg));
    memset(&back, 0, sizeof(back));
    msg.length = sizeof(*rq);
    msg.cap_plus_one = (uint32_t)cap + 1u;
    rq->op = op;
    return kosmos_call(stack, &msg, &back) == 0 && back.length >= sizeof(*rp)
        && rp->status == NET_OK;
}

static bool is_held(uint32_t i)
{
    return held[i].until > seconds();
}

/* The rules, sent whole in a region of their own, which the stack keeps. */
static void send_rules(void)
{
    struct net_addr more[GUARDED];
    uint32_t extra = 0, i;
    uint64_t bytes;
    long cap, at, pages;

    for (i = 0; i < GUARDED; i++) {
        if (is_held(i)) {
            more[extra++] = held[i].from;
        }
    }

    bytes = fwconf_rules(&conf, more, extra, NULL, 0);
    pages = (long)((bytes + 4095u) / 4096u);
    cap = kosmos_mem_create((unsigned long)pages);
    at = cap >= 0 ? kosmos_mem_map(cap) : -1;

    if (at >= 0) {
        (void)fwconf_rules(&conf, more, extra, (void *)(uintptr_t)at, (uint64_t)pages * 4096u);

        if (!stack_ask(NET_OP_FW_RULES, cap)) {
            note("the network stack did not accept the rules", NULL, "");
        }

        (void)kosmos_share_unmap((unsigned long)at, (unsigned long)pages);
    }

    if (cap >= 0) {
        (void)kosmos_cap_drop(cap);
    }
}

/*
 * ------------------------------------------------------------------------
 * The activity.
 * ------------------------------------------------------------------------
 */

static struct event *event_new(void)
{
    struct event *more;

    if (event_count == KEPT_MOST) {
        memmove(events, events + 1, (KEPT_MOST - 1u) * sizeof(*events));
        event_count--;
    }

    more = realloc(events, ((size_t)event_count + 1u) * sizeof(*events));

    if (more == NULL) {
        return NULL;
    }

    events = more;
    memset(&events[event_count], 0, sizeof(*events));
    return &events[event_count++];
}

/* Something happened `count` times, the last at `at_unix`. */
static void happened(uint64_t at_unix, struct net_addr from, uint32_t why, const char *program,
                     uint32_t port, uint32_t ports, uint32_t count)
{
    struct event *e = NULL;
    uint32_t i;

    for (i = event_count; i > 0 && e == NULL; i--) {
        struct event *was = &events[i - 1u];

        if (was->why == why && memcmp(&was->from, &from, sizeof(from)) == 0
            && strcmp(was->program, program) == 0 && at_unix < was->at_unix + SAME_SECONDS) {
            struct event moved = *was;

            /* The newest is last. */
            memmove(was, was + 1, (event_count - i) * sizeof(*was));
            events[event_count - 1u] = moved;
            e = &events[event_count - 1u];
        }
    }

    if (e == NULL) {
        e = event_new();

        if (e == NULL) {
            return;
        }

        e->from = from;
        e->why = why;
        strcpy(e->program, program);
    }

    e->at_unix = at_unix;
    e->count += count;
    e->port = port;
    e->ports = ports > e->ports ? ports : e->ports;
    events_changed = true;
}

static void forget_old(uint64_t now)
{
    uint32_t old = 0;

    while (old < event_count && events[old].at_unix + KEPT_SECONDS < now) {
        old++;
    }

    if (old > 0) {
        memmove(events, events + old, (event_count - old) * sizeof(*events));
        event_count -= old;
        events_changed = true;
    }
}

/* A line each: when, how often, how many ports, the port, why, who, and the
 * program last. */
static void save_events(void)
{
    size_t room = ((size_t)event_count + 1u) * (FW_PROGRAM_MAX + 96u), n;
    char *text = malloc(room);
    uint32_t i;

    if (text == NULL) {
        return;
    }

    n = (size_t)snprintf(text, room, "# Who the firewall blocked in the last "
                                     "seven days.\n");

    for (i = 0; i < event_count; i++) {
        const struct event *e = &events[i];

        n += (size_t)snprintf(text + n, room - n, "%llu %u %u %u %u %u.%u.%u.%u %s\n",
                              (unsigned long long)e->at_unix, e->count, e->ports, e->port, e->why,
                              e->from.byte[0], e->from.byte[1], e->from.byte[2], e->from.byte[3],
                              e->program[0] != '\0' ? e->program : "-");
    }

    (void)file_write(ACTIVITY, text, n);
    free(text);
    events_changed = false;
    events_saved = seconds();
}

/* One line of it. A line that is not one is passed over. */
static void load_event(char *line)
{
    uint64_t number[5];
    struct net_addr from;
    char *end;
    struct event *e;
    int i;

    for (i = 0; i < 5; i++) {
        number[i] = strtoull(line, &end, 10);

        if (end == line || *end != ' ') {
            return;
        }

        line = end + 1;
    }

    end = strchr(line, ' ');

    if (end == NULL || !fwconf_address(line, (size_t)(end - line), &from)
        || strlen(end + 1) >= FW_PROGRAM_MAX || (e = event_new()) == NULL) {
        return;
    }

    e->at_unix = number[0];
    e->count = (uint32_t)number[1];
    e->ports = (uint32_t)number[2];
    e->port = (uint32_t)number[3];
    e->why = (uint32_t)number[4];
    e->from = from;

    if (strcmp(end + 1, "-") != 0) {
        strcpy(e->program, end + 1);
    }
}

static void load_events(void)
{
    size_t length;
    char *text = file_read(ACTIVITY, &length), *at = text;

    while (at != NULL && *at != '\0') {
        char *stop = strchr(at, '\n');

        if (stop != NULL) {
            *stop++ = '\0';
        }

        load_event(at);
        at = stop;
    }

    free(text);
}

static void wrong_password(struct net_addr from, uint32_t times);

/* Who the stack stopped, and who gave a server that checks its own password
 * a wrong one, since it was last asked. */
static void take_stops(void)
{
    const struct fw_listener *l = (const struct fw_listener *)(const void *)(seen + 1);
    const struct fw_stop *s = (const struct fw_stop *)(const void *)(l + seen->listeners);
    uint64_t now = clock_epoch(devices);
    uint32_t i;

    for (i = 0; i < seen->stops; i++) {
        if (s[i].fresh > 0 && s[i].why == FW_WHY_PASSWORDS) {
            wrong_password(s[i].from, s[i].fresh);
        } else if (s[i].fresh > 0) {
            happened(now - s[i].ago_s, s[i].from, s[i].why, s[i].program, s[i].port, s[i].ports,
                     s[i].fresh);
        }
    }
}

/*
 * ------------------------------------------------------------------------
 * The network it is on.
 * ------------------------------------------------------------------------
 */

static void append(char *into, size_t room, const char *text, size_t length)
{
    size_t n = strlen(into);

    if (n + length < room) {
        memcpy(into + n, text, length);
        into[n + length] = '\0';
    }
}

/* Told to the person the first time the machine joins a network. */
static void tell_new(const struct fw_network *n)
{
    static struct message msg, back;
    struct notify_request *rq = (struct notify_request *)(void *)msg.data;
    static const char NEW[] = "New network", BODY[] = "Kosmos treats it as "
                                                      "Public. Nobody on it can "
                                                      "reach this computer.";
    static const char CHANGE[] = "Change\u2026", WINDOW[] = "firewall";

    memset(&msg, 0, sizeof(msg));
    msg.length = sizeof(*rq);
    rq->op = NOTIFY_OP_POST;
    append(rq->title, sizeof(rq->title), NEW, strlen(NEW));

    if (n->kind == FW_NET_WIFI) {
        append(rq->title, sizeof(rq->title), ": ", 2);
        append(rq->title, sizeof(rq->title), (const char *)n->name, n->length);
    }

    append(rq->body, sizeof(rq->body), BODY, strlen(BODY));
    append(rq->act[0].label, sizeof(rq->act[0].label), CHANGE, strlen(CHANGE));
    append(rq->act[0].start, sizeof(rq->act[0].start), WINDOW, strlen(WINDOW));
    (void)kosmos_call(notifications, &msg, &back);
}

/* A network never seen before is Public, and kept. */
static bool meet(const struct fw_network *n)
{
    bool home = every_home || (first_home && n->kind != FW_NET_VPN);

    if (n->kind == FW_NET_NONE || fwconf_known(&conf, n) != NULL || !fwconf_network(&conf, n, home)) {
        return false;
    }

    if (n->kind != FW_NET_VPN) {
        first_home = false;
    }

    note("a new network, ", NULL, home ? "treated as Home" : "treated as Public");

    if (!home && notifications >= 0) {
        tell_new(n);
    }

    return true;
}

/* Asks the stack what it knows, and acts on it. False when it did not say. */
static bool look(void)
{
    bool changed;

    if (seen == NULL || !stack_ask(NET_OP_FW_SEEN, seen_cap)) {
        return false;
    }

    take_stops();

    if (bad_line != 0) {
        changed = false;
    } else {
        changed = meet(&seen->here);
        changed = meet(&seen->vpn) || changed;
    }

    if (changed) {
        save_settings();
    }

    /* A stack that started again has none. */
    if (changed || seen->ruled == 0) {
        send_rules();
    }

    return true;
}

/*
 * ------------------------------------------------------------------------
 * Wrong passwords.
 * ------------------------------------------------------------------------
 */

static void hold(struct net_addr from)
{
    uint32_t i, into = 0;

    for (i = 0; i < GUARDED; i++) {
        if (held[i].until < held[into].until) {
            into = i;
        }
    }

    held[into].from = from;
    held[into].until = seconds() + GUARD_SECONDS;
    happened(clock_epoch(devices), from, FW_WHY_PASSWORDS, "", 0, 0, GUARD_TRIES);
    note("", &from, " blocked for 15 minutes after 10 wrong passwords");
    send_rules();
}

static void wrong_password(struct net_addr from, uint32_t times)
{
    uint64_t now = seconds();
    uint32_t i, into = 0;

    if ((conf.flags & FW_ON) == 0 || (conf.flags & FW_GUARD) == 0 || from.byte[0] == 127u) {
        return;
    }

    for (i = 0; i < GUARDED; i++) {
        if (memcmp(&tries[i].from, &from, sizeof(from)) == 0) {
            into = i;
            break;
        }
        if (tries[i].at[(tries[i].next + GUARD_TRIES - 1u) % GUARD_TRIES]
            < tries[into].at[(tries[into].next + GUARD_TRIES - 1u) % GUARD_TRIES]) {
            into = i;
        }
    }

    if (i == GUARDED) {
        memset(&tries[into], 0, sizeof(tries[into]));
        tries[into].from = from;
    }

    while (times-- > 0) {
        uint64_t tenth = tries[into].at[tries[into].next];

        /* The slot about to be written is the try before the last nine. */
        tries[into].at[tries[into].next] = now;
        tries[into].next = (tries[into].next + 1u) % GUARD_TRIES;
        tenth = tries[into].at[tries[into].next];

        if (tenth != 0 && now - tenth <= GUARD_WITHIN) {
            memset(&tries[into], 0, sizeof(tries[into]));
            hold(from);
            return;
        }
    }
}

/* Blocks that ended. True when there was one. */
static bool let_go(void)
{
    bool any = false;
    uint32_t i;

    for (i = 0; i < GUARDED; i++) {
        if (held[i].until != 0 && !is_held(i)) {
            note("", &held[i].from, " may connect again");
            held[i].until = 0;
            any = true;
        }
    }

    return any;
}

/*
 * ------------------------------------------------------------------------
 * `/Network/Firewall`.
 * ------------------------------------------------------------------------
 */

static bool waiting(const char *file, uint32_t *port, uint32_t *datagrams)
{
    const struct fw_listener *l = (const struct fw_listener *)(const void *)(seen + 1);
    uint32_t i;

    for (i = 0; i < seen->listeners; i++) {
        if (strcmp(l[i].file, file) == 0) {
            *port = l[i].port;
            *datagrams = l[i].datagrams;
            return true;
        }
    }

    return false;
}

/* A port the stack gave a program that asked for any is not a service. */
static bool a_service(const struct fw_listener *l, uint32_t i)
{
    uint32_t k;

    if (l[i].datagrams != 0 && l[i].port >= 49152u) {
        return false;
    }

    for (k = 0; k < i; k++) {
        if (strcmp(l[k].file, l[i].file) == 0 && l[k].port == l[i].port
            && l[k].datagrams == l[i].datagrams) {
            return false;
        }
    }

    return true;
}

/* The program at `index`: those waiting for others, then the other rules. */
static bool program_at(uint32_t index, struct fw_reply *rp)
{
    const struct fw_listener *l = (const struct fw_listener *)(const void *)(seen + 1);
    const struct fwconf_program *rule = NULL;
    uint32_t i;

    for (i = 0; i < seen->listeners && rp->running == 0; i++) {
        if (a_service(l, i) && index-- == 0) {
            memcpy(rp->program, l[i].file, sizeof(rp->program));
            rp->port = l[i].port;
            rp->datagrams = l[i].datagrams;
            rp->running = 1;
        }
    }

    for (i = 0; i < conf.programs && rp->running == 0 && rule == NULL; i++) {
        uint32_t port, datagrams;

        if (!waiting(conf.program[i].file, &port, &datagrams) && index-- == 0) {
            rule = &conf.program[i];
            memcpy(rp->program, rule->file, sizeof(rp->program));
        }
    }

    if (rp->program[0] == '\0') {
        return false;
    }

    rule = fwconf_rule(&conf, rp->program);
    rp->flags = rule != NULL ? rule->reach : FW_LOCAL;
    rp->count = rule != NULL ? rule->count : 0;

    if (rp->count > 0) {
        memcpy(rp->chosen, rule->chosen, rp->count * sizeof(rp->chosen[0]));
    }

    return true;
}

static bool block_at(uint32_t index, struct fw_reply *rp)
{
    uint32_t i;

    for (i = 0; i < GUARDED; i++) {
        if (is_held(i) && index-- == 0) {
            rp->address = held[i].from;
            rp->left_s = (uint32_t)(held[i].until - seconds());
            return true;
        }
    }

    if (index >= conf.blocks) {
        return false;
    }

    rp->address = conf.block[index];
    return true;
}

static bool event_at(uint32_t index, struct fw_reply *rp)
{
    const struct event *e;

    if (index >= event_count) {
        return false;
    }

    e = &events[event_count - 1u - index];
    rp->at_unix = e->at_unix;
    rp->address = e->from;
    rp->flags = e->why;
    rp->count = e->count;
    rp->port = e->port;
    rp->ports = e->ports;
    memcpy(rp->program, e->program, sizeof(rp->program));
    return true;
}

/* The firewall as it is, and what it refused since `since`. */
static void status(uint32_t since, struct fw_reply *rp)
{
    uint32_t i, k;

    rp->flags = conf.flags;
    rp->home = seen->home;
    rp->vpn_home = seen->vpn_home;
    rp->here = seen->here;
    rp->vpn = seen->vpn;
    rp->line = bad_line;

    for (i = 0; i < event_count; i++) {
        if (events[i].at_unix < since) {
            continue;
        }

        rp->stopped += events[i].count;

        for (k = 0; k < i; k++) {
            if (events[k].at_unix >= since
                && memcmp(&events[k].from, &events[i].from, sizeof(events[i].from)) == 0) {
                break;
            }
        }

        rp->addresses += k == i;
    }
}

/* Settings that cannot be read are put aside, never written over. */
static uint32_t start_over(void)
{
    size_t length;
    char *text = file_read(SETTINGS, &length);

    if (text == NULL || !file_write(UNREAD, text, length)) {
        free(text);
        return FW_ERR_SETTINGS;
    }

    free(text);
    bad_line = 0;
    return 0;
}

static uint32_t change(const struct fw_request *rq)
{
    const struct fw_network *n = rq->index == 1 ? &seen->vpn : &seen->here;
    uint32_t i;

    if (bad_line != 0 && rq->op != FW_OP_RESET) {
        return FW_ERR_SETTINGS;
    }

    switch (rq->op) {
    case FW_OP_RESET:
        return bad_line != 0 ? start_over() : 0;
    case FW_OP_FLAGS:
        if (((rq->flags | rq->mask) & ~FW_FLAGS) != 0) {
            return FW_ERR_BAD;
        }
        conf.flags = (conf.flags & ~rq->mask) | (rq->flags & rq->mask);
        return 0;
    case FW_OP_NETWORK:
        if (n->kind == FW_NET_NONE) {
            return FW_ERR_NETWORK;
        }
        return fwconf_network(&conf, n, rq->value == 1) ? 0 : FW_ERR_MEMORY;
    case FW_OP_PROGRAM:
        if (rq->program[FW_PROGRAM_MAX - 1] != '\0' || rq->count > FW_CHOSEN_MAX) {
            return FW_ERR_BAD;
        }
        return fwconf_program(&conf, rq->program, rq->value, rq->chosen, rq->count)
               ? 0 : FW_ERR_BAD;
    case FW_OP_BLOCK:
        return fwconf_block(&conf, rq->address, true) ? 0 : FW_ERR_MEMORY;
    default:
        for (i = 0; i < GUARDED; i++) {
            if (memcmp(&held[i].from, &rq->address, sizeof(rq->address)) == 0) {
                held[i].until = 0;
            }
        }
        return fwconf_block(&conf, rq->address, false) ? 0 : FW_ERR_MEMORY;
    }
}

/* Answers a request. True when the settings are to be saved after it. */
static bool serve(const struct fw_request *rq, struct fw_reply *rp)
{
    switch (rq->op) {
    case FW_OP_STATUS:
        (void)look();
        status(rq->value, rp);
        return false;
    case FW_OP_PROGRAMS:
    case FW_OP_BLOCKS:
    case FW_OP_ACTIVITY:
        /* Asked afresh for the first row, and the same list for the rest. */
        if (rq->index == 0) {
            (void)look();
        }
        if (!(rq->op == FW_OP_PROGRAMS ? program_at(rq->index, rp)
              : rq->op == FW_OP_BLOCKS ? block_at(rq->index, rp) : event_at(rq->index, rp))) {
            rp->error = FW_ERR_END;
        }
        return false;
    case FW_OP_CLEAR:
        event_count = 0;
        events_changed = true;
        events_saved = 0;
        return false;
    case FW_OP_FLAGS:
    case FW_OP_NETWORK:
    case FW_OP_PROGRAM:
    case FW_OP_BLOCK:
    case FW_OP_UNBLOCK:
    case FW_OP_RESET:
        rp->error = change(rq);

        if (rp->error == 0) {
            send_rules();
            (void)look();
            status(0, rp);
        }
        return rp->error == 0;
    default:
        rp->error = FW_ERR_BAD_OP;
        return false;
    }
}

static void answer(const struct message *msg, uint64_t sender)
{
    static struct fw_request rq;
    static struct message out;
    bool save = false;

    memset(&out, 0, sizeof(out));
    out.length = sizeof(struct fw_reply);

    if (msg->length != sizeof(rq)) {
        ((struct fw_reply *)(void *)out.data)->error = FW_ERR_BAD_OP;
    } else {
        memcpy(&rq, msg->data, sizeof(rq));
        save = serve(&rq, (struct fw_reply *)(void *)out.data);
    }

    (void)kosmos_reply(sender, &out);

    /* The disk after the answer, so a window never waits for it. */
    if (save) {
        save_settings();
    }
}

void firewalld_server(long endpoint, long stack_door, long disk_cap, long devices_cap,
                      long console_cap, long notify_cap)
{
    static struct message msg;
    struct sysinfo info;
    uint64_t looked = 0;
    long at;

    door = endpoint;
    stack = stack_door;
    disk.ep = disk_cap;
    devices = devices_cap;
    console = console_cap;
    notifications = notify_cap;

    if (kosmos_sysinfo(&info) == 0 && info.counter_hz != 0) {
        hz = info.counter_hz;
        tick_hz = info.tick_hz != 0 ? info.tick_hz : tick_hz;
    }

    seen_cap = kosmos_mem_create(SEEN_PAGES);
    at = seen_cap >= 0 ? kosmos_mem_map(seen_cap) : -1;

    if (at < 0) {
        note("no memory to start with", NULL, "");
        return;
    }

    seen = (struct fw_seen *)(uintptr_t)at;
    load_settings();
    load_events();
    send_rules();

    for (;;) {
        uint64_t sender = 0, now;
        bool found = seen->here.kind != FW_NET_NONE;
        long status = kosmos_receive(door, &msg, &sender, 0, found ? tick_hz : tick_hz / 5u);

        if (status == 0) {
            if (msg.cap_plus_one != 0) {
                (void)kosmos_cap_drop((long)msg.cap_plus_one - 1);
            }

            if (msg.tag == KOSMOS_PULSE_TAG) {
                struct kosmos_pulse p;
                struct net_addr from;

                memcpy(&p, msg.data, sizeof(p));
                put_be32(from.byte, p.code);
                wrong_password(from, p.count);
            } else {
                answer(&msg, sender);
            }
        }

        now = seconds();

        if (now == looked && found) {
            continue;
        }

        looked = now;
        (void)look();

        if (let_go()) {
            send_rules();
        }

        forget_old(clock_epoch(devices));

        if (events_changed && now >= events_saved + SAVE_SECONDS) {
            save_events();
        }
    }
}
