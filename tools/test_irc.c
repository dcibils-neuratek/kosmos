/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The IRC Kit's host test (`user/kits/irc/irc.h`, `docs/irc.md` C1).
 *
 * Lines read into their parts and written back, held to the cases of the
 * `ircdocs/parser-tests` set (msg-split, msg-join, userhost-split, written
 * out here rather than read from its YAML) and to lines in the shape Libera
 * and Ergo send - a welcome, 005, CAP LS 302 across lines, SASL, a tagged
 * PRIVMSG. Then the limits: 512 for a message, 8191 for tags received and
 * 4096 for tags sent, every line past them refused whole. Then a stream
 * cut a byte at a time, a hostile endless line, a long message split on
 * spaces and never inside a UTF-8 character, casemapping, 005's tokens,
 * CAP's lists, mIRC's colours, Latin-1, CTCP ACTION, SASL PLAIN's pieces
 * and the flood timer.
 *
 *   cc -std=c11 -O2 -Wall -Wextra -Werror -Iuser/kits/irc \
 *      tools/test_irc.c user/kits/irc/irc.c user/kits/compress/base64_core.c \
 *      -o test_irc && ./test_irc
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "irc.h"

static int failures, checks;

#define CHECK(cond) check((cond), #cond, __FILE__, __LINE__)

static void check(int ok, const char *what, const char *file, int line)
{
    checks++;

    if (!ok) {
        failures++;
        printf("FAIL %s:%d: %s\n", file, line, what);
    }
}

static struct irc_msg M;

static int streq(const char *a, const char *b)
{
    if (!a || !b) return a == b;
    return strcmp(a, b) == 0;
}

/* The value of the last tag called `key`, as a Lua table keeps it. */
static const char *tag(const struct irc_msg *m, const char *key)
{
    const char *v = NULL;
    size_t i;

    for (i = 0; i < m->ntags; i++) {
        if (strcmp(m->tags[i].key, key) == 0) v = m->tags[i].value;
    }

    return v;
}

/*
 * One line, parsed, held to its source, command and parameters. `params`
 * ends with NULL.
 */
static void split_case(const char *line, const char *source, const char *command,
                       const char *const *params)
{
    size_t n = 0;
    int r = irc_parse(line, strlen(line), &M), ok;

    while (params[n]) n++;

    ok = r == IRC_OK && streq(M.source, source) && streq(M.command, command)
         && M.nparams == n;

    for (size_t i = 0; ok && i < n; i++) ok = streq(M.params[i], params[i]);

    checks++;

    if (!ok) {
        failures++;
        printf("FAIL split %s: r=%d source=%s command=%s nparams=%zu\n", line, r,
               M.source ? M.source : "(none)", M.command ? M.command : "(none)", M.nparams);
    }
}

#define P(...) ((const char *const[]){ __VA_ARGS__, NULL })
#define NONE ((const char *const[]){ NULL })

