/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The FTP Kit (`ftp.h`, `docs/transfer.md` T7): replies read, commands
 * written, and what both carry read into numbers. No I/O, no allocation;
 * held by `tools/test_ftp.c`.
 */

#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "ftp.h"

/*------------------------------------------------------------------------
 * Replies.
 *----------------------------------------------------------------------*/

void ftp_reader_init(struct ftp_reader *r)
{
    memset(r, 0, sizeof(*r));
}

static int digit(char c) { return c >= '0' && c <= '9'; }

/* Three digits from 1 to 5 first: the code, or -1. */
static int code_of(const char *s, size_t n)
{
    if (n < 3 || !digit(s[0]) || !digit(s[1]) || !digit(s[2]) || s[0] < '1' || s[0] > '5') {
        return -1;
    }

    return (s[0] - '0') * 100 + (s[1] - '0') * 10 + (s[2] - '0');
}

/* A line's words added to the reply's text, a '\n' between lines. */
static int text_add(struct ftp_reader *r, const char *s, size_t n)
{
    size_t need = n + (r->text_n > 0 ? 1 : 0);

    if (r->text_n + need > FTP_TEXT_MAX) {
        return FTP_E_TOO_LONG;
    }

    if (r->text_n > 0) {
        r->text[r->text_n++] = '\n';
    }

    memcpy(r->text + r->text_n, s, n);
    r->text_n += n;
    r->text[r->text_n] = '\0';
    return FTP_OK;
}

/*
 * One whole line, CR LF gone: 1 when it ended a reply, 0 when more lines
 * belong to it, or an FTP_E_*.
 */
static int line_done(struct ftp_reader *r, const char *s, size_t n)
{
    int code = code_of(s, n);

    if (r->code == 0) {
        /* The first line: a code, and a space or a dash after it - or the
         * code alone, which a few servers send for an empty text. */
        if (code < 0 || (n > 3 && s[3] != ' ' && s[3] != '-')) {
            return FTP_E_BAD_REPLY;
        }

        r->text_n = 0;
        r->text[0] = '\0';

        if (n > 3 && s[3] == '-') {
            r->code = code;
            return text_add(r, s + 4, n - 4) < 0 ? FTP_E_TOO_LONG : 0;
        }

        r->code = code;
        if (text_add(r, n > 4 ? s + 4 : s + n, n > 4 ? n - 4 : 0) < 0) {
            return FTP_E_TOO_LONG;
        }
        return 1;
    }

    /* Within a multi-line reply: it ends at the line that starts with the
     * same code and a space (or is the code alone). */
    if (code == r->code && (n == 3 || s[3] == ' ')) {
        return text_add(r, n > 4 ? s + 4 : s + n, n > 4 ? n - 4 : 0) < 0 ? FTP_E_TOO_LONG : 1;
    }

    /* A line between: some servers repeat the code and a dash. */
    if (code == r->code && n > 3 && s[3] == '-') {
        s += 4;
        n -= 4;
    }

    return text_add(r, s, n) < 0 ? FTP_E_TOO_LONG : 0;
}

long ftp_reader_feed(struct ftp_reader *r, const uint8_t *bytes, size_t n,
                     struct ftp_reply *out, int *got)
{
    size_t i;

    *got = 0;

    if (r->err != 0) {
        return r->err;
    }

    for (i = 0; i < n; i++) {
        char c = (char)bytes[i];

        if (c != '\n') {
            if (r->line_n >= FTP_LINE_MAX) {
                r->err = FTP_E_TOO_LONG;
                return r->err;
            }

            r->line[r->line_n++] = c;
            continue;
        }

        /* A line: CR before the LF taken off, a NUL in it refused. */
        {
            size_t len = r->line_n;
            int done;

            if (len > 0 && r->line[len - 1] == '\r') {
                len--;
            }

            if (memchr(r->line, '\0', len) != NULL) {
                r->err = FTP_E_BAD_REPLY;
                return r->err;
            }

            r->line[len] = '\0';
            r->line_n = 0;
            done = line_done(r, r->line, len);

            if (done < 0) {
                r->err = done;
                return r->err;
            }

            if (done == 1) {
                out->code = r->code;
                out->text = r->text;
                out->text_n = r->text_n;
                r->code = 0;
                *got = 1;
                return (long)(i + 1);
            }
        }
    }

