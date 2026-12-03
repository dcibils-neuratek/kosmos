/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The IRC Kit's arithmetic (`irc.h`, `docs/irc.md` C1). No I/O and no
 * allocation: every function works in the buffers it is handed, so the
 * same file is linked into the userland and into `tools/test_irc.c`.
 *
 * Read against the Modern IRC documentation (modern.ircdocs.horse) for the
 * line's shape and its limits, IRCv3's message-tags for the tags and their
 * escapes, CAP 302 for capability lists, RFC 4616 and IRCv3 SASL 3.1 for
 * AUTHENTICATE, and RFC 1459 §8.10 for the flood timer.
 */

#include <string.h>

#include "irc.h"
#include "../compress/base64_core.h"

/*--------------------------------------------------------------------------
 * Reading a line.
 *------------------------------------------------------------------------*/

const char *irc_error(int code)
{
    switch (code) {
    case IRC_OK:              return "ok";
    case IRC_E_EMPTY:         return "an empty line";
    case IRC_E_TOO_LONG:      return "a line longer than 512 bytes";
    case IRC_E_TAGS_TOO_LONG: return "tags longer than allowed";
    case IRC_E_NO_COMMAND:    return "a line with no command";
    case IRC_E_BAD_COMMAND:   return "a command that is not letters or three digits";
    case IRC_E_TOO_MANY:      return "too many parameters or tags";
    case IRC_E_FORBIDDEN:     return "NUL, CR or LF inside a line";
    case IRC_E_BAD_TAG:       return "a tag with no name";
    case IRC_E_ROOM:          return "no room for the line";
    case IRC_E_BAD_PARAM:     return "a parameter that cannot be written there";
    default:                  return "not a line";
    }
}