static void test_split(void)
{
    /* ircdocs/parser-tests, msg-split: the simple ones. */
    split_case("foo bar baz asdf", NULL, "foo", P("bar", "baz", "asdf"));
    split_case(":coolguy foo bar baz asdf", "coolguy", "foo", P("bar", "baz", "asdf"));
    split_case("foo bar baz :asdf quux", NULL, "foo", P("bar", "baz", "asdf quux"));
    split_case("foo bar baz :", NULL, "foo", P("bar", "baz", ""));
    split_case("foo bar baz ::asdf", NULL, "foo", P("bar", "baz", ":asdf"));
    split_case(":coolguy foo bar baz :asdf quux", "coolguy", "foo", P("bar", "baz", "asdf quux"));
    split_case(":coolguy foo bar baz :  asdf quux ", "coolguy", "foo",
               P("bar", "baz", "  asdf quux "));
    split_case(":coolguy PRIVMSG bar :lol :) ", "coolguy", "PRIVMSG", P("bar", "lol :) "));
    split_case(":coolguy foo bar baz :", "coolguy", "foo", P("bar", "baz", ""));
    split_case(":coolguy foo bar baz :  ", "coolguy", "foo", P("bar", "baz", "  "));
    split_case(":src JOIN #chan", "src", "JOIN", P("#chan"));
    split_case(":src JOIN :#chan", "src", "JOIN", P("#chan"));
    split_case(":src AWAY", "src", "AWAY", NONE);
    split_case(":src AWAY ", "src", "AWAY", NONE);
    split_case(":cool\tguy foo bar baz", "cool\tguy", "foo", P("bar", "baz"));
    split_case(":coolguy!ag@net\x03" "5w\x03" "ork.admin PRIVMSG foo :bar baz",
               "coolguy!ag@net\x03" "5w\x03" "ork.admin", "PRIVMSG", P("foo", "bar baz"));
    split_case(":coolguy!~ag@n\x02" "et\x03" "05w\x0f" "ork.admin PRIVMSG foo :bar baz",
               "coolguy!~ag@n\x02" "et\x03" "05w\x0f" "ork.admin", "PRIVMSG", P("foo", "bar baz"));
    split_case(":gravel.mozilla.org 432  #momo :Erroneous Nickname: Illegal characters",
               "gravel.mozilla.org", "432", P("#momo", "Erroneous Nickname: Illegal characters"));
    split_case(":gravel.mozilla.org MODE #tckk +n ", "gravel.mozilla.org", "MODE", P("#tckk", "+n"));
    split_case(":services.esper.net MODE #foo-bar +o foobar  ", "services.esper.net", "MODE",
               P("#foo-bar", "+o", "foobar"));
    split_case(":SomeOp MODE #channel :+i", "SomeOp", "MODE", P("#channel", "+i"));
    split_case(":SomeOp MODE #channel +oo SomeUser :AnotherUser", "SomeOp", "MODE",
               P("#channel", "+oo", "SomeUser", "AnotherUser"));

    /* A line's end, however it came: CR LF, LF, or CR. */
    split_case("PING :irc.example.com\r\n", NULL, "PING", P("irc.example.com"));
    split_case("PING :irc.example.com\n", NULL, "PING", P("irc.example.com"));

    /* Tags. */
    CHECK(irc_parse("@a=b;c=32;k;rt=ql7 foo", 22, &M) == IRC_OK);
    CHECK(M.ntags == 4 && streq(tag(&M, "a"), "b") && streq(tag(&M, "c"), "32")
          && streq(tag(&M, "k"), "") && streq(tag(&M, "rt"), "ql7") && streq(M.command, "foo"));

    {
        const char *l = "@a=b\\\\and\\nk;c=72\\s45;d=gh\\:764 foo";

        CHECK(irc_parse(l, strlen(l), &M) == IRC_OK);
        CHECK(streq(tag(&M, "a"), "b\\and\nk") && streq(tag(&M, "c"), "72 45")
              && streq(tag(&M, "d"), "gh;764"));
    }

    {
        const char *l = "@c;h=;a=b :quux ab cd";

        CHECK(irc_parse(l, strlen(l), &M) == IRC_OK);
        CHECK(streq(tag(&M, "c"), "") && streq(tag(&M, "h"), "") && streq(tag(&M, "a"), "b"));
        CHECK(streq(M.source, "quux") && streq(M.command, "ab") && M.nparams == 1
              && streq(M.params[0], "cd"));
    }

    {
        const char *l = "@tag1=value1;tag2;vendor1/tag3=value2;vendor2/tag4 "
                        ":irc.example.com COMMAND param1 param2 :param3 param3";

        CHECK(irc_parse(l, strlen(l), &M) == IRC_OK);
        CHECK(M.ntags == 4 && streq(tag(&M, "vendor1/tag3"), "value2")
              && streq(tag(&M, "vendor2/tag4"), "") && streq(M.source, "irc.example.com")
              && M.nparams == 3 && streq(M.params[2], "param3 param3"));
    }

    {
        const char *l = "@foo=\\\\\\\\\\:\\\\s\\s\\r\\n COMMAND";

        CHECK(irc_parse(l, strlen(l), &M) == IRC_OK);
        CHECK(streq(tag(&M, "foo"), "\\\\;\\s \r\n"));
    }

    {
        const char *l = "@tag1=value\\\\ntest COMMAND";

        CHECK(irc_parse(l, strlen(l), &M) == IRC_OK && streq(tag(&M, "tag1"), "value\\ntest"));
    }

    CHECK(irc_parse("@tag1=value\\1 COMMAND", 21, &M) == IRC_OK && streq(tag(&M, "tag1"), "value1"));
    CHECK(irc_parse("@tag1=value1\\ COMMAND", 21, &M) == IRC_OK && streq(tag(&M, "tag1"), "value1"));

    {
        const char *l = "@tag1=1;tag2=3;tag3=4;tag1=5;vendor/tag2=8 COMMAND";

        CHECK(irc_parse(l, strlen(l), &M) == IRC_OK);
        CHECK(M.ntags == 5 && streq(tag(&M, "tag1"), "5") && streq(tag(&M, "tag2"), "3")
              && streq(tag(&M, "vendor/tag2"), "8"));
    }

    /* Lines in the shape Ergo and Libera send. */
    split_case(":ergo.test 001 dan :Welcome to the ErgoTest IRC Network dan", "ergo.test",
               "001", P("dan", "Welcome to the ErgoTest IRC Network dan"));
    split_case(":ergo.test 005 dan CASEMAPPING=ascii CHANMODES=Ibe,k,fl,CEMRUimnstu CHANTYPES=# "
               "NICKLEN=32 PREFIX=(qaohv)~&@%+ :are supported by this server", "ergo.test", "005",
               P("dan", "CASEMAPPING=ascii", "CHANMODES=Ibe,k,fl,CEMRUimnstu", "CHANTYPES=#",
                 "NICKLEN=32", "PREFIX=(qaohv)~&@%+", "are supported by this server"));
    split_case(":irc.libera.chat CAP * LS * :account-notify away-notify multi-prefix "
               "sasl=PLAIN,EXTERNAL server-time", "irc.libera.chat", "CAP",
               P("*", "LS", "*", "account-notify away-notify multi-prefix sasl=PLAIN,EXTERNAL server-time"));
    split_case("AUTHENTICATE +", NULL, "AUTHENTICATE", P("+"));
    split_case(":irc.libera.chat 903 dan :SASL authentication successful", "irc.libera.chat",
               "903", P("dan", "SASL authentication successful"));
    split_case(":ergo.test 353 dan = #kosmos :@ana +bo dan", "ergo.test", "353",
               P("dan", "=", "#kosmos", "@ana +bo dan"));
    split_case(":ergo.test 433 * dan :Nickname is already in use", "ergo.test", "433",
               P("*", "dan", "Nickname is already in use"));

    {
        const char *l = "@time=2026-12-02T20:00:00.000Z;msgid=Zx3;account=ana "
                        ":ana!~ana@kosmos/ana PRIVMSG #kosmos :hi dan, \x01" "ACTION\x01" " is fine";

        CHECK(irc_parse(l, strlen(l), &M) == IRC_OK);
        CHECK(streq(tag(&M, "time"), "2026-12-02T20:00:00.000Z") && streq(tag(&M, "msgid"), "Zx3")
              && streq(tag(&M, "account"), "ana") && M.nparams == 2
              && streq(M.params[1], "hi dan, \x01" "ACTION\x01" " is fine"));
    }
}