    return (long)n;
}

/*------------------------------------------------------------------------
 * Commands.
 *----------------------------------------------------------------------*/

long ftp_command(char *out, size_t room, const char *verb, const char *arg)
{
    size_t v = strlen(verb);
    size_t a = arg != NULL ? strlen(arg) : 0;
    size_t need = v + (arg != NULL ? 1 + a : 0) + 2;

    if (arg != NULL) {
        if (a > FTP_ARG_MAX || strchr(arg, '\r') != NULL || strchr(arg, '\n') != NULL) {
            return FTP_E_FORBIDDEN;
        }
    }

    if (v == 0 || strchr(verb, '\r') != NULL || strchr(verb, '\n') != NULL
        || strchr(verb, ' ') != NULL) {
        return FTP_E_FORBIDDEN;
    }

    if (need + 1 > room) {
        return FTP_E_ROOM;
    }

    memcpy(out, verb, v);

    if (arg != NULL) {
        out[v] = ' ';
        memcpy(out + v + 1, arg, a);
    }

    out[need - 2] = '\r';
    out[need - 1] = '\n';
    out[need] = '\0';
    return (long)need;
}

/*------------------------------------------------------------------------
 * What replies carry.
 *----------------------------------------------------------------------*/

/* A number of digits at `*at`, at most `most`: 1 and `*v`, or 0. */
static int number(const char *s, size_t n, size_t *at, uint64_t most, uint64_t *v)
{
    uint64_t x = 0;
    size_t i = *at;

    if (i >= n || !digit(s[i])) {
        return 0;
    }

    while (i < n && digit(s[i])) {
        x = x * 10 + (uint64_t)(s[i] - '0');

        if (x > most) {
            return 0;
        }

        i++;
    }

    *at = i;
    *v = x;
    return 1;
}

int ftp_parse_epsv(const char *text, size_t n, uint16_t *port)
{
    size_t i;

    /* "(" then the same delimiter three times, the port, the delimiter. */
    for (i = 0; i + 4 < n; i++) {
        if (text[i] == '(') {
            char d = text[i + 1];
            size_t at = i + 4;
            uint64_t p;

            if (d < 33 || d > 126 || text[i + 2] != d || text[i + 3] != d) {
                continue;
            }

            if (number(text, n, &at, 65535, &p) && at < n && text[at] == d && p > 0) {
                *port = (uint16_t)p;
                return FTP_OK;
            }
        }
    }

    return FTP_E_NOT_THERE;
}

int ftp_parse_pasv(const char *text, size_t n, uint8_t address[4], uint16_t *port)
{
    size_t i;

    /* Six numbers with commas between, wherever they start. */
    for (i = 0; i < n; i++) {
        uint64_t v[6];
        size_t at = i;
        int k;

        if (!digit(text[i]) || (i > 0 && digit(text[i - 1]))) {
            continue;
        }

        for (k = 0; k < 6; k++) {
            if (!number(text, n, &at, 255, &v[k])) {
                break;
            }

            if (k < 5) {
                if (at >= n || text[at] != ',') {
                    break;
                }
                at++;
            }
        }

        if (k == 6) {
            address[0] = (uint8_t)v[0];
            address[1] = (uint8_t)v[1];
            address[2] = (uint8_t)v[2];
            address[3] = (uint8_t)v[3];
            *port = (uint16_t)(v[4] * 256 + v[5]);
            return *port != 0 ? FTP_OK : FTP_E_NOT_THERE;
        }
    }

    return FTP_E_NOT_THERE;
}

