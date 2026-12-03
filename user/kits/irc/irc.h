/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_IRC_H
#define KOSMOS_IRC_H

/*
 * **The IRC Kit's arithmetic** (`docs/irc.md`, C1): a line read into its
 * parts and written back, a long message split, the case rules for names,
 * `RPL_ISUPPORT`'s tokens, CAP's lists, mIRC's colours, CTCP, SASL PLAIN's
 * message and RFC 1459's flood timer.
 *
 * **It does no I/O and allocates nothing.** It is handed bytes and answers
 * parts, or handed parts and answers bytes, in buffers the caller owns - so
 * it runs in Chat's background half, in a server, and on the Mac in
 * `tools/test_irc.c`. `irc_kosmos.c` is its Lua door.
 *
 * The limits are the Modern IRC documentation's: a message is at most 512
 * bytes with its CR LF; the tags in front of it at most 8191 more as a
 * client receives them (the `@` and the space after included), and at most
 * 4096 as a client sends them. A line past them is refused whole, never cut.
 */

#include <stddef.h>
#include <stdint.h>

#define IRC_LINE_MAX      512u    /* the message, CR LF included */
#define IRC_TAGS_IN_MAX   8191u   /* tags a client may receive */
#define IRC_TAGS_OUT_MAX  4096u   /* tags a client may send */
#define IRC_MAX_PARAMS    32u     /* RFC 1459 says 15; servers send more in 005 */
#define IRC_MAX_TAGS      64u
#define IRC_WIRE_MAX      (IRC_TAGS_IN_MAX + IRC_LINE_MAX)

/* Why a line was refused. */
#define IRC_OK               0
#define IRC_E_EMPTY         -1  /* nothing but spaces */
#define IRC_E_TOO_LONG      -2  /* the message past 512 */
#define IRC_E_TAGS_TOO_LONG -3  /* the tags past their limit */
#define IRC_E_NO_COMMAND    -4  /* a source or tags and nothing after */
#define IRC_E_BAD_COMMAND   -5  /* not letters, nor three digits */
#define IRC_E_TOO_MANY      -6  /* more parameters or tags than there is room for */
#define IRC_E_FORBIDDEN     -7  /* NUL, CR or LF where they cannot be */
#define IRC_E_BAD_TAG       -8  /* a tag with no name */
#define IRC_E_ROOM          -9  /* the caller's buffer is too small */
#define IRC_E_BAD_PARAM    -10  /* a middle parameter that is empty, has a space
                                   or starts with ':' */

/* One tag, its value's escapes undone; `value` is "" when it had none. */
struct irc_tag {
    const char *key;
    const char *value;
};

/*
 * A line in its parts. Every pointer is into `buf`, NUL-terminated: the
 * line is copied there and cut in place, so the caller's bytes are left as
 * they were. `source` is NULL when the line had none.
 */
struct irc_msg {
    char           buf[IRC_WIRE_MAX + 1];
    struct irc_tag tags[IRC_MAX_TAGS];
    size_t         ntags;
    const char    *source;
    const char    *command;
    const char    *params[IRC_MAX_PARAMS];
    size_t         nparams;
};

/* `line`, without its CR LF (a trailing CR or LF is taken off if there).
 * IRC_OK, or why not. */
int irc_parse(const char *line, size_t len, struct irc_msg *out);

/* A message's source split: `nick!user@host`, any of the three missing.
 * Each out is a pointer and length into `src`; a missing part has length 0. */
void irc_source(const char *src, size_t len,
                const char **nick, size_t *nick_len,
                const char **user, size_t *user_len,
                const char **host, size_t *host_len);

/* What an error code means, in a few words. */
const char *irc_error(int code);

/*
 * **Lines out of a stream**: bytes fed as they arrive, lines taken out
 * whole. A line longer than IRC_WIRE_MAX is refused - counted in `refused`
 * and thrown away up to its LF - so a hostile server cannot make it grow.
 */
struct irc_reader {
    char     buf[IRC_WIRE_MAX + 2];
    size_t   len;
    int      discarding;      /* inside a line already refused */
    uint64_t refused;
};

void irc_reader_init(struct irc_reader *r);

/* How many of `n` bytes were taken: all of them, unless the buffer is
 * holding a whole line the caller has not taken out yet. */
size_t irc_reader_feed(struct irc_reader *r, const char *bytes, size_t n);

/* The next whole line, copied into `out` (its CR LF taken off) and its
 * length; -1 when there is none yet. `out` must hold IRC_WIRE_MAX + 1. */
long irc_reader_line(struct irc_reader *r, char *out);

/*
 * **A line written**: tags (escaped), the command, its parameters, the
 * last with ':' when it needs one, and CR LF. The length, or a negative
 * IRC_E_*. Nothing in a parameter may be NUL, CR or LF: that is how one
 * line becomes two, and a message from a person must never be able to say
 * `\r\nQUIT`.
 */
long irc_write(char *out, size_t cap,
               const struct irc_tag *tags, size_t ntags,
               const char *command,
               const char *const *params, size_t nparams);

/*
 * **A long message split**: how many bytes of `text` the next piece takes,
 * at most `room`, ending at the last space inside it where there is one
 * and never inside a UTF-8 character; `*skip` is that piece plus the space
 * it ended at, which is where the next piece starts. 0 when `text` is empty.
 */
size_t irc_split(const char *text, size_t len, size_t room, size_t *skip);