static void test_refused(void)
{
    char big[IRC_WIRE_MAX + 64];
    size_t n;

    CHECK(irc_parse("", 0, &M) == IRC_E_EMPTY);
    CHECK(irc_parse("   ", 3, &M) == IRC_E_EMPTY);
    CHECK(irc_parse("\r\n", 2, &M) == IRC_E_EMPTY);
    CHECK(irc_parse(":src", 4, &M) == IRC_E_NO_COMMAND);
    CHECK(irc_parse(":src ", 5, &M) == IRC_E_NO_COMMAND);
    CHECK(irc_parse("@a=b", 4, &M) == IRC_E_NO_COMMAND);
    CHECK(irc_parse("@a=b :src", 9, &M) == IRC_E_NO_COMMAND);
    CHECK(irc_parse("12 x", 4, &M) == IRC_E_BAD_COMMAND);
    CHECK(irc_parse("1234 x", 6, &M) == IRC_E_BAD_COMMAND);
    CHECK(irc_parse("PRIV-MSG x", 10, &M) == IRC_E_BAD_COMMAND);
    CHECK(irc_parse("@=x CMD", 7, &M) == IRC_E_BAD_TAG);
    CHECK(irc_parse("PRIVMSG #a :one\rtwo", 19, &M) == IRC_E_FORBIDDEN);
    CHECK(irc_parse("PRIVMSG #a :one\ntwo", 19, &M) == IRC_E_FORBIDDEN);
    CHECK(irc_parse("PRIVMSG #a :one\0two", 19, &M) == IRC_E_FORBIDDEN);

    /* Thirty-three parameters: past the room. */
    strcpy(big, "CMD");
    for (int i = 0; i < 33; i++) strcat(big, " p");
    CHECK(irc_parse(big, strlen(big), &M) == IRC_E_TOO_MANY);

    /* The message at 512 with its CR LF is taken, and one byte more is not. */
    memset(big, 'a', sizeof big);
    memcpy(big, "PRIVMSG #a :", 12);
    CHECK(irc_parse(big, 510, &M) == IRC_OK && strlen(M.params[1]) == 498);
    CHECK(irc_parse(big, 511, &M) == IRC_E_TOO_LONG);

    /* Tags of 8191 with the `@` and the space are taken; 8192 are not. */
    n = 0;
    big[n++] = '@';
    big[n++] = 't';
    big[n++] = '=';
    while (n < IRC_TAGS_IN_MAX - 1) big[n++] = 'v';
    big[n++] = ' ';
    memcpy(big + n, "PING :x", 7);
    CHECK(irc_parse(big, n + 7, &M) == IRC_OK && strlen(tag(&M, "t")) == IRC_TAGS_IN_MAX - 4);

    n = 0;
    big[n++] = '@';
    big[n++] = 't';
    big[n++] = '=';
    while (n < IRC_TAGS_IN_MAX) big[n++] = 'v';
    big[n++] = ' ';
    memcpy(big + n, "PING :x", 7);
    CHECK(irc_parse(big, n + 7, &M) == IRC_E_TAGS_TOO_LONG);

    /* And a message at the limit behind tags at theirs: the whole wire. */
    n = 0;
    big[n++] = '@';
    big[n++] = 't';
    big[n++] = '=';
    while (n < IRC_TAGS_IN_MAX - 1) big[n++] = 'v';
    big[n++] = ' ';
    memcpy(big + n, "PRIVMSG #a :", 12);
    memset(big + n + 12, 'b', 510 - 12);
    CHECK(irc_parse(big, n + 510, &M) == IRC_OK);
    CHECK(irc_parse(big, n + 511, &M) != IRC_OK);

    /* Too many tags. */
    n = 0;
    big[n++] = '@';
    for (int i = 0; i < 65; i++) n += (size_t)snprintf(big + n, sizeof big - n, "k%d;", i);
    big[n++] = ' ';
    memcpy(big + n, "CMD", 3);
    CHECK(irc_parse(big, n + 3, &M) == IRC_E_TOO_MANY);

    CHECK(strcmp(irc_error(IRC_E_TOO_LONG), "a line longer than 512 bytes") == 0);
}