int ftp_parse_pwd(const char *text, size_t n, char *out, size_t room)
{
    size_t i = 0, o = 0;

    while (i < n && text[i] != '"') {
        i++;
    }

    if (i >= n) {
        return FTP_E_NOT_THERE;
    }

    for (i++; i < n; i++) {
        if (text[i] == '"') {
            if (i + 1 < n && text[i + 1] == '"') {
                i++;                /* "" is one quote */
            } else {
                if (o == 0) {
                    return FTP_E_NOT_THERE;
                }
                out[o] = '\0';
                return FTP_OK;
            }
        }

        if (text[i] == '\n' || text[i] == '\0') {
            return FTP_E_NOT_THERE;
        }

        if (o + 1 >= room) {
            return FTP_E_ROOM;
        }

        out[o++] = text[i];
    }

    return FTP_E_NOT_THERE;
}

/* Days from 1 January 1970 to the given date, in the Gregorian calendar. */
static int64_t days_from_civil(int64_t y, unsigned m, unsigned d)
{
    int64_t era;
    unsigned yoe, doy, doe;

    y -= m <= 2;
    era = (y >= 0 ? y : y - 399) / 400;
    yoe = (unsigned)(y - era * 400);
    doy = (153 * (m + (m > 2 ? (unsigned)-3 : 9)) + 2) / 5 + d - 1;
    doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    return era * 146097 + (int64_t)doe - 719468;
}

static int month_days(int64_t y, unsigned m)
{
    static const unsigned char days[12] = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
    int leap = (y % 4 == 0 && y % 100 != 0) || y % 400 == 0;

    return days[m - 1] + (m == 2 && leap ? 1 : 0);
}

/* A moment, checked, as seconds since 1970: 1, or 0 when it is no date. */
static int moment(int64_t y, unsigned mo, unsigned d, unsigned h, unsigned mi, unsigned s,
                  uint64_t *epoch)
{
    int64_t days;

    if (y < 1970 || y > 9999 || mo < 1 || mo > 12 || d < 1 || (int)d > month_days(y, mo)
        || h > 23 || mi > 59 || s > 60) {
        return 0;
    }

    days = days_from_civil(y, mo, d);
    *epoch = (uint64_t)days * 86400u + h * 3600u + mi * 60u + s;
    return 1;
}

static unsigned two(const char *s) { return (unsigned)((s[0] - '0') * 10 + (s[1] - '0')); }

int ftp_parse_time(const char *s, size_t n, uint64_t *epoch)
{
    size_t i;
    int64_t y;

    if (n < 14) {
        return FTP_E_NOT_THERE;
    }

    for (i = 0; i < 14; i++) {
        if (!digit(s[i])) {
            return FTP_E_NOT_THERE;
        }
    }

    /* A fraction of a second after a dot is allowed, and not kept. */
    if (n > 14) {
        if (s[14] != '.') {
            return FTP_E_NOT_THERE;
        }

        for (i = 15; i < n; i++) {
            if (!digit(s[i])) {
                return FTP_E_NOT_THERE;
            }
        }
    }

    y = (s[0] - '0') * 1000 + (s[1] - '0') * 100 + (s[2] - '0') * 10 + (s[3] - '0');

    return moment(y, two(s + 4), two(s + 6), two(s + 8), two(s + 10), two(s + 12), epoch)
           ? FTP_OK : FTP_E_NOT_THERE;
}

/* Two words equal, without regard to ASCII case. */
static int same_word(const char *a, size_t an, const char *b)
{
    size_t i;

    if (an != strlen(b)) {
        return 0;
    }

    for (i = 0; i < an; i++) {
        char x = a[i], y = b[i];

        if (x >= 'A' && x <= 'Z') x = (char)(x + 32);
        if (y >= 'A' && y <= 'Z') y = (char)(y + 32);
        if (x != y) return 0;
    }

    return 1;
}