/* A command is letters, or exactly three digits. */
static int command_ok(const char *c, size_t n)
{
    size_t i;

    if (n == 0) return 0;

    if (c[0] >= '0' && c[0] <= '9') {
        if (n != 3) return 0;

        for (i = 0; i < 3; i++) {
            if (c[i] < '0' || c[i] > '9') return 0;
        }

        return 1;
    }

    for (i = 0; i < n; i++) {
        char ch = c[i];

        if (!((ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z'))) return 0;
    }

    return 1;
}

/* A tag's value, its escapes undone in place (IRCv3 message-tags). */
static void unescape_value(char *v)
{
    char *r = v, *w = v;

    while (*r) {
        if (*r != '\\') {
            *w++ = *r++;
            continue;
        }

        r++;

        switch (*r) {
        case ':':  *w++ = ';';  r++; break;
        case 's':  *w++ = ' ';  r++; break;
        case '\\': *w++ = '\\'; r++; break;
        case 'r':  *w++ = '\r'; r++; break;
        case 'n':  *w++ = '\n'; r++; break;
        case '\0': break;                 /* a lone \ at the end is dropped */
        default:   *w++ = *r++; break;    /* any other: the character itself */
        }
    }

    *w = '\0';
}

static int parse_tags(char *p, struct irc_msg *m)
{
    while (*p) {
        char *end = strchr(p, ';');
        char *eq;

        if (end) *end = '\0';

        if (*p) {
            eq = strchr(p, '=');

            if (eq == p) return IRC_E_BAD_TAG;
            if (m->ntags == IRC_MAX_TAGS) return IRC_E_TOO_MANY;

            m->tags[m->ntags].key = p;

            if (eq) {
                *eq = '\0';
                unescape_value(eq + 1);
                m->tags[m->ntags].value = eq + 1;
            } else {
                m->tags[m->ntags].value = p + strlen(p);   /* "" */
            }

            m->ntags++;
        }

        if (!end) break;
        p = end + 1;
    }

    return IRC_OK;
}

int irc_parse(const char *line, size_t len, struct irc_msg *m)
{
    char *p, *end;
    size_t i;

    m->ntags = 0;
    m->nparams = 0;
    m->source = NULL;
    m->command = NULL;

    while (len > 0 && (line[len - 1] == '\n' || line[len - 1] == '\r')) len--;

    if (len > IRC_WIRE_MAX) return IRC_E_TOO_LONG;

    for (i = 0; i < len; i++) {
        if (line[i] == '\0' || line[i] == '\r' || line[i] == '\n') return IRC_E_FORBIDDEN;
    }

    memcpy(m->buf, line, len);
    m->buf[len] = '\0';
    p = m->buf;
    end = m->buf + len;

    while (*p == ' ') p++;
    if (!*p) return IRC_E_EMPTY;

    if (*p == '@') {
        char *sp = strchr(p, ' ');
        int r;

        if (!sp) return IRC_E_NO_COMMAND;

        /* The `@` and the space after are counted, as the limit counts them. */
        if ((size_t)(sp - p) + 1 > IRC_TAGS_IN_MAX) return IRC_E_TAGS_TOO_LONG;

        *sp = '\0';
        r = parse_tags(p + 1, m);
        if (r != IRC_OK) return r;

        p = sp + 1;
        while (*p == ' ') p++;
    }

    /* What follows the tags is the message, held to 512 with its CR LF. */
    if ((size_t)(end - p) + 2 > IRC_LINE_MAX) return IRC_E_TOO_LONG;
    if (!*p) return IRC_E_NO_COMMAND;

    if (*p == ':') {
        char *sp = strchr(p, ' ');

        if (!sp) return IRC_E_NO_COMMAND;

        *sp = '\0';
        m->source = p + 1;
        p = sp + 1;
        while (*p == ' ') p++;
    }

    if (!*p) return IRC_E_NO_COMMAND;

    m->command = p;

    while (*p && *p != ' ') p++;

    if (!command_ok(m->command, (size_t)(p - m->command))) return IRC_E_BAD_COMMAND;

    for (;;) {
        if (*p == ' ') *p++ = '\0';
        while (*p == ' ') p++;
        if (!*p) break;

        if (m->nparams == IRC_MAX_PARAMS) return IRC_E_TOO_MANY;

        if (*p == ':') {
            m->params[m->nparams++] = p + 1;
            break;
        }

        m->params[m->nparams++] = p;
        while (*p && *p != ' ') p++;
    }

    return IRC_OK;
}

void irc_source(const char *src, size_t len,
                const char **nick, size_t *nick_len,
                const char **user, size_t *user_len,
                const char **host, size_t *host_len)
{
    size_t bang = len, at = len, i;

    for (i = 0; i < len; i++) {
        if (src[i] == '!' && bang == len && at == len) bang = i;
        if (src[i] == '@' && at == len) at = i;
    }

    *nick = src;
    *nick_len = bang < at ? bang : at;
    *user = src + len;
    *user_len = 0;
    *host = src + len;
    *host_len = 0;

    if (bang < at) {
        *user = src + bang + 1;
        *user_len = at - bang - 1;
    }

    if (at < len) {
        *host = src + at + 1;
        *host_len = len - at - 1;
    }
}

/*--------------------------------------------------------------------------
 * Lines out of a stream.
 *------------------------------------------------------------------------*/

void irc_reader_init(struct irc_reader *r)
{
    r->len = 0;
    r->discarding = 0;
    r->refused = 0;
}

size_t irc_reader_feed(struct irc_reader *r, const char *bytes, size_t n)
{
    size_t taken = 0;

    while (taken < n) {
        size_t room, k;

        if (r->discarding) {
            const char *lf = memchr(bytes + taken, '\n', n - taken);

            if (!lf) return n;

            taken = (size_t)(lf - bytes) + 1;
            r->discarding = 0;
            continue;
        }

        room = sizeof(r->buf) - r->len;

        if (room == 0) {
            /* Full of whole lines the caller has yet to take: wait for it. */
            if (memchr(r->buf, '\n', r->len)) return taken;

            r->refused++;
            r->len = 0;
            r->discarding = 1;
            continue;
        }

        k = n - taken < room ? n - taken : room;
        memcpy(r->buf + r->len, bytes + taken, k);
        r->len += k;
        taken += k;

        if (r->len == sizeof(r->buf) && !memchr(r->buf, '\n', r->len)) {
            r->refused++;
            r->len = 0;
            r->discarding = 1;
        }
    }

    return taken;
}

long irc_reader_line(struct irc_reader *r, char *out)
{
    for (;;) {
        char *lf = memchr(r->buf, '\n', r->len);
        size_t whole, n;

        if (!lf) return -1;

        whole = (size_t)(lf - r->buf) + 1;
        n = whole - 1;

        if (n > 0 && r->buf[n - 1] == '\r') n--;

        memcpy(out, r->buf, n);
        out[n] = '\0';
        memmove(r->buf, r->buf + whole, r->len - whole);
        r->len -= whole;

        if (n > 0) return (long)n;     /* a blank line is nothing, and skipped */
    }
}

/*--------------------------------------------------------------------------
 * Writing a line.
 *------------------------------------------------------------------------*/

static int key_ok(const char *k)
{
    if (!*k) return 0;

    for (; *k; k++) {
        if (*k == ' ' || *k == ';' || *k == '=' || *k == '\r' || *k == '\n') return 0;
    }

    return 1;
}

long irc_write(char *out, size_t cap,
               const struct irc_tag *tags, size_t ntags,
               const char *command,
               const char *const *params, size_t nparams)
{
    char line[IRC_TAGS_OUT_MAX + IRC_LINE_MAX + 4];
    size_t o = 0, msg_start, i;

#define PUT(ch) do { if (o >= sizeof(line)) return IRC_E_TOO_LONG; line[o++] = (ch); } while (0)

    if (ntags > 0) {
        PUT('@');

        for (i = 0; i < ntags; i++) {
            const char *v;

            if (!key_ok(tags[i].key)) return IRC_E_BAD_TAG;
            if (i > 0) PUT(';');

            for (v = tags[i].key; *v; v++) PUT(*v);

            if (tags[i].value && *tags[i].value) {
                PUT('=');

                for (v = tags[i].value; *v; v++) {
                    switch (*v) {
                    case ';':  PUT('\\'); PUT(':');  break;
                    case ' ':  PUT('\\'); PUT('s');  break;
                    case '\\': PUT('\\'); PUT('\\'); break;
                    case '\r': PUT('\\'); PUT('r');  break;
                    case '\n': PUT('\\'); PUT('n');  break;
                    default:   PUT(*v);
                    }
                }
            }

            if (o + 1 > IRC_TAGS_OUT_MAX) return IRC_E_TAGS_TOO_LONG;
        }

        PUT(' ');

        if (o > IRC_TAGS_OUT_MAX) return IRC_E_TAGS_TOO_LONG;
    }

    msg_start = o;

    if (!command || !command_ok(command, strlen(command))) return IRC_E_BAD_COMMAND;

    for (const char *c = command; *c; c++) PUT(*c);

    for (i = 0; i < nparams; i++) {
        const char *p = params[i];
        int last = i + 1 == nparams;
        int colon = 0;

        if (!p) return IRC_E_BAD_PARAM;
        if (strpbrk(p, "\r\n")) return IRC_E_FORBIDDEN;

        if (*p == '\0' || *p == ':' || strchr(p, ' ')) {
            if (!last) return IRC_E_BAD_PARAM;
            colon = 1;
        }

        PUT(' ');
        if (colon) PUT(':');

        for (; *p; p++) PUT(*p);
    }

    if (o - msg_start + 2 > IRC_LINE_MAX) return IRC_E_TOO_LONG;

    PUT('\r');
    PUT('\n');

#undef PUT

    if (o > cap) return IRC_E_ROOM;

    memcpy(out, line, o);
    return (long)o;
}

/*--------------------------------------------------------------------------
 * Splitting a long message.
 *------------------------------------------------------------------------*/

static size_t char_len(unsigned char c)
{
    if (c < 0x80) return 1;
    if ((c & 0xE0) == 0xC0) return 2;
    if ((c & 0xF0) == 0xE0) return 3;
    if ((c & 0xF8) == 0xF0) return 4;
    return 1;
}

size_t irc_split(const char *text, size_t len, size_t room, size_t *skip)
{
    size_t n, s;

    if (len == 0) {
        *skip = 0;
        return 0;
    }

    if (len <= room) {
        *skip = len;
        return len;
    }

    n = room;

    /* Never inside a character: back to where the one at `n` begins. */
    while (n > 0 && ((unsigned char)text[n] & 0xC0) == 0x80) n--;

    if (n == 0) {
        /* Less room than one character: that character, whole. */
        n = char_len((unsigned char)text[0]);
        if (n > len) n = len;
        *skip = n;
        return n;
    }

    /* The piece ends exactly before a space: the space goes with neither. */
    if (text[n] == ' ') {
        *skip = n + 1;
        return n;
    }

    for (s = n; s > 0; s--) {
        if (text[s - 1] == ' ') break;
    }

    if (s > 1) {
        *skip = s;          /* past the space */
        return s - 1;       /* without it */
    }

    *skip = n;
    return n;
}

size_t irc_text_room(const char *command, const char *target,
                     size_t source_len, size_t nicklen)
{
    size_t used, src = source_len ? source_len : nicklen + 1 + 10 + 1 + 63;

    /* ":" source " " command " " target " :" text CR LF */
    used = 1 + src + 1 + strlen(command) + 1 + strlen(target) + 2 + 2;

    return used >= IRC_LINE_MAX ? 0 : IRC_LINE_MAX - used;
}

/*--------------------------------------------------------------------------
 * Names.
 *------------------------------------------------------------------------*/

int irc_casemapping(const char *name)
{
    if (!name) return IRC_CASE_ASCII;
    if (strcmp(name, "rfc1459") == 0) return IRC_CASE_RFC1459;
    if (strcmp(name, "strict-rfc1459") == 0) return IRC_CASE_STRICT_RFC1459;
    return IRC_CASE_ASCII;
}

static char fold(char c, int mapping)
{
    if (c >= 'A' && c <= 'Z') return (char)(c + 32);

    if (mapping != IRC_CASE_ASCII) {
        if (c == '[') return '{';
        if (c == ']') return '}';
        if (c == '\\') return '|';
        if (c == '~' && mapping == IRC_CASE_RFC1459) return '^';
    }

    return c;
}

void irc_casefold(char *s, size_t len, int mapping)
{
    size_t i;

    for (i = 0; i < len; i++) s[i] = fold(s[i], mapping);
}

int irc_caseequal(const char *a, size_t alen, const char *b, size_t blen, int mapping)
{
    size_t i;

    if (alen != blen) return 0;

    for (i = 0; i < alen; i++) {
        if (fold(a[i], mapping) != fold(b[i], mapping)) return 0;
    }

    return 1;
}

static int hexval(char c)
{
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

int irc_isupport(const char *token, size_t len, char *key_out, char *value, size_t cap)
{
    size_t i = 0, k = 0, o = 0;
    int removed = 0;

    if (cap == 0) return -1;
    value[0] = '\0';

    if (len > 0 && token[0] == '-') {
        removed = 1;
        i = 1;
    }

    for (; i < len && token[i] != '='; i++) {
        char c = token[i];

        if (!((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')))
            return -1;
        if (k == 63) return -1;

        key_out[k++] = c;
    }

    key_out[k] = '\0';
    if (k == 0) return -1;

    if (i < len && token[i] == '=') {
        if (removed) return -1;

        for (i++; i < len; i++) {
            char c = token[i];

            if (c == '\\' && i + 3 < len && token[i + 1] == 'x'
                && hexval(token[i + 2]) >= 0 && hexval(token[i + 3]) >= 0) {
                c = (char)(hexval(token[i + 2]) * 16 + hexval(token[i + 3]));
                i += 3;
            }

            if (o + 1 >= cap) return -1;
            value[o++] = c;
        }
    }

    value[o] = '\0';
    return removed;
}

int irc_prefix(const char *value, char *modes, char *symbols)
{
    const char *close;
    size_t nm, ns;

    modes[0] = symbols[0] = '\0';

    if (!value || !*value) return 0;
    if (value[0] != '(') return -1;

    close = strchr(value, ')');
    if (!close) return -1;

    nm = (size_t)(close - value - 1);
    ns = strlen(close + 1);

    if (nm != ns || nm > 31) return -1;

    memcpy(modes, value + 1, nm);
    modes[nm] = '\0';
    memcpy(symbols, close + 1, ns);
    symbols[ns] = '\0';
    return 0;
}

int irc_cap_next(const char *list, size_t len, size_t *at,
                 const char **name, size_t *name_len,
                 const char **value, size_t *value_len)
{
    size_t i = *at, start, eq;

    while (i < len && list[i] == ' ') i++;
    if (i >= len) {
        *at = len;
        return 0;
    }

    start = i;
    while (i < len && list[i] != ' ') i++;
    *at = i;

    for (eq = start; eq < i && list[eq] != '='; eq++) {}

    *name = list + start;
    *name_len = eq - start;
    *value = list + i;
    *value_len = 0;

    if (eq < i) {
        *value = list + eq + 1;
        *value_len = i - eq - 1;
    }

    return 1;
}

/*--------------------------------------------------------------------------
 * mIRC's formatting.
 *------------------------------------------------------------------------*/

static int two_digits(const char *t, size_t len, size_t *i, int *out)
{
    int v;

    if (*i >= len || t[*i] < '0' || t[*i] > '9') return 0;

    v = t[(*i)++] - '0';

    if (*i < len && t[*i] >= '0' && t[*i] <= '9') v = v * 10 + (t[(*i)++] - '0');

    *out = v;
    return 1;
}

static int six_hex(const char *t, size_t len, size_t *i, int *out)
{
    int v = 0, k;

    if (*i + 6 > len) return 0;

    for (k = 0; k < 6; k++) {
        int h = hexval(t[*i + (size_t)k]);

        if (h < 0) return 0;
        v = v * 16 + h;
    }

    *i += 6;
    *out = v + IRC_COLOUR_HEX;
    return 1;
}

size_t irc_format(const char *text, size_t len, char *out,
                  struct irc_run *runs, size_t maxruns, size_t *nruns)
{
    unsigned style = 0;
    int fg = IRC_COLOUR_NONE, bg = IRC_COLOUR_NONE;
    size_t i = 0, o = 0, nr = 0;

    while (i < len) {
        unsigned char c = (unsigned char)text[i];
        unsigned was_style = style;
        int was_fg = fg, was_bg = bg;

        switch (c) {
        case 0x02: style ^= IRC_BOLD; i++; break;
        case 0x1D: style ^= IRC_ITALIC; i++; break;
        case 0x1F: style ^= IRC_UNDERLINE; i++; break;
        case 0x1E: style ^= IRC_STRIKE; i++; break;
        case 0x11: style ^= IRC_MONO; i++; break;
        case 0x16: style ^= IRC_REVERSE; i++; break;
        case 0x0F: style = 0; fg = bg = IRC_COLOUR_NONE; i++; break;
        case 0x03: {
            int f, b;

            i++;

            if (two_digits(text, len, &i, &f)) {
                fg = f;

                if (i + 1 < len && text[i] == ',' && text[i + 1] >= '0' && text[i + 1] <= '9') {
                    i++;
                    two_digits(text, len, &i, &b);
                    bg = b;
                }
            } else {
                fg = bg = IRC_COLOUR_NONE;
            }

            break;
        }
        case 0x04: {
            int f, b;

            i++;

            if (six_hex(text, len, &i, &f)) {
                fg = f;

                if (i < len && text[i] == ',') {
                    size_t j = i + 1;

                    if (six_hex(text, len, &j, &b)) {
                        bg = b;
                        i = j;
                    }
                }
            } else {
                fg = bg = IRC_COLOUR_NONE;
            }

            break;
        }
        default:
            /* Ordinary text: into the current run, starting one if none. */
            if (nr == 0) {
                if (maxruns > 0) {
                    runs[0].start = o;
                    runs[0].len = 0;
                    runs[0].style = style;
                    runs[0].fg = fg;
                    runs[0].bg = bg;
                    nr = 1;
                }
            }

            out[o++] = (char)c;
            if (nr > 0) runs[nr - 1].len++;
            i++;
            continue;
        }

        /* The look changed: the next text is a run of its own, if there is
         * room for one; an empty run just takes the new look. */
        if (style == was_style && fg == was_fg && bg == was_bg) continue;
        if (nr == 0) continue;

        if (runs[nr - 1].len == 0) {
            runs[nr - 1].style = style;
            runs[nr - 1].fg = fg;
            runs[nr - 1].bg = bg;

            /* Back to the look before it: one run, as if nothing happened. */
            if (nr > 1 && runs[nr - 2].style == style && runs[nr - 2].fg == fg
                && runs[nr - 2].bg == bg)
                nr--;
        } else if (nr < maxruns) {
            runs[nr].start = o;
            runs[nr].len = 0;
            runs[nr].style = style;
            runs[nr].fg = fg;
            runs[nr].bg = bg;
            nr++;
        }
    }

    /* A trailing look with no text after it is no run. */
    if (nr > 0 && runs[nr - 1].len == 0) nr--;

    *nruns = nr;
    return o;
}

/*--------------------------------------------------------------------------
 * Text in UTF-8.
 *------------------------------------------------------------------------*/

int irc_valid_utf8(const char *s, size_t len)
{
    size_t i = 0;

    while (i < len) {
        unsigned char c = (unsigned char)s[i];
        uint32_t cp;
        size_t n, k;

        if (c < 0x80) {
            i++;
            continue;
        }

        if (c >= 0xC2 && c <= 0xDF) { n = 2; cp = c & 0x1F; }
        else if ((c & 0xF0) == 0xE0) { n = 3; cp = c & 0x0F; }
        else if (c >= 0xF0 && c <= 0xF4) { n = 4; cp = c & 0x07; }
        else return 0;

        if (i + n > len) return 0;

        for (k = 1; k < n; k++) {
            unsigned char d = (unsigned char)s[i + k];

            if ((d & 0xC0) != 0x80) return 0;
            cp = (cp << 6) | (d & 0x3F);
        }

        if (n == 3 && (cp < 0x800 || (cp >= 0xD800 && cp <= 0xDFFF))) return 0;
        if (n == 4 && (cp < 0x10000 || cp > 0x10FFFF)) return 0;

        i += n;
    }

    return 1;
}

size_t irc_to_utf8(const char *in, size_t len, char *out)
{
    size_t i, o = 0;

    if (irc_valid_utf8(in, len)) {
        memcpy(out, in, len);
        return len;
    }

    for (i = 0; i < len; i++) {
        unsigned char c = (unsigned char)in[i];

        if (c < 0x80) {
            out[o++] = (char)c;
        } else {
            out[o++] = (char)(0xC0 | (c >> 6));
            out[o++] = (char)(0x80 | (c & 0x3F));
        }
    }

    return o;
}

/*--------------------------------------------------------------------------
 * CTCP.
 *------------------------------------------------------------------------*/

int irc_ctcp(const char *text, size_t len,
             const char **cmd, size_t *cmd_len, const char **arg, size_t *arg_len)
{
    size_t end, i;

    if (len < 2 || text[0] != 0x01) return 0;

    end = text[len - 1] == 0x01 ? len - 1 : len;

    for (i = 1; i < end && text[i] != ' '; i++) {}

    *cmd = text + 1;
    *cmd_len = i - 1;
    *arg = text + end;
    *arg_len = 0;

    if (i < end) {
        *arg = text + i + 1;
        *arg_len = end - i - 1;
    }

    return 1;
}

/*--------------------------------------------------------------------------
 * SASL PLAIN.
 *------------------------------------------------------------------------*/

static void wipe(void *p, size_t n)
{
    volatile unsigned char *v = p;

    while (n--) *v++ = 0;
}

int irc_sasl_plain(const char *authcid, size_t alen, const uint8_t *password, size_t plen,
                   char pieces[IRC_SASL_PIECES][IRC_SASL_PIECE + 1])
{
    uint8_t plain[2 + 2 * IRC_SASL_FIELD];
    char b64[((sizeof(plain) + 2) / 3) * 4];
    size_t n = 0, len, at = 0;
    int count = 0;

    if (alen == 0 || alen > IRC_SASL_FIELD || plen > IRC_SASL_FIELD) return -1;
    if (memchr(authcid, 0, alen) || memchr(password, 0, plen)) return -1;

    /* authzid (empty: the server takes it from authcid), authcid, password. */
    plain[n++] = 0;
    memcpy(plain + n, authcid, alen);
    n += alen;
    plain[n++] = 0;
    memcpy(plain + n, password, plen);
    n += plen;

    len = base64_encode(plain, n, b64);
    wipe(plain, sizeof(plain));

    while (at < len) {
        size_t k = len - at > IRC_SASL_PIECE ? IRC_SASL_PIECE : len - at;

        memcpy(pieces[count], b64 + at, k);
        pieces[count][k] = '\0';
        count++;
        at += k;
    }

    /* A message that ends on a whole piece is told it ended by a `+`. */
    if (len % IRC_SASL_PIECE == 0) {
        pieces[count][0] = '+';
        pieces[count][1] = '\0';
        count++;
    }

    wipe(b64, sizeof(b64));
    return count;
}

/*--------------------------------------------------------------------------
 * The flood timer.
 *------------------------------------------------------------------------*/

void irc_flood_init(struct irc_flood *f, uint64_t cost, uint64_t ahead)
{
    f->timer = 0;
    f->cost = cost;
    f->ahead = ahead;
}

uint64_t irc_flood_take(struct irc_flood *f, uint64_t now)
{
    if (f->timer < now) f->timer = now;

    /* RFC 1459 §8.10: lines are read while the timer is less than `ahead`
     * past now, and each read puts it `cost` further on. */
    if (f->timer - now >= f->ahead) return f->timer - now - f->ahead + 1;

    f->timer += f->cost;
    return 0;
}