static void test_source(void)
{
    const char *n, *u, *h;
    size_t nl, ul, hl;

#define SRC(s, nick, user, host) do { \
        irc_source(s, strlen(s), &n, &nl, &u, &ul, &h, &hl); \
        CHECK(nl == strlen(nick) && memcmp(n, nick, nl) == 0 \
              && ul == strlen(user) && memcmp(u, user, ul) == 0 \
              && hl == strlen(host) && memcmp(h, host, hl) == 0); \
    } while (0)

    /* ircdocs/parser-tests, userhost-split. */
    SRC("coolguy", "coolguy", "", "");
    SRC("coolguy!ag@127.0.0.1", "coolguy", "ag", "127.0.0.1");
    SRC("coolguy!~ag@localhost", "coolguy", "~ag", "localhost");
    SRC("coolguy@127.0.0.1", "coolguy", "", "127.0.0.1");
    SRC("coolguy!ag", "coolguy", "ag", "");
    SRC("coolguy!ag@net\x03" "5w\x03" "ork.admin", "coolguy", "ag", "net\x03" "5w\x03" "ork.admin");
    SRC("coolguy!~ag@n\x02" "et\x03" "05w\x0f" "ork.admin", "coolguy", "~ag", "n\x02" "et\x03" "05w\x0f" "ork.admin");
    SRC("irc.example.com", "irc.example.com", "", "");
#undef SRC
}

static long W(char *out, const char *command, const char *const *params,
              const struct irc_tag *tags, size_t ntags)
{
    size_t n = 0;

    while (params[n]) n++;
    return irc_write(out, IRC_TAGS_OUT_MAX + IRC_LINE_MAX, tags, ntags, command, params, n);
}

static void test_write(void)
{
    char out[IRC_TAGS_OUT_MAX + IRC_LINE_MAX + 8];
    long n;

#define JOINED(want, cmd, params, tags, ntags) do { \
        n = W(out, cmd, params, tags, ntags); \
        CHECK(n == (long)strlen(want) && memcmp(out, want, (size_t)n) == 0); \
        if (n != (long)strlen(want) || memcmp(out, want, strlen(want)) != 0) \
            printf("  wrote %.*s\n", n > 0 ? (int)n : 0, out); \
    } while (0)

    /* ircdocs/parser-tests, msg-join. */
    JOINED("foo bar baz asdf\r\n", "foo", P("bar", "baz", "asdf"), NULL, 0);
    JOINED("foo bar baz :asdf quux\r\n", "foo", P("bar", "baz", "asdf quux"), NULL, 0);
    JOINED("foo bar baz :\r\n", "foo", P("bar", "baz", ""), NULL, 0);
    JOINED("foo bar baz ::asdf\r\n", "foo", P("bar", "baz", ":asdf"), NULL, 0);
    JOINED("foo\r\n", "foo", NONE, NULL, 0);
    JOINED("PRIVMSG #kosmos :hello there\r\n", "PRIVMSG", P("#kosmos", "hello there"), NULL, 0);
    JOINED("PRIVMSG #kosmos hi\r\n", "PRIVMSG", P("#kosmos", "hi"), NULL, 0);
    JOINED("001 dan welcome\r\n", "001", P("dan", "welcome"), NULL, 0);
    JOINED("001 dan :welcome home\r\n", "001", P("dan", "welcome home"), NULL, 0);

    {
        struct irc_tag t[] = { { "a", "b" }, { "c", "32" }, { "k", "" }, { "rt", "ql7" } };

        JOINED("@a=b;c=32;k;rt=ql7 foo\r\n", "foo", NONE, t, 4);
    }

    {
        struct irc_tag t[] = { { "a", "b\\and\nk" }, { "c", "72 45" }, { "d", "gh;764" } };

        JOINED("@a=b\\\\and\\nk;c=72\\s45;d=gh\\:764 foo\r\n", "foo", NONE, t, 3);
    }

    {
        /* What is written reads back as itself. */
        struct irc_tag t[] = { { "+draft/reply", "Zx3" }, { "+typing", "active" } };

        n = W(out, "TAGMSG", P("#kosmos"), t, 2);
        CHECK(n > 0 && irc_parse(out, (size_t)n, &M) == IRC_OK && streq(tag(&M, "+draft/reply"), "Zx3")
              && streq(M.command, "TAGMSG") && streq(M.params[0], "#kosmos"));
    }

    /* A line cannot become two. */
    CHECK(W(out, "PRIVMSG", P("#a", "hi\r\nQUIT :bye"), NULL, 0) == IRC_E_FORBIDDEN);
    CHECK(W(out, "PRIVMSG", P("#a", "hi\nQUIT"), NULL, 0) == IRC_E_FORBIDDEN);
    CHECK(W(out, "PRIVMSG", P("#a\r", "hi"), NULL, 0) == IRC_E_FORBIDDEN);

    {
        /* A tag value with CR LF is escaped, never sent as a line's end. */
        struct irc_tag t[] = { { "x", "a\r\nQUIT" } };

        n = W(out, "TAGMSG", P("#a"), t, 1);
        CHECK(n > 0 && memchr(out, '\n', (size_t)n - 1) == NULL);
    }

    /* Only the last parameter may be empty, hold a space or start with ':'. */
    CHECK(W(out, "MODE", P("#a b", "+o"), NULL, 0) == IRC_E_BAD_PARAM);
    CHECK(W(out, "MODE", P("", "+o"), NULL, 0) == IRC_E_BAD_PARAM);
    CHECK(W(out, "MODE", P(":x", "+o"), NULL, 0) == IRC_E_BAD_PARAM);
    CHECK(W(out, "PRIV MSG", P("#a"), NULL, 0) == IRC_E_BAD_COMMAND);
    CHECK(W(out, "", NONE, NULL, 0) == IRC_E_BAD_COMMAND);

    {
        struct irc_tag t[] = { { "a b", "c" } };

        CHECK(W(out, "foo", NONE, t, 1) == IRC_E_BAD_TAG);
    }

    {
        /* 512 with CR LF is the most; a byte more is refused. */
        char text[600];

        memset(text, 'x', sizeof text);
        text[1] = ' ';             /* a space, so the last takes its ':' */
        text[510 - 12] = '\0';     /* "PRIVMSG #a :" is 12 */
        n = W(out, "PRIVMSG", P("#a", text), NULL, 0);
        CHECK(n == 512);
        text[510 - 12] = 'x';
        text[511 - 12] = '\0';
        CHECK(W(out, "PRIVMSG", P("#a", text), NULL, 0) == IRC_E_TOO_LONG);
    }

    {
        /* Tags sent are held to 4096, `@` and space included. */
        static char v[IRC_TAGS_OUT_MAX];
        struct irc_tag t[] = { { "t", v } };

        memset(v, 'v', sizeof v);
        v[IRC_TAGS_OUT_MAX - 4] = '\0';            /* @ t = v... space: 4096 */
        CHECK(W(out, "PING", P("x"), t, 1) > 0);
        v[IRC_TAGS_OUT_MAX - 4] = 'v';
        v[IRC_TAGS_OUT_MAX - 3] = '\0';
        CHECK(W(out, "PING", P("x"), t, 1) == IRC_E_TAGS_TOO_LONG);
    }

    CHECK(irc_write(out, 5, NULL, 0, "PRIVMSG", P("#a", "hi"), 2) == IRC_E_ROOM);