int ftp_parse_mlsx(const char *line, size_t n, struct ftp_fact *f)
{
    size_t i = 0;
    int typed = 0;

    memset(f, 0, sizeof(*f));
    f->kind = FTP_KIND_OTHER;

    /* MLST's fact line begins with one space; MLSD's lines do not. */
    if (n > 0 && line[0] == ' ') {
        i = 1;
    }

    /* Facts, each `name=value;`, then one space, then the name. */
    while (i < n && line[i] != ' ') {
        size_t start = i, eq = 0, end;

        while (i < n && line[i] != ';' && line[i] != ' ') {
            if (line[i] == '=' && eq == 0) {
                eq = i;
            }
            i++;
        }

        if (i >= n || line[i] != ';' || eq == 0) {
            return FTP_E_NOT_THERE;
        }

        end = i;
        i++;                        /* the ';' */

        {
            const char *k = line + start, *v = line + eq + 1;
            size_t kn = eq - start, vn = end - eq - 1;

            if (same_word(k, kn, "type")) {
                typed = 1;

                if (same_word(v, vn, "file")) {
                    f->kind = FTP_KIND_FILE;
                } else if (same_word(v, vn, "dir")) {
                    f->kind = FTP_KIND_DIR;
                } else if (same_word(v, vn, "cdir") || same_word(v, vn, "pdir")) {
                    f->kind = FTP_KIND_SKIP;
                } else {
                    f->kind = FTP_KIND_OTHER;
                }
            } else if (same_word(k, kn, "size")) {
                size_t at = 0;
                uint64_t sz;

                if (number(v, vn, &at, UINT64_MAX / 10, &sz) && at == vn) {
                    f->size = sz;
                }
            } else if (same_word(k, kn, "modify")) {
                uint64_t t;

                if (ftp_parse_time(v, vn, &t) == FTP_OK) {
                    f->mtime = t;
                }
            }
        }
    }

    if (i >= n || line[i] != ' ' || i + 1 >= n) {
        return FTP_E_NOT_THERE;
    }

    f->name = line + i + 1;
    f->name_n = n - i - 1;

    if (!typed) {
        f->kind = FTP_KIND_OTHER;
    }

    if ((f->name_n == 1 && f->name[0] == '.')
        || (f->name_n == 2 && f->name[0] == '.' && f->name[1] == '.')) {
        f->kind = FTP_KIND_SKIP;
    }

    return FTP_OK;
}

static const char *const MONTHS[12] = {
    "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec",
};

/* The next word in a line: its start and length, `*at` moved past it and the
 * spaces after. 0 when there is none. */
static int word(const char *s, size_t n, size_t *at, const char **w, size_t *wn)
{
    size_t i = *at;

    while (i < n && s[i] == ' ') {
        i++;
    }

    if (i >= n) {
        return 0;
    }

    *w = s + i;

    while (i < n && s[i] != ' ') {
        i++;
    }

    *wn = (size_t)(s + i - *w);

    while (i < n && s[i] == ' ') {
        i++;
    }

    *at = i;
    return 1;
}

/* Seconds since 1970 to a year, as the calendar has it. */
static int64_t year_of(uint64_t epoch)
{
    int64_t y = 1970 + (int64_t)(epoch / 31556952u);

    /* Corrected by a year either way: a mean year is not a calendar one. */
    while (y > 1970 && (uint64_t)days_from_civil(y, 1, 1) * 86400u > epoch) {
        y--;
    }
    while ((uint64_t)days_from_civil(y + 1, 1, 1) * 86400u <= epoch) {
        y++;
    }

    return y;
}

