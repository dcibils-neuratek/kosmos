/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_FTP_H
#define KOSMOS_FTP_H

/*
 * **The FTP Kit's arithmetic** (`docs/transfer.md` T7): a control
 * connection's replies read, multi-line ones included (RFC 959 4.2); a
 * command written, refused when its argument could end the line early; and
 * what the replies and the data connection carry, read into numbers - the
 * port a passive data connection is opened to (`EPSV`, RFC 2428, and
 * `PASV`), the folder `PWD` names, a time as `MDTM` and `MLSD` give it
 * (RFC 3659), a listing's line as `MLSD` writes it and as `LIST` writes it
 * in `ls -l`'s manner, where a server has no `MLSD`.
 *
 * **It does no I/O and allocates nothing**, as the IRC Kit does not: it is
 * handed bytes and answers parts, or handed parts and answers bytes, in
 * memory the caller owns. So it runs in the `/Network` file server
 * (`user/servers/ftpfs.c`, which holds the connections and their order),
 * and on the Mac in `tools/test_ftp.c`.
 *
 * **Reading stops at the end of a reply.** `ftp_reader_feed` says how many
 * of the bytes it was given it used, and never reads past the reply it
 * completes: after `234` to `AUTH TLS` the next byte on the connection is
 * TLS's, and must not be taken for the start of another reply.
 */

#include <stddef.h>
#include <stdint.h>

#define FTP_LINE_MAX    1024u   /* a reply's line, CR LF included */
#define FTP_TEXT_MAX    8192u   /* a whole reply's text, kept */
#define FTP_ARG_MAX     4096u   /* a command's argument: a path */

#define FTP_OK               0
#define FTP_E_TOO_LONG      -1  /* a line or a reply past what is kept */
#define FTP_E_BAD_REPLY     -2  /* not three digits and a space or a dash */
#define FTP_E_FORBIDDEN     -3  /* CR, LF or NUL in a command's argument */
#define FTP_E_ROOM          -4  /* the caller's buffer is too small */
#define FTP_E_NOT_THERE     -5  /* the reply does not say what was looked for */

/* A reply read: its code, and its text - every line, joined with '\n',
 * the first line's code and the last line's taken off. `text` is the
 * reader's, good until it is fed again. */
struct ftp_reply {
    int         code;
    const char *text;
    size_t      text_n;
};

struct ftp_reader {
    char   line[FTP_LINE_MAX + 1];
    size_t line_n;
    int    code;                /* a multi-line reply under way: its code */
    int    err;                 /* once set, the connection is over */
    char   text[FTP_TEXT_MAX + 1];
    size_t text_n;
};

void ftp_reader_init(struct ftp_reader *r);

/*
 * Bytes from the control connection read. How many were used, at most `n`
 * and never past the reply completed; `*got` is 1 when `out` holds one, 0
 * when more is needed. A negative FTP_E_* when the server wrote what no
 * reply is - and every call after says the same.
 */
long ftp_reader_feed(struct ftp_reader *r, const uint8_t *bytes, size_t n,
                     struct ftp_reply *out, int *got);

/*
 * `VERB arg\r\n` (or `VERB\r\n` when `arg` is NULL) into `out`: its length,
 * or FTP_E_FORBIDDEN when `arg` holds CR, LF or NUL - a path with a line
 * end in it would be a second command - or FTP_E_ROOM.
 */
long ftp_command(char *out, size_t room, const char *verb, const char *arg);

/* The class of a reply: 1 preliminary, 2 done, 3 more needed, 4 not now,
 * 5 never. */
static inline int ftp_class(int code) { return code / 100; }

/* `229 Entering Extended Passive Mode (|||6446|)`: the port. */
int ftp_parse_epsv(const char *text, size_t n, uint16_t *port);

/* `227 Entering Passive Mode (192,168,1,40,25,46)`: the address and port.
 * The address is the server's word; a careful client opens the data
 * connection to the control connection's address instead. */
int ftp_parse_pasv(const char *text, size_t n, uint8_t address[4], uint16_t *port);

/* `257 "/home/diego" is the current folder`: the path, `""` read as one
 * quote, into `out`. */
int ftp_parse_pwd(const char *text, size_t n, char *out, size_t room);

/* `YYYYMMDDHHMMSS[.sss]`, in UTC: seconds since 1970. */
int ftp_parse_time(const char *s, size_t n, uint64_t *epoch);

/* What a listing's line says of a name. */
#define FTP_KIND_FILE   1u
#define FTP_KIND_DIR    2u
#define FTP_KIND_OTHER  3u      /* a link, a device */
#define FTP_KIND_SKIP   4u      /* `.` and `..`, `cdir` and `pdir`: not names */

struct ftp_fact {
    uint32_t    kind;
    uint64_t    size;           /* 0 when not said */
    uint64_t    mtime;          /* seconds since 1970; 0 when not said */
    const char *name;           /* into the line given, not terminated */
    size_t      name_n;
};

/*
 * A line of `MLSD`, or the fact line of an `MLST` reply (with its leading
 * space): `type=file;size=1024;modify=20261202101200; notes.txt`.
 */
int ftp_parse_mlsx(const char *line, size_t n, struct ftp_fact *f);

/*
 * A line of `LIST` as Unix servers write it, `ls -l`'s columns:
 * `-rw-r--r--   1 diego staff 1024 Dec  2 10:12 notes.txt`. A date with a
 * time and no year is in the year that puts it at or before `now` (seconds
 * since 1970), as `ls` means it. `total 12` and lines in no form this
 * knows are FTP_E_NOT_THERE, to be passed over.
 */
int ftp_parse_list(const char *line, size_t n, uint64_t now, struct ftp_fact *f);

/*
 * The next line of a listing's bytes, from `*at` in `buf`: its start and
 * length without CR LF, `*at` moved past it. 0 when there is none whole.
 * A last line with no line end is taken only when `final` (the data
 * connection has closed).
 */
int ftp_next_line(const char *buf, size_t n, size_t *at, const char **line, size_t *line_n,
                  int final);

#endif /* KOSMOS_FTP_H */