#undef JOINED
}

static void test_reader(void)
{
    static struct irc_reader r;
    static char line[IRC_WIRE_MAX + 1];
    static char big[IRC_WIRE_MAX * 3];
    const char *s = "PING :a\r\n:x PRIVMSG #k :hi\n\r\n\nNOTICE * :end\r\n";
    size_t i, n;
    long got;
    int count = 0;

    irc_reader_init(&r);

    /* A byte at a time, as a slow connection gives them. */
    for (i = 0; i < strlen(s); i++) {
        CHECK(irc_reader_feed(&r, s + i, 1) == 1);

        while ((got = irc_reader_line(&r, line)) >= 0) {
            count++;
            if (count == 1) CHECK(strcmp(line, "PING :a") == 0);
            if (count == 2) CHECK(strcmp(line, ":x PRIVMSG #k :hi") == 0);
            if (count == 3) CHECK(strcmp(line, "NOTICE * :end") == 0);
        }
    }

    CHECK(count == 3);
    CHECK(irc_reader_line(&r, line) == -1);

    /* A line with no end yet is kept until it has one. */
    irc_reader_feed(&r, "PRIVMSG #k :half", 16);
    CHECK(irc_reader_line(&r, line) == -1);
    irc_reader_feed(&r, " and half\r\n", 11);
    CHECK(irc_reader_line(&r, line) == 25 && strcmp(line, "PRIVMSG #k :half and half") == 0);

    /* An endless line: refused, thrown away up to its end, and the next is read. */
    memset(big, 'z', sizeof big);
    n = irc_reader_feed(&r, big, sizeof big);
    CHECK(n == sizeof big && r.refused == 1);
    CHECK(irc_reader_line(&r, line) == -1);
    irc_reader_feed(&r, "zzz\r\nPING :after\r\n", 18);
    CHECK(irc_reader_line(&r, line) == 11 && strcmp(line, "PING :after") == 0);
    CHECK(r.refused == 1);

    /* Full of whole lines: the rest waits until they are taken out. */
    irc_reader_init(&r);
    n = 0;
    while (n + 10 <= sizeof big) {
        memcpy(big + n, "PING :abc\n", 10);
        n += 10;
    }
    i = irc_reader_feed(&r, big, n);
    CHECK(i < n && r.refused == 0);
    count = 0;

    while (i < n) {
        while (irc_reader_line(&r, line) >= 0) count++;
        i += irc_reader_feed(&r, big + i, n - i);
    }

    while (irc_reader_line(&r, line) >= 0) count++;
    CHECK(count == (int)(n / 10) && r.refused == 0);
}