int ftp_parse_list(const char *line, size_t n, uint64_t now, struct ftp_fact *f)
{
    size_t at = 0;
    const char *w;
    size_t wn;
    const char *perms;
    unsigned mo = 0, d, i;
    uint64_t size = 0;
    int64_t y;
    unsigned h = 0, mi = 0;
    int has_time = 0;

    memset(f, 0, sizeof(*f));

    /* The permissions: ten letters, the first saying what it is. */
    if (!word(line, n, &at, &perms, &wn) || wn < 10) {
        return FTP_E_NOT_THERE;
    }

    switch (perms[0]) {
    case '-': f->kind = FTP_KIND_FILE; break;
    case 'd': f->kind = FTP_KIND_DIR; break;
    case 'l': case 'c': case 'b': case 'p': case 's': f->kind = FTP_KIND_OTHER; break;
    default:  return FTP_E_NOT_THERE;
    }

    /* Links, owner, group, then the size: the size is the last number
     * before a month's name, which is how a missing group is told. */
    {
        const char *words[6];
        size_t lens[6];
        unsigned count = 0;

        for (;;) {
            int is_month = 0;

            if (!word(line, n, &at, &w, &wn)) {
                return FTP_E_NOT_THERE;
            }

            if (wn == 3) {
                for (i = 0; i < 12; i++) {
                    if (same_word(w, 3, MONTHS[i])) {
                        is_month = 1;
                        mo = i + 1;
                    }
                }
            }

            if (is_month && count >= 2) {
                size_t k = 0;

                if (!number(words[count - 1], lens[count - 1], &k, UINT64_MAX / 10, &size)
                    || k != lens[count - 1]) {
                    return FTP_E_NOT_THERE;
                }
                break;
            }

            if (count == 6) {
                return FTP_E_NOT_THERE;
            }

            words[count] = w;
            lens[count] = wn;
            count++;
        }
    }

    /* The day. */
    {
        uint64_t v;
        size_t k = 0;

        if (!word(line, n, &at, &w, &wn) || !number(w, wn, &k, 31, &v) || k != wn) {
            return FTP_E_NOT_THERE;
        }

        d = (unsigned)v;
    }

    /* A year, or a time in the last half year. */
    if (!word(line, n, &at, &w, &wn)) {
        return FTP_E_NOT_THERE;
    }

    if (wn == 5 && w[2] == ':' && digit(w[0]) && digit(w[1]) && digit(w[3]) && digit(w[4])) {
        h = two(w);
        mi = two(w + 3);
        has_time = 1;
        y = year_of(now);
    } else {
        uint64_t v;
        size_t k = 0;

        if (wn != 4 || !number(w, wn, &k, 9999, &v) || k != 4) {
            return FTP_E_NOT_THERE;
        }

        y = (int64_t)v;
    }

    /* The rest of the line is the name; a link's ` -> target` taken off. */
    if (at >= n) {
        return FTP_E_NOT_THERE;
    }

    f->name = line + at;
    f->name_n = n - at;

    if (perms[0] == 'l') {
        for (i = 0; i + 4 <= f->name_n; i++) {
            if (memcmp(f->name + i, " -> ", 4) == 0) {
                f->name_n = i;
                break;
            }
        }
    }

    f->size = f->kind == FTP_KIND_FILE ? size : 0;

    if (moment(y, mo, d, h, mi, 0, &f->mtime)) {
        /* A time without a year that would be ahead of now is last year's. */
        if (has_time && f->mtime > now + 86400u
            && !moment(y - 1, mo, d, h, mi, 0, &f->mtime)) {
            f->mtime = 0;
        }
    } else {
        f->mtime = 0;
    }

    if ((f->name_n == 1 && f->name[0] == '.')
        || (f->name_n == 2 && f->name[0] == '.' && f->name[1] == '.')) {
        f->kind = FTP_KIND_SKIP;
    }

    return FTP_OK;
}

int ftp_next_line(const char *buf, size_t n, size_t *at, const char **line, size_t *line_n,
                  int final)
{
    size_t i = *at;
    const char *nl;

    if (i >= n) {
        return 0;
    }

    nl = memchr(buf + i, '\n', n - i);

    if (nl == NULL) {
        if (!final) {
            return 0;
        }

        *line = buf + i;
        *line_n = n - i;
        *at = n;
    } else {
        *line = buf + i;
        *line_n = (size_t)(nl - (buf + i));
        *at = (size_t)(nl - buf) + 1;
    }

    if (*line_n > 0 && (*line)[*line_n - 1] == '\r') {
        (*line_n)--;
    }

    return 1;
}