/*
 * The bytes a PRIVMSG's or NOTICE's text may take to `target`, counting
 * what the server puts in front when it passes it on - `:nick!user@host `
 * - so the line the others receive is still 512. `source_len` is that
 * prefix's length without ':' and space, or 0 for the worst a server
 * allows (a nickname of `nicklen`, a ten-byte user and a 63-byte host).
 */
size_t irc_text_room(const char *command, const char *target,
                     size_t source_len, size_t nicklen);

/* Case rules (`CASEMAPPING` in 005). */
#define IRC_CASE_ASCII           0
#define IRC_CASE_RFC1459         1   /* []\~ are the capitals of {}|^ */
#define IRC_CASE_STRICT_RFC1459  2   /* []\ of {}|, and ^ is itself */

int  irc_casemapping(const char *name);         /* by its 005 name; ASCII if unknown */
void irc_casefold(char *s, size_t len, int mapping);     /* to lower case, in place */
int  irc_caseequal(const char *a, size_t alen, const char *b, size_t blen, int mapping);

/*
 * **One `RPL_ISUPPORT` token**: `KEY`, `KEY=value` or `-KEY`, its value's
 * `\xHH` escapes undone into `value` (which holds `cap` bytes, NUL ended).
 * 1 when the token removes the key, 0 when it sets it, negative when it is
 * not a token. `key` is copied into `key_out` (64 bytes).
 */
int irc_isupport(const char *token, size_t len, char *key_out, char *value, size_t cap);

/* `PREFIX`'s value, `(ov)@+`, into its modes and its symbols, each NUL ended
 * and at most 32 bytes. 0, or -1 when it is not that shape. */
int irc_prefix(const char *value, char *modes, char *symbols);

/* **CAP's list**, one capability at a time: `*at` moves past it. 1 with the
 * name and the value (after '=', length 0 when none), 0 at the end. A name
 * may start with '-' (CAP ACK's removal); that is left in the name. */
int irc_cap_next(const char *list, size_t len, size_t *at,
                 const char **name, size_t *name_len,
                 const char **value, size_t *value_len);

/*
 * **mIRC's formatting**: bold ^B, colour ^C (`fg[,bg]`, one or two digits
 * each), hex colour ^D (`RRGGBB[,RRGGBB]`), reset ^O, monospace ^Q, reverse
 * ^V, italics ^], strikethrough ^^, underline ^_. The text without them is
 * written into `out`, and each stretch of one look is a run.
 */
#define IRC_BOLD       0x01u
#define IRC_ITALIC     0x02u
#define IRC_UNDERLINE  0x04u
#define IRC_STRIKE     0x08u
#define IRC_MONO       0x10u
#define IRC_REVERSE    0x20u

#define IRC_COLOUR_NONE  (-1)
#define IRC_COLOUR_HEX   0x1000000   /* added to 0xRRGGBB for ^D's colours */

struct irc_run {
    size_t   start, len;     /* in `out` */
    unsigned style;          /* IRC_BOLD | ... */
    int      fg, bg;         /* 0-98, 0xRRGGBB + IRC_COLOUR_HEX, or NONE */
};

/* The plain text's length; `*nruns` runs written, at most `maxruns` (the
 * last run takes the rest when there are more looks than room). `out` must
 * hold `len` bytes. */
size_t irc_format(const char *text, size_t len, char *out,
                  struct irc_run *runs, size_t maxruns, size_t *nruns);

/*
 * **Text in UTF-8**: as it is when it is valid UTF-8, and otherwise each
 * byte read as Latin-1, which is what old clients send. `out` must hold
 * 2 * len bytes. The length written.
 */
size_t irc_to_utf8(const char *in, size_t len, char *out);
int    irc_valid_utf8(const char *s, size_t len);

/* **CTCP**: 1 when `text` is `\1COMMAND arg\1` (the closing \1 optional),
 * with the command and its argument; 0 when it is ordinary text. */
int irc_ctcp(const char *text, size_t len,
             const char **cmd, size_t *cmd_len, const char **arg, size_t *arg_len);

/*
 * **SASL PLAIN's message**, `authzid NUL authcid NUL password` in base64
 * (RFC 4616), cut into the 400-byte pieces AUTHENTICATE carries, with a
 * last `+` when the message is an exact multiple of 400. Each piece is
 * written NUL ended into `pieces`, 401 bytes apart. How many pieces, or
 * negative when the name and password do not fit (300 bytes each).
 */
#define IRC_SASL_PIECE   400u
#define IRC_SASL_FIELD   300u
#define IRC_SASL_PIECES  4u
int irc_sasl_plain(const char *authcid, size_t alen, const uint8_t *password, size_t plen,
                   char pieces[IRC_SASL_PIECES][IRC_SASL_PIECE + 1]);

/*
 * **RFC 1459 §8.10's flood timer**, for both sides: a server holding a
 * person to it, and a client keeping itself under a server's. Each line
 * costs `cost`; the timer may run `ahead` past now. Units are the caller's
 * - counter ticks, milliseconds - as long as they are one kind.
 */
struct irc_flood {
    uint64_t timer;
    uint64_t cost, ahead;
};

void irc_flood_init(struct irc_flood *f, uint64_t cost, uint64_t ahead);

/* 0 when a line may go now (and it is counted), or how long until one may. */
uint64_t irc_flood_take(struct irc_flood *f, uint64_t now);

#endif /* KOSMOS_IRC_H */