static void test_splitting(void)
{
    const char *ascii = "the quick brown fox jumps over the lazy dog";
    size_t piece, skip;

    CHECK(irc_split(ascii, strlen(ascii), 100, &skip) == strlen(ascii) && skip == strlen(ascii));
    piece = irc_split(ascii, strlen(ascii), 12, &skip);
    CHECK(piece == 9 && skip == 10);                 /* "the quick" */
    piece = irc_split(ascii, strlen(ascii), 9, &skip);
    CHECK(piece == 9 && skip == 10);                 /* ends before a space */
    piece = irc_split("abcdefghij", 10, 4, &skip);
    CHECK(piece == 4 && skip == 4);                  /* no space: cut where it must */
    CHECK(irc_split("", 0, 10, &skip) == 0 && skip == 0);

    /* "ñ" is two bytes: an odd room never cuts one in half. */
    piece = irc_split("ññññññ", 12, 5, &skip);
    CHECK(piece == 4 && skip == 4);

    /* A four-byte character and less room than it: that character, whole. */
    piece = irc_split("\xF0\x9F\x98\x80x", 5, 2, &skip);
    CHECK(piece == 4 && skip == 4);

    {
        /* A long message in many scripts, split to a room and put back:
         * every piece within the room and whole UTF-8, nothing lost. */
        char text[4000], back[4000];
        const char *words[] = { "hola", "señor", "日本語", "😀", "Ελληνικά", "x", "abcdefghijklmnop" };
        size_t len = 0, at = 0, blen = 0;
        int ok = 1, k = 0;

        while (len < 3000) {
            const char *w = words[k++ % 7];

            memcpy(text + len, w, strlen(w));
            len += strlen(w);
            text[len++] = (k % 5 == 0) ? 'z' : ' ';
        }

        for (size_t room = 7; room < 400; room += 37) {
            at = 0;
            blen = 0;

            while (at < len) {
                piece = irc_split(text + at, len - at, room, &skip);

                if (piece == 0 || piece > room || !irc_valid_utf8(text + at, piece)) ok = 0;
                if (!ok) break;

                if (blen > 0) back[blen++] = ' ';
                memcpy(back + blen, text + at, piece);
                blen += piece;

                /* A piece ending at a space gave it up; any other, nothing. */
                if (skip != piece && !(skip == piece + 1 && text[at + piece] == ' ')) ok = 0;
                at += skip;
            }

            /* Put back with spaces where pieces met at one, they read the
             * same once the spaces are taken out of both. */
            {
                size_t a = 0, b = 0;

                for (size_t i = 0; i < len; i++) if (text[i] != ' ') text[a++] = text[i];
                for (size_t i = 0; i < blen; i++) if (back[i] != ' ') back[b++] = back[i];
                if (a != b || memcmp(text, back, a) != 0) ok = 0;

                /* The spaces taken out above: rebuild the text for the next room. */
                len = 0;
                k = 0;
                while (len < 3000) {
                    const char *w = words[k++ % 7];

                    memcpy(text + len, w, strlen(w));
                    len += strlen(w);
                    text[len++] = (k % 5 == 0) ? 'z' : ' ';
                }
            }
        }

        CHECK(ok);
    }

    /* The room a PRIVMSG has, counting the prefix the server adds. */
    CHECK(irc_text_room("PRIVMSG", "#kosmos", 0, 30) == 512 - (1 + 105 + 1 + 7 + 1 + 7 + 2 + 2));
    CHECK(irc_text_room("PRIVMSG", "#kosmos", strlen("dan!~dan@kosmos/dan"), 30)
          == 512 - (1 + 19 + 1 + 7 + 1 + 7 + 2 + 2));
    {
        char target[600];

        memset(target, '#', sizeof target);
        target[599] = '\0';
        CHECK(irc_text_room("PRIVMSG", target, 0, 30) == 0);
    }
}

static void test_names(void)
{
    char s[32];

    CHECK(irc_casemapping("rfc1459") == IRC_CASE_RFC1459);
    CHECK(irc_casemapping("strict-rfc1459") == IRC_CASE_STRICT_RFC1459);
    CHECK(irc_casemapping("ascii") == IRC_CASE_ASCII);
    CHECK(irc_casemapping("rfc7613") == IRC_CASE_ASCII);
    CHECK(irc_casemapping(NULL) == IRC_CASE_ASCII);

    CHECK(irc_caseequal("#Kosmos[]\\~", 11, "#kosmos{}|^", 11, IRC_CASE_RFC1459));
    CHECK(!irc_caseequal("#Kosmos[]\\~", 11, "#kosmos{}|^", 11, IRC_CASE_ASCII));
    CHECK(irc_caseequal("#Kosmos", 7, "#kOSMOS", 7, IRC_CASE_ASCII));
    CHECK(irc_caseequal("a[]\\", 4, "A{}|", 4, IRC_CASE_STRICT_RFC1459));
    CHECK(!irc_caseequal("a~", 2, "a^", 2, IRC_CASE_STRICT_RFC1459));
    CHECK(!irc_caseequal("ab", 2, "abc", 3, IRC_CASE_ASCII));

    strcpy(s, "Dan[Away]~");
    irc_casefold(s, strlen(s), IRC_CASE_RFC1459);
    CHECK(strcmp(s, "dan{away}^") == 0);
    strcpy(s, "Dan[Away]~");
    irc_casefold(s, strlen(s), IRC_CASE_ASCII);
    CHECK(strcmp(s, "dan[away]~") == 0);
    /* UTF-8 is left as it is. */
    strcpy(s, "Ñandú");
    irc_casefold(s, strlen(s), IRC_CASE_RFC1459);
    CHECK(strcmp(s, "Ñandú") == 0);
}

static void test_isupport(void)
{
    char key[64], value[128], modes[33], symbols[33];

#define TOK(t) irc_isupport(t, strlen(t), key, value, sizeof value)

    CHECK(TOK("CHANTYPES=#&") == 0 && strcmp(key, "CHANTYPES") == 0 && strcmp(value, "#&") == 0);
    CHECK(TOK("-EXCEPTS") == 1 && strcmp(key, "EXCEPTS") == 0 && value[0] == '\0');
    CHECK(TOK("NETWORK=Example\\x20Net") == 0 && strcmp(value, "Example Net") == 0);
    CHECK(TOK("NETWORK=a\\x3Db") == 0 && strcmp(value, "a=b") == 0);
    CHECK(TOK("NETWORK=a\\x") == 0 && strcmp(value, "a\\x") == 0);
    CHECK(TOK("SAFELIST") == 0 && strcmp(key, "SAFELIST") == 0 && value[0] == '\0');
    CHECK(TOK("NICKLEN=30") == 0 && strcmp(value, "30") == 0);
    CHECK(TOK("CHANLIMIT=#:100") == 0 && strcmp(value, "#:100") == 0);
    CHECK(TOK("=x") < 0);
    CHECK(TOK("-A=b") < 0);
    CHECK(TOK("BAD KEY") < 0);
    CHECK(TOK("") < 0);
#undef TOK

    CHECK(irc_prefix("(ov)@+", modes, symbols) == 0 && strcmp(modes, "ov") == 0
          && strcmp(symbols, "@+") == 0);
    CHECK(irc_prefix("(qaohv)~&@%+", modes, symbols) == 0 && strcmp(modes, "qaohv") == 0
          && strcmp(symbols, "~&@%+") == 0);
    CHECK(irc_prefix("", modes, symbols) == 0 && modes[0] == '\0');
    CHECK(irc_prefix("(ov)@", modes, symbols) < 0);
    CHECK(irc_prefix("ov@+", modes, symbols) < 0);
}

static void test_caps(void)
{
    const char *list = "multi-prefix sasl=PLAIN,EXTERNAL  server-time draft/chathistory -away-notify";
    const char *name, *value;
    size_t at = 0, nl, vl;
    int n = 0;

    while (irc_cap_next(list, strlen(list), &at, &name, &nl, &value, &vl)) {
        n++;
        if (n == 1) CHECK(nl == 12 && memcmp(name, "multi-prefix", 12) == 0 && vl == 0);
        if (n == 2) CHECK(nl == 4 && memcmp(name, "sasl", 4) == 0 && vl == 14
                          && memcmp(value, "PLAIN,EXTERNAL", 14) == 0);
        if (n == 4) CHECK(nl == 17 && memcmp(name, "draft/chathistory", 17) == 0);
        if (n == 5) CHECK(nl == 12 && memcmp(name, "-away-notify", 12) == 0);
    }

    CHECK(n == 5);
    at = 0;
    CHECK(irc_cap_next("", 0, &at, &name, &nl, &value, &vl) == 0);
    at = 0;
    CHECK(irc_cap_next("   ", 3, &at, &name, &nl, &value, &vl) == 0);
}

static void test_format(void)
{
    char out[256];
    struct irc_run runs[16];
    size_t nr, n;

#define FMT(t) (n = irc_format(t, strlen(t), out, runs, 16, &nr), out[n] = '\0', n)

    FMT("\x02" "bold" "\x02" " normal");
    CHECK(strcmp(out, "bold normal") == 0 && nr == 2);
    CHECK(runs[0].start == 0 && runs[0].len == 4 && runs[0].style == IRC_BOLD);
    CHECK(runs[1].start == 4 && runs[1].len == 7 && runs[1].style == 0);

    FMT("\x03" "04red" "\x03" " plain");
    CHECK(strcmp(out, "red plain") == 0 && nr == 2 && runs[0].fg == 4 && runs[0].bg == IRC_COLOUR_NONE
          && runs[1].fg == IRC_COLOUR_NONE);

    FMT("\x03" "04,12x");
    CHECK(strcmp(out, "x") == 0 && nr == 1 && runs[0].fg == 4 && runs[0].bg == 12);

    FMT("\x03" "4,1x");
    CHECK(strcmp(out, "x") == 0 && runs[0].fg == 4 && runs[0].bg == 1);

    FMT("\x03" ",12x");                     /* no colour: the comma is text */
    CHECK(strcmp(out, ",12x") == 0 && nr == 1 && runs[0].fg == IRC_COLOUR_NONE);

    FMT("\x03" "123");                      /* two digits at most: "3" is text */
    CHECK(strcmp(out, "3") == 0 && runs[0].fg == 12);

    FMT("\x03" "04,x");                     /* a comma not followed by a digit is text */
    CHECK(strcmp(out, ",x") == 0 && runs[0].fg == 4 && runs[0].bg == IRC_COLOUR_NONE);

    FMT("\x04" "FF8000orange" "\x0F" " plain");
    CHECK(strcmp(out, "orange plain") == 0 && nr == 2 && runs[0].fg == 0xFF8000 + IRC_COLOUR_HEX
          && runs[1].fg == IRC_COLOUR_NONE);

    FMT("\x04" "FF8000,000000x");
    CHECK(strcmp(out, "x") == 0 && runs[0].bg == IRC_COLOUR_HEX);

    FMT("a" "\x02\x02" "b");                /* bold twice is no change */
    CHECK(strcmp(out, "ab") == 0 && nr == 1);

    FMT("\x1D" "it" "\x1F" "u" "\x1E" "s" "\x11" "m" "\x16" "r");
    CHECK(strcmp(out, "itusmr") == 0 && nr == 5 && runs[0].style == IRC_ITALIC
          && runs[4].style == (IRC_ITALIC | IRC_UNDERLINE | IRC_STRIKE | IRC_MONO | IRC_REVERSE));

    FMT("plain" "\x02");                    /* a look with no text after: no run */
    CHECK(strcmp(out, "plain") == 0 && nr == 1);

    FMT("\x02\x03" "04");
    CHECK(n == 0 && nr == 0);

    /* More looks than runs: the last run takes the rest. */
    n = irc_format("a\x02" "b\x02" "c\x02" "d", 7, out, runs, 2, &nr);
    CHECK(n == 4 && nr == 2 && runs[1].start == 1 && runs[1].len == 3);
#undef FMT
}

static void test_text(void)
{
    char out[64];
    size_t n;

    CHECK(irc_valid_utf8("héllo 日本 😀", strlen("héllo 日本 😀")));
    CHECK(!irc_valid_utf8("h\xe9llo", 5));
    CHECK(!irc_valid_utf8("\xc0\xaf", 2));          /* overlong */
    CHECK(!irc_valid_utf8("\xed\xa0\x80", 3));      /* a surrogate */
    CHECK(!irc_valid_utf8("\xf4\x90\x80\x80", 4));  /* past U+10FFFF */
    CHECK(!irc_valid_utf8("\xe2\x82", 2));          /* cut short */

    n = irc_to_utf8("h\xe9llo", 5, out);
    CHECK(n == 6 && memcmp(out, "héllo", 6) == 0);
    n = irc_to_utf8("héllo", 6, out);
    CHECK(n == 6 && memcmp(out, "héllo", 6) == 0);
    n = irc_to_utf8("\xff", 1, out);
    CHECK(n == 2 && memcmp(out, "ÿ", 2) == 0);

    {
        const char *cmd, *arg;
        size_t cl, al;

        CHECK(irc_ctcp("\x01" "ACTION waves" "\x01", 14, &cmd, &cl, &arg, &al) == 1
              && cl == 6 && memcmp(cmd, "ACTION", 6) == 0 && al == 5 && memcmp(arg, "waves", 5) == 0);
        CHECK(irc_ctcp("\x01" "VERSION" "\x01", 9, &cmd, &cl, &arg, &al) == 1 && cl == 7 && al == 0);
        CHECK(irc_ctcp("\x01" "ACTION waves", 13, &cmd, &cl, &arg, &al) == 1 && al == 5);
        CHECK(irc_ctcp("\x01" "PING 12345" "\x01", 12, &cmd, &cl, &arg, &al) == 1
              && cl == 4 && al == 5 && memcmp(arg, "12345", 5) == 0);
        CHECK(irc_ctcp("hello", 5, &cmd, &cl, &arg, &al) == 0);
        CHECK(irc_ctcp("\x01", 1, &cmd, &cl, &arg, &al) == 0);
    }
}

static void test_sasl(void)
{
    char pieces[IRC_SASL_PIECES][IRC_SASL_PIECE + 1];
    char name[400];
    uint8_t pass[400];
    int n;

    n = irc_sasl_plain("jilles", 6, (const uint8_t *)"sesame", 6, pieces);
    CHECK(n == 1 && strcmp(pieces[0], "AGppbGxlcwBzZXNhbWU=") == 0);

    /* 300 bytes of message is 400 of base64: a whole piece, and a `+`. */
    memset(pass, 'p', sizeof pass);
    n = irc_sasl_plain("a", 1, pass, 297, pieces);
    CHECK(n == 2 && strlen(pieces[0]) == 400 && strcmp(pieces[1], "+") == 0);

    /* Longer: pieces of 400 and the rest. */
    n = irc_sasl_plain("a", 1, pass, 298, pieces);
    CHECK(n == 2 && strlen(pieces[0]) == 400 && strlen(pieces[1]) == 4);

    memset(name, 'n', sizeof name);
    n = irc_sasl_plain(name, 300, pass, 300, pieces);
    CHECK(n == 3 && strlen(pieces[0]) == 400 && strlen(pieces[1]) == 400 && strlen(pieces[2]) == 4);

    CHECK(irc_sasl_plain(name, 301, pass, 1, pieces) < 0);
    CHECK(irc_sasl_plain(name, 0, pass, 1, pieces) < 0);
    CHECK(irc_sasl_plain("a\0b", 3, pass, 1, pieces) < 0);
    CHECK(irc_sasl_plain("a", 1, (const uint8_t *)"x\0y", 3, pieces) < 0);
}

static void test_flood(void)
{
    struct irc_flood f;
    int sent = 0;

    /* RFC 1459's own numbers: two seconds a line, ten allowed ahead. */
    irc_flood_init(&f, 2, 10);

    while (irc_flood_take(&f, 100) == 0) sent++;

    CHECK(sent == 5);
    CHECK(irc_flood_take(&f, 100) == 1);
    CHECK(irc_flood_take(&f, 101) == 0);     /* a second later, one more */
    CHECK(irc_flood_take(&f, 101) == 2);
    CHECK(irc_flood_take(&f, 200) == 0);     /* long quiet: the timer is now again */

    sent = 0;
    while (irc_flood_take(&f, 200) == 0) sent++;
    CHECK(sent == 4);
}

int main(void)
{
    test_split();
    test_refused();
    test_source();
    test_write();
    test_reader();
    test_splitting();
    test_names();
    test_isupport();
    test_caps();
    test_format();
    test_text();
    test_sasl();
    test_flood();

    if (failures) {
        printf("FAIL: %d of %d checks on the IRC Kit\n", failures, checks);
        return 1;
    }

    printf("PASS: %d checks on the IRC Kit (lines read, written and split; tags, limits, "
           "a stream; casemapping, 005, CAP, colours, CTCP, SASL PLAIN, flood)\n", checks);
    return 0;
}
