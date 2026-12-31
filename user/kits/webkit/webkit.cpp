/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **The WebKit Kit** (`webkit.h`, `docs/mailweb.md` W2): WebKit2's UI
 * process as views - a page each, of a size, with its options - whose run
 * loop is run a slice at a time between the window's own events, and whose
 * pictures are painted into the caller's surface when they change. JetSki
 * holds one a tab; Mail will hold one for its message pane.
 *
 * The web and network processes are this image again, in their roles
 * (`kosmos_project_role`), as `webkit2test`'s are.
 *
 * **A slice ends early when a view shown has news**: WebKit says the view
 * needs painting, the loop is stopped, and the window paints it at once -
 * so a page appears as it arrives rather than at the slice's end.
 *
 * Until W2 this was `jetski.cpp`, one page with tabs inside it; the tabs
 * are JetSki's now, and a view knows nothing of them.
 */

#include "webkit.h"

#include <kosmos.h>                 // kosmos_wait, struct process_death
#include <atomic>
#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <utility>

#include <WebKit/WKContext.h>
#include <WebKit/WKContextConfigurationRef.h>
#include <WebKit/WKData.h>
#include <WebKit/WKDownloadClient.h>
#include <WebKit/WKDownloadRef.h>
#include <WebKit/WKErrorRef.h>
#include <WebKit/WKFrame.h>
#include <WebKit/WKFrameInfoRef.h>
#include <WebKit/WKFramePolicyListener.h>
#include <WebKit/WKHitTestResult.h>
#include <WebKit/WKInspector.h>
#include <WebKit/WKNumber.h>
#include <WebKit/WKNavigationActionRef.h>
#include <WebKit/WKNavigationResponseRef.h>
#include <WebKit/WKPage.h>
#include <WebKit/WKPageConfigurationRef.h>
#include <WebKit/WKPageKosmos.h>
#include <WebKit/WKPageLoadTypes.h>
#include <WebKit/WKPageNavigationClient.h>
#include <WebKit/WKPageResourceLoadClient.h>
#include <WebKit/WKPagePrivate.h>
#include <WebKit/WKPageUIClient.h>
#include <WebKit/WKPreferencesRef.h>
#include <WebKit/WKRetainPtr.h>
#include <WebKit/WKString.h>
#include <WebKit/WKURL.h>
#include <WebKit/WKNumber.h>
#include <WebKit/WKArray.h>
#include <WebKit/WKBackForwardListRef.h>
#include <WebKit/WKAuthenticationChallenge.h>
#include <WebKit/WKAuthenticationDecisionListener.h>
#include <WebKit/WKCredential.h>
#include <WebKit/WKProtectionSpace.h>
#include <WebKit/WKProtectionSpaceCurl.h>
#include <WebKit/WKUserContentControllerRef.h>
#include <WebKit/WKUserContentExtensionStoreRef.h>
#include <WebKit/WKURLRequest.h>
#include <WebKit/WKURLResponse.h>
#include <WebKit/WKView.h>
#include <WebKit/WKViewClient.h>
#include <WebKit/WKHTTPCookieStoreRef.h>
#include <WebKit/WKWebsiteDataStoreConfigurationRef.h>
#include <WebKit/WKWebsiteDataStoreRef.h>
#include <WebKit/WKWebsitePolicies.h>
#include <stdlib.h>
#include <unistd.h>
#include <wtf/Deque.h>
#include <wtf/FileSystem.h>
#include <wtf/text/MakeString.h>
#include <wtf/text/StringBuilder.h>
#include <zlib.h>
#include <wtf/MonotonicTime.h>
#include <wtf/RunLoop.h>
#include <wtf/Seconds.h>
#include <wtf/Vector.h>
#include <memory>
#include <algorithm>
#include <sstream>
#include <string>
#include <utility>
#include <vector>

extern "C" int kosmos_webkit_role(unsigned long role);

/* A web or network process arrives here (`user/init/main.c`). */
extern "C" int kosmos_project_role(unsigned long role)
{
    return kosmos_webkit_role(role);
}

namespace {

bool thirdPartiesAllowed = false;    // third parties' cookies, on every page

/*
 * **A view**: WebKit's view and its page, a web process of its own, its
 * options, and what its page has said since it was last asked. Shown or
 * dark is the caller's to say; a dark one goes on unseen and inactive, as
 * a browser's background tab does.
 */
/*
 * **A page's load, traced** (Diego, 15 November 2026: "i find the jetski
 * browser really slow to use and load pages", "start measuring the page
 * load on the m700"; a page on the M700 held at 90%). WebKit tells the
 * page's owner of every request its page makes - sent, answered, ended -
 * through the resource load client, and with `webkit_trace` on, each is
 * kept from the moment it is sent and said in one line when it ends: when
 * it began after the page was asked for, its status, its first byte, its
 * end. While a page loads, what has not ended is said every five seconds;
 * that list is what holds a page at 90%. Off, nothing is kept or said.
 */
struct Load {
    char url[200];
    WTF::MonotonicTime sent, answered;
    int status = 0;
    bool answeredYet = false;
};

bool tracing = false;

/*
 * **Sites allowed** (`adblock.md` B4, Diego: "i want a button that i can
 * press and disable ad blocking and else on a per website basis"): hosts
 * whose pages load with WebKit's content blockers off - Safari's own
 * per-navigation switch, website policies handed with the decision. A
 * host on the list allows itself and every host under it.
 */
Vector<String> allowedSites;

bool allowedSite(const char* host)
{
    String name = String::fromUTF8(host);
    for (auto& site : allowedSites) {
        if (name == site)
            return true;
        if (name.length() > site.length() && name.endsWith(site)
            && name[name.length() - site.length() - 1] == '.')
            return true;
    }
    return false;
}

// Every page's zoom (`webkit_zoom`): 1 is 100%.
double zoomFactor = 1;

struct View {
    int id = 0;
    WKViewRef view = nullptr;
    WKPageRef page = nullptr;
    struct webkit_options options { 1, 1, 1 };
    bool shown = false;
    // **A page given, not fetched** (`webkit_html`): what it was and as
    // whose, kept so Load Pictures can give it again; whether it is in the
    // sandboxed frame (a view without scripts), the page zoom fitting it to
    // the view, whether it has been fitted, which page it is, counted, and
    // whether its load has begun.
    String pageText;
    String pageBase;
    bool wrapped = false;
    bool heldPage = false;          // given while the rule lists compiled
    double zoom = 1;
    bool fitted = false;
    uint32_t given = 0;
    bool begun = false;
    // **Remote loads held** (`webkit_remote`): a view made with `remote` 0
    // has a user content controller of its own - every rule list the others
    // have, and the one that blocks the network while `holding`.
    WKUserContentControllerRef controller = nullptr;
    bool holding = false;
    bool heldByPolicy = false;      // its page carries the policy (`wrapped`)
    unsigned width = 0, height = 0; // its size, which WebKit's C API does not say
    unsigned happened = 0;
    int error = 0;
    bool loading = false;
    bool asked = false;             // a link followed, its load not begun
    bool becameDownload = false;    // its navigation is a download now
    char wanted[2048] { };          // an address asked for as a download (`webkit_download`)
    // **What is under the pointer** (`docs/webkit.html`, *The right
    // button*): the link, its words, the picture and whether it is a field,
    // as WebKit last said; and the words selected, asked of the page after
    // each release of the button and each key.
    char underLink[2048] { };
    char underLabel[256] { };
    char underImage[2048] { };
    bool underEditable = false;
    int foundCount = 0;             // find on the page: -1 past the most
    int foundIndex = 0;             // the shown match, from 1; 0 for none
    String savePath;                // Save page as: where it is going
    long long saved = 0;            // its bytes written, once it is done
    String saveWhy;                 // or why not
    String printPath;               // Print: where to
    String printWhy;                // why it failed
    unsigned printPages { 0 };      // how many sheets the page takes
    int sourceTo = 0;               // the view its source goes to
    char iconPage[2048] { };        // the page that offered an icon
    String iconPath;                // where its icon is going
    char selected[1024] { };
    WTF::MonotonicTime askedAt;
    char going[2048] { };
    long pid = 0;                   // its web process, the last one seen
    bool crashed = false;           // that process ended, since the last load
    long crashedPid = 0;
    char crashedAddress[2048] { };
    char held[2048] { };            // a load waiting for the rule lists
    unsigned blocked = 0;           // what the rule lists kept out of this page
    unsigned cookiesBlocked = 0;
    int cookiesKept = -1;           // -1 until the network process has said
    // **A certificate refused, or taken anyway** (`docs/padlock.html`):
    // the server, `host:port`, whose certificate this view takes as it
    // is, after Open anyway; and while a page is asked for, the server
    // refused and why -
    // which becomes `refused` when the page's own load fails for it.
    char anyway[256] { };
    char refusedHost[256] { };
    int refusedError = 0;
    char refusedReason[256] { };
    bool refused = false;
    char refusedAddress[2048] { };
    // **What was kept out, by whom** (`adblock.md` B4, the shield's *Most
    // blocked on this page*): the host each blocked request was for, and
    // how many; and whether this page was loaded with blocking off, its
    // site being one a person allowed.
    Vector<struct webkit_kept> kept;
    bool unblocked = false;
    WKViewRef inspector = nullptr;  // its Web Inspector's view, while docked
    bool toInspector = false;       // input goes to the inspector's page

    // Its page's load, while traced (`webkit_trace`): the requests not yet
    // ended, and how the ones that did went.
    Vector<struct Load> loads;
    WTF::MonotonicTime traceFrom, lastReport;
    unsigned loadsDone = 0, loadsFailed = 0;

    // Its frames, while traced (*A frame's time, traced*): a turn of the
    // wheel to the picture it brought, and the page drawn into the window.
    struct Times {
        unsigned count = 0;
        double sum = 0, most = 0;
        void add(double ms) { count++; sum += ms; most = std::max(most, ms); }
    } toPicture, drawn, toSlice;
    unsigned pictures = 0, unsliced = 0;
    // **What changed since JetSki last drew** (`testing.md` 18.856): every
    // rectangle WebKit said needs drawing, joined into one, until
    // `webkit_damage` hands it over.
    int damageX0 = 0, damageY0 = 0, damageX1 = 0, damageY1 = 0; // empty when x1 <= x0
    bool wheelWaiting = false, wheelSliced = false;
    WTF::MonotonicTime wheelAt, firstFrame, lastFrame;
};

/*
 * **The children, collected** (Diego, 14 November 2026: "yes fix the
 * zombie processes too"). The web and network processes are this
 * process's children - `ProcessLauncherKosmos.cpp` spawns them - and one
 * that ended stayed in Nebula's table until this process did, because
 * nothing waited for it. Every pump collects whoever has ended, without
 * waiting, and keeps the last few deaths by id: a view whose page stopped
 * asks for its own.
 */
struct Death {
    long pid = 0;
    long code = 0;
    struct process_death death { };
};

constexpr unsigned deathsKept = 16;
Death deaths[deathsKept];
unsigned deathsNext = 0;

void collect()
{
    for (;;) {
        struct wait_result got;
        memset(&got, 0, sizeof got);
        if (kosmos_wait(&got, 1) != 0)
            return;
        auto& d = deaths[deathsNext++ % deathsKept];
        d.pid = static_cast<long>(got.id);
        d.code = static_cast<long>(got.code);
        d.death = got.death;
        d.death.name[sizeof d.death.name - 1] = '\0';
        if (got.death.faulted)
            fprintf(stderr, "webkit: process %ld ended: %s at %#lx, touching %#lx, thread %u\n",
                d.pid, d.death.name, static_cast<unsigned long>(d.death.pc),
                static_cast<unsigned long>(d.death.addr), d.death.thread);
        else
            fprintf(stderr, "webkit: process %ld ended, code %ld\n", d.pid, d.code);
    }
}

const Death* deathOf(long pid)
{
    for (auto& d : deaths) {
        if (pid && d.pid == pid)
            return &d;
    }
    return nullptr;
}

struct Views {
    Vector<std::unique_ptr<View>> all;
    int nextId = 1;
    int opened = 0, opener = 0;     // a view a page opened, not yet told
    int closing = 0;                // a view whose page asked to be closed
    unsigned inspectorWidth = 0, inspectorHeight = 0;
    bool running = false;           // inside `webkit_pump`'s run loop
    WTF::RunLoop::Timer* slice = nullptr;

    void stop()
    {
        if (running) {
            running = false;
            WTF::RunLoop::mainSingleton().stop();
        }
    }

    View* find(int id)
    {
        for (auto& view : all) {
            if (view->id == id)
                return view.get();
        }
        return nullptr;
    }
};

Views views;

View* viewOf(const void* clientInfo)
{
    return const_cast<View*>(static_cast<const View*>(clientInfo));
}

// What a view shown has is told at once; a dark one waits its turn, unless
// it finished or ended, which the caller draws (a tab's title, its spinner).
void told(View* view, unsigned what)
{
    view->happened |= what;
    if (view->shown || what & (WEBKIT_FINISHED | WEBKIT_FAILED | WEBKIT_CRASHED))
        views.stop();
}

void copy(WKStringRef, char* into, size_t room);
void urlInto(WKURLRef, char* into, size_t room);

void didStart(WKPageRef, WKNavigationRef, WKTypeRef, const void* info)
{
    auto* view = viewOf(info);
    view->begun = true;
    view->crashed = false;
    view->loading = true;
    view->asked = false;
    view->becameDownload = false;  // a link's `download` that loaded nothing
    view->wanted[0] = '\0';         // a page loads: whatever was asked for went another way
    view->blocked = view->cookiesBlocked = 0;
    view->kept.clear();
    view->refused = false;
    view->refusedHost[0] = '\0';
    told(view, WEBKIT_STARTED);
}

// **A URL's server, as `host:port`**, into `into` - the port said even
// where the URL leaves it out, 443 for https and 80 for http - so a
// certificate's server and a page's compare as one string. "" for none.
void serverOf(WKURLRef url, char* into, size_t room)
{
    into[0] = '\0';
    if (!url)
        return;
    auto host = adoptWK(WKURLCopyHostName(url));
    auto scheme = adoptWK(WKURLCopyScheme(url));
    auto whole = adoptWK(WKURLCopyString(url));
    char name[256], how[16], text[2048];
    copy(host.get(), name, sizeof name);
    copy(scheme.get(), how, sizeof how);
    copy(whole.get(), text, sizeof text);
    if (!name[0])
        return;
    // The port, if the address says one: after the host, before the path.
    long port = !strcmp(how, "https") ? 443 : 80;
    const char* at = strstr(text, "://");
    if (at) {
        at += 3;
        const char* end = at + strcspn(at, "/?#");
        // After an IPv6 address's bracket, whose own colons are not one.
        const char* from = at;
        for (const char* c = at; c < end; c++)
            if (*c == ']')
                from = c;
        const char* colon = nullptr;
        for (const char* c = from; c < end; c++)
            if (*c == ':')
                colon = c;
        if (colon)
            port = strtol(colon + 1, nullptr, 10);
    }
    snprintf(into, room, "%s:%ld", name, port);
}

/*
 * **A certificate that did not check out** (`docs/padlock.html`). curl
 * refused it, and WebKit's network process asks the page's owner whether
 * to go on: the host this view opens anyway is let through - a credential
 * of no account, which is how the curl port is told to load again without
 * checking (`NetworkDataTaskCurl::restartWithCredential`) - and any other is
 * left to WebKit, which refuses it, the reason kept for the page JetSki
 * shows instead. A challenge of another kind - a password - is WebKit's as
 * it was before the kit answered any.
 */
void challenged(WKPageRef, WKAuthenticationChallengeRef challenge, const void* info)
{
    auto* view = viewOf(info);
    auto space = WKAuthenticationChallengeGetProtectionSpace(challenge);
    auto listener = WKAuthenticationChallengeGetDecisionListener(challenge);

    if (WKProtectionSpaceGetAuthenticationScheme(space) != kWKProtectionSpaceAuthenticationSchemeServerTrustEvaluationRequested) {
        WKAuthenticationDecisionListenerPerformDefaultHandlingKosmos(listener);
        return;
    }

    char name[200], host[256];
    auto named = adoptWK(WKProtectionSpaceCopyHost(space));
    copy(named.get(), name, sizeof name);
    snprintf(host, sizeof host, "%s:%d", name, WKProtectionSpaceGetPort(space));

    if (view->anyway[0] && !strcmp(host, view->anyway)) {
        fprintf(stderr, "webkit: view %d takes %s's certificate as it is\n", view->id, host);
        auto user = adoptWK(WKStringCreateWithUTF8CString("anyway"));
        auto password = adoptWK(WKStringCreateWithUTF8CString(""));
        auto credential = adoptWK(WKCredentialCreate(user.get(), password.get(), kWKCredentialPersistenceNone));
        WKAuthenticationDecisionListenerUseCredential(listener, credential.get());
        return;
    }

    memcpy(view->refusedHost, host, sizeof view->refusedHost);
    view->refusedError = WKProtectionSpaceGetCertificateVerificationError(space);
    auto reason = adoptWK(WKProtectionSpaceCopyCertificateVerificationErrorDescription(space));
    view->refusedReason[0] = '\0';
    if (reason)
        copy(reason.get(), view->refusedReason, sizeof view->refusedReason);
    fprintf(stderr, "webkit: view %d refused %s's certificate: %d, %s\n",
        view->id, host, view->refusedError, view->refusedReason);
    WKAuthenticationDecisionListenerPerformDefaultHandlingKosmos(listener);
}

/*
 * **A link, the moment it is followed** (Diego, 14 November 2026: "right
 * now i click some links and nothing happens"). WebKit says a navigation
 * began only once it is decided and, for another site, a web process has
 * been started for it - on the M700 a second or more after the click, with
 * nothing on screen. Asking is the first thing that happens, so the page is
 * loading from here: for the page itself, not a frame inside it.
 *
 * **A view that does not follow** (`options.follow` 0, Mail's message
 * pane): a link clicked or a form sent is reported - `WEBKIT_ASKED` and
 * `going` - and goes no further, so the view stays on what it was given.
 * What the caller loads itself, and going back or forward, still happen.
 * A view without scripts never follows, whatever it was made with: its
 * page is one it was given, and what it links to is a page of the web.
 *
 * **And its sandboxed frame goes nowhere** (`webkit_html`): the frame
 * holding a given page loads that page, `about:srcdoc`, and nothing else -
 * not a refresh to another address, and not a frame of the message's own,
 * which would be a page from the network inside the message.
 */
void decidePolicy(WKPageRef, WKNavigationActionRef action, WKFramePolicyListenerRef listener, WKTypeRef, const void* info)
{
    auto* view = viewOf(info);
    if (WKNavigationActionShouldPerformDownload(action)) {
        view->becameDownload = true;
        view->wanted[0] = '\0';
        WKFramePolicyListenerDownload(listener);
        return;
    }
    // The address `webkit_download` asked for, where WebKit ignored the
    // link's `download` - another site's picture - and made it a
    // navigation: a download all the same, and only that address.
    if (view->wanted[0]) {
        char going[sizeof view->wanted] = "";
        auto request = adoptWK(WKNavigationActionCopyRequest(action));
        if (auto url = request ? adoptWK(WKURLRequestCopyURL(request.get())) : nullptr)
            urlInto(url.get(), going, sizeof going);
        if (!strcmp(going, view->wanted)) {
            view->wanted[0] = '\0';
            view->becameDownload = true;
            WKFramePolicyListenerDownload(listener);
            return;
        }
    }

    auto frame = adoptWK(WKNavigationActionCopyTargetFrameInfo(action));
    auto type = WKNavigationActionGetNavigationType(action);
    bool followed = type == kWKFrameNavigationTypeLinkClicked || type == kWKFrameNavigationTypeFormSubmitted;
    bool mainFrame = !frame || WKFrameInfoGetIsMainFrame(frame.get());
    bool reported = followed && (!view->options.follow || !view->options.scripts);

    if (view->wrapped && !mainFrame && !reported) {
        auto request = adoptWK(WKNavigationActionCopyRequest(action));
        auto url = request ? adoptWK(WKURLRequestCopyURL(request.get())) : nullptr;
        char address[2048] = "";
        if (url)
            urlInto(url.get(), address, sizeof address);
        if (strncmp(address, "about:", 6)) {
            fprintf(stderr, "webkit: view %d's message frame kept from %.200s\n", view->id, address);
            WKFramePolicyListenerIgnore(listener);
            return;
        }
    }

    // A view that follows nothing asks for nothing either: its own pages
    // are given to it (`webkit_html`), and only a link it reports is news.
    if (!reported && !view->options.follow) {
        WKFramePolicyListenerUse(listener);
        return;
    }

    if (mainFrame || reported) {
        char going[2048] = "";
        auto request = adoptWK(WKNavigationActionCopyRequest(action));
        auto url = request ? adoptWK(WKURLRequestCopyURL(request.get())) : nullptr;
        if (url) {
            auto string = adoptWK(WKURLCopyString(url.get()));
            copy(string.get(), going, sizeof going);
        }
        memcpy(view->going, going, sizeof view->going);
        if (reported) {
            told(view, WEBKIT_ASKED);
            WKFramePolicyListenerIgnore(listener);
            return;
        }
        view->asked = true;
        view->askedAt = WTF::MonotonicTime::now();
        if (mainFrame) {
            view->traceFrom = view->lastReport = view->askedAt;
            view->loads.clear();
            view->loadsDone = view->loadsFailed = 0;
        }
        told(view, WEBKIT_ASKED);
        // A site a person allowed: its page, and everything in it, with the
        // rule lists off.
        if (mainFrame && url) {
            auto host = adoptWK(WKURLCopyHostName(url.get()));
            char name[256];
            copy(host.get(), name, sizeof name);
            if (allowedSite(name)) {
                auto policies = adoptWK(WKWebsitePoliciesCreate());
                WKWebsitePoliciesSetContentBlockersEnabled(policies.get(), false);
                fprintf(stderr, "webkit: view %d loads %s with blocking off\n", view->id, name);
                view->unblocked = true;
                WKFramePolicyListenerUseWithPolicies(listener, policies.get());
                return;
            }
            view->unblocked = false;
        }
    }
    WKFramePolicyListenerUse(listener);
}

// A link to a place on the same page, `#notes`: asked, and never loaded.
void didSameDocument(WKPageRef, WKNavigationRef, WKSameDocumentNavigationType, WKTypeRef, const void* info)
{
    viewOf(info)->asked = false;
}

/*
 * **Downloads** (`docs/webkit.html`, *Downloads*; Diego, 17 November 2026:
 * "where are the downloads?"). A response a page cannot show - a zip, an
 * ISO - or one its server says is an attachment becomes a download rather
 * than a page; so does a link with `download`. WebKit's network process
 * writes the bytes itself, straight into the file named here (the curl
 * port's `NetworkDataTaskCurl`), and the UI process only hears how far it
 * has got - so a download costs this process nothing but a row.
 *
 * Where: `/Home/Downloads`, under the
 * name the server suggested, made safe - no folder in it, nothing
 * unprintable - and made unique against the folder and every download
 * still running, `name (2).ext` as Finder and Tracker do. The curl port
 * hands each chunk on with totals of nought, so the count is the kit's.
 *
 * **In a private window** the network process cannot reach `/Home`, so it
 * writes the file into `/Temporary/JetSki`, under a name of its own, and
 * this process moves it into `/Home/Downloads` when it is finished: a file
 * a person downloads is kept, as in every browser, and the list of them is
 * not. Until then it is in memory, as the rest of a private window is.
 */
struct Download {
    int id = 0;
    int view = 0;                   // the view whose page it came from
    WKRetainPtr<WKDownloadRef> download;
    int state = WEBKIT_DOWNLOADING;
    long long received = 0, expected = -1;
    WTF::MonotonicTime began, ended;
    int error = 0;
    char name[256] { };
    char path[1024] { };
    char address[1024] { };
    char reason[256] { };
    // A private window's (`docs/private.md` P1): its network process,
    // handed no `/Home`, writes into `/Temporary`, and this process - which
    // has `/Home` - moves the file to `path` once it is whole, a slice of
    // each pump at a time (`downloadsMoved`).
    char writing[1024] { };
    FILE* from = nullptr;
    FILE* to = nullptr;
};

Vector<std::unique_ptr<Download>> downloads;
int nextDownload = 1;
const char downloadFolder[] = "/Home/Downloads";
bool downloadsChanged = false;      // begun, finished or failed, since the last pump

Download* downloadOf(const void* clientInfo)
{
    return const_cast<Download*>(static_cast<const Download*>(clientInfo));
}

// Said, and the window woken out of its slice to draw it.
void downloadTold(Download* d, const char* what)
{
    downloadsChanged = true;
    fprintf(stderr, "webkit: download %d %s: %s, %lld bytes\n", d->id, what, d->path[0] ? d->path : d->address, d->received);
    views.stop();
}

// A name the folder can hold: the last part of what was suggested, with
// nothing that would make it a path or a control character; "download"
// when that leaves nothing.
void safeName(const char* suggested, char* into, size_t room)
{
    const char* from = suggested;
    for (const char* c = suggested; *c; c++)
        if (*c == '/' || *c == '\\')
            from = c + 1;
    size_t n = 0;
    for (const char* c = from; *c && n + 1 < room; c++) {
        unsigned char ch = static_cast<unsigned char>(*c);
        into[n++] = ch < 32 || ch == 127 || ch == ':' ? '_' : static_cast<char>(ch);
    }
    into[n] = '\0';
    while (n && (into[n - 1] == ' ' || into[n - 1] == '.'))
        into[--n] = '\0';
    // Nothing left, or only an extension: "download", with it if there was one.
    if (!n || into[0] == '.') {
        char kept[256];
        snprintf(kept, sizeof kept, "%s", n && strcmp(into, "..") ? into : "");
        snprintf(into, room, "download%s", kept);
    }
}

bool pathTaken(const Download* self, const char* path)
{
    for (auto& d : downloads)
        if (d.get() != self && d->state == WEBKIT_DOWNLOADING && !strcmp(d->path, path))
            return true;
    return FileSystem::fileExists(String::fromUTF8(path));
}

// `folder/name`, or `folder/stem (2).ext` and on, the first not taken -
// by a file, or by another download still running.
void uniquePath(const Download* self, const char* name, char* into, size_t room)
{
    snprintf(into, room, "%s/%s", downloadFolder, name);
    if (!pathTaken(self, into))
        return;
    const char* dot = strrchr(name, '.');
    int stem = dot && dot != name ? static_cast<int>(dot - name) : static_cast<int>(strlen(name));
    for (int n = 2; n < 10000; n++) {
        snprintf(into, room, "%s/%.*s (%d)%s", downloadFolder, stem, name, n, name + stem);
        if (!pathTaken(self, into))
            return;
    }
}

// A private window's process (`webkit_private`): set before the first view.
bool privately = false;
const char privateFolder[] = "/Temporary/JetSki";

WKStringRef downloadWhere(WKDownloadRef, WKURLResponseRef response, WKStringRef suggested, const void* info)
{
    auto* d = downloadOf(info);
    char wanted[256];
    copy(suggested, wanted, sizeof wanted);
    if (!wanted[0] && response) {
        auto again = adoptWK(WKURLResponseCopySuggestedFilename(response));
        copy(again.get(), wanted, sizeof wanted);
    }
    safeName(wanted, d->name, sizeof d->name);
    FileSystem::makeAllDirectories(String::fromUTF8(downloadFolder));
    uniquePath(d, d->name, d->path, sizeof d->path);
    const char* slash = strrchr(d->path, '/');
    snprintf(d->name, sizeof d->name, "%s", slash ? slash + 1 : d->path);
    if (response) {
        // WebKit's C API says the length in 32 bits, and nought or all ones
        // when the server did not.
        uint32_t length = WKURLResponseGetExpectedContentLength(response);
        if (length && length != 0xffffffffu)
            d->expected = length;
        if (auto url = adoptWK(WKURLResponseCopyURL(response)))
            urlInto(url.get(), d->address, sizeof d->address);
    }
    downloadTold(d, "into");
    if (privately) {
        FileSystem::makeAllDirectories(String::fromUTF8(privateFolder));
        snprintf(d->writing, sizeof d->writing, "%s/private-%d-%d", privateFolder, static_cast<int>(getpid()), d->id);
        return WKStringCreateWithUTF8CString(d->writing);
    }
    return WKStringCreateWithUTF8CString(d->path);
}

void downloadEnded(Download* d, int state, const char* what)
{
    d->state = state;
    d->ended = WTF::MonotonicTime::now();
    if (d->expected < 0 && state == WEBKIT_DOWNLOADED)
        d->expected = d->received;
    downloadTold(d, what);
}

// A private download's file, its own folder's no more: closed, and the
// copy in `/Temporary` gone.
void downloadUnwritten(Download* d)
{
    if (d->from)
        fclose(d->from);
    if (d->to)
        fclose(d->to);
    d->from = d->to = nullptr;
    if (d->writing[0])
        unlink(d->writing);
    d->writing[0] = '\0';
}

// **A private download moved**, a few megabytes a pump, so a large one
// never holds the window: from `/Temporary` - another server's, so not a
// rename - into `/Home/Downloads`, and finished when the last byte is.
void downloadsMoved()
{
    static constexpr size_t SLICE = 4 << 20;
    static char buffer[256 << 10];
    for (auto& each : downloads) {
        auto* d = each.get();
        if (!d->from)
            continue;
        size_t moved = 0;
        while (moved < SLICE) {
            size_t got = fread(buffer, 1, sizeof buffer, d->from);
            if (!got)
                break;
            if (fwrite(buffer, 1, got, d->to) != got) {
                snprintf(d->reason, sizeof d->reason, "it could not be written into %s", downloadFolder);
                downloadUnwritten(d);
                unlink(d->path);
                downloadEnded(d, WEBKIT_DOWNLOAD_FAILED, "failed");
                break;
            }
            moved += got;
        }
        if (d->from && moved < SLICE) {
            downloadUnwritten(d);
            downloadEnded(d, WEBKIT_DOWNLOADED, "finished");
        }
    }
}

void downloadWrote(WKDownloadRef, long long bytes, long long, long long expected, const void* info)
{
    auto* d = downloadOf(info);
    d->received += bytes;
    if (expected > 0)
        d->expected = expected;
}

void downloadFinished(WKDownloadRef, const void* info)
{
    auto* d = downloadOf(info);
    d->download = nullptr;
    if (d->writing[0]) {
        // Whole in `/Temporary`: moved from the next pump on, and still
        // downloading until it is.
        d->from = fopen(d->writing, "rb");
        d->to = d->from ? fopen(d->path, "wb") : nullptr;
        if (!d->from || !d->to) {
            snprintf(d->reason, sizeof d->reason, "it could not be moved into %s", downloadFolder);
            downloadUnwritten(d);
            downloadEnded(d, WEBKIT_DOWNLOAD_FAILED, "failed");
        }
        return;
    }
    downloadEnded(d, WEBKIT_DOWNLOADED, "finished");
}

void downloadFailed(WKDownloadRef, WKErrorRef error, WKDataRef, const void* info)
{
    auto* d = downloadOf(info);
    if (d->state == WEBKIT_DOWNLOAD_CANCELLED)
        return;
    d->state = WEBKIT_DOWNLOAD_FAILED;
    d->ended = WTF::MonotonicTime::now();
    d->error = error ? WKErrorGetErrorCode(error) : 0;
    if (error) {
        auto words = adoptWK(WKErrorCopyLocalizedDescription(error));
        copy(words.get(), d->reason, sizeof d->reason);
    }
    d->download = nullptr;
    downloadUnwritten(d);
    downloadTold(d, "failed");
}

// WebKit has made a download of a navigation of `view`'s: a row for it,
// and the client that hears how it goes.
void downloadBegan(View* view, WKDownloadRef download)
{
    auto d = std::make_unique<Download>();
    d->id = nextDownload++;
    d->view = view->id;
    d->download = download;
    d->began = WTF::MonotonicTime::now();
    if (auto request = adoptWK(WKDownloadCopyRequest(download))) {
        if (auto url = adoptWK(WKURLRequestCopyURL(request.get())))
            urlInto(url.get(), d->address, sizeof d->address);
    }
    WKDownloadClientV0 client { };
    client.base = { 0, d.get() };
    client.decideDestinationWithResponse = downloadWhere;
    client.didWriteData = downloadWrote;
    client.didFinish = downloadFinished;
    client.didFailWithError = downloadFailed;
    WKDownloadSetClient(download, &client.base);
    downloadTold(d.get(), "began");
    downloads.append(WTF::move(d));
}

void actionBecameDownload(WKPageRef, WKNavigationActionRef, WKDownloadRef download, const void* info)
{
    downloadBegan(viewOf(info), download);
}

void responseBecameDownload(WKPageRef, WKNavigationResponseRef, WKDownloadRef download, const void* info)
{
    downloadBegan(viewOf(info), download);
}

/*
 * **What a response becomes**: a page, unless it is something no page can
 * show - for the page itself, as a browser does; a frame inside one that
 * cannot show its response is left to WebKit, so an advert's odd frame does
 * not fill the folder - or its server says it is an attachment, which is
 * downloaded wherever it is.
 */
void decideResponse(WKPageRef, WKNavigationResponseRef response, WKFramePolicyListenerRef listener, WKTypeRef, const void* info)
{
    auto answer = adoptWK(WKNavigationResponseCopyResponse(response));
    auto frame = adoptWK(WKNavigationResponseCopyFrameInfo(response));
    bool mainFrame = !frame || WKFrameInfoGetIsMainFrame(frame.get());
    bool attachment = answer && WKURLResponseIsAttachment(answer.get());
    if (attachment || (mainFrame && !WKNavigationResponseCanShowMIMEType(response))) {
        // The page's own load ends now, "interrupted by a change of policy",
        // before WebKit hands the download over: marked here, not there.
        if (mainFrame)
            viewOf(info)->becameDownload = true;
        WKFramePolicyListenerDownload(listener);
        return;
    }
    WKFramePolicyListenerUse(listener);
}

// What a rule list kept out of the page: patch 0033's two names.
// One more request kept out for `host`, on the view's list of them.
void keptFor(View* view, const char* host)
{
    for (auto& each : view->kept) {
        if (!strcmp(each.host, host)) {
            each.count++;
            return;
        }
    }
    struct webkit_kept one { };
    snprintf(one.host, sizeof one.host, "%s", host);
    one.count = 1;
    view->kept.append(one);
}

void ruleListActed(WKPageRef, WKURLRef url, WKArrayRef, WKArrayRef notifications, const void* info)
{
    auto* view = viewOf(info);
    for (size_t i = 0; i < WKArrayGetSize(notifications); i++) {
        auto said = static_cast<WKStringRef>(WKArrayGetItemAtIndex(notifications, i));
        if (WKStringIsEqualToUTF8CString(said, "kosmos:blocked")) {
            view->blocked++;
            char host[128] = "";
            if (url) {
                auto name = adoptWK(WKURLCopyHostName(url));
                copy(name.get(), host, sizeof host);
            }
            keptFor(view, host[0] ? host : "an address with no host");
        }
        else if (WKStringIsEqualToUTF8CString(said, "kosmos:cookies"))
            view->cookiesBlocked++;
    }
}

void didCommit(WKPageRef page, WKNavigationRef, WKTypeRef, const void* info)
{
    auto* view = viewOf(info);
    // A page of another host: Open anyway was for the one before.
    if (view->anyway[0]) {
        char host[256];
        auto url = adoptWK(WKPageCopyCommittedURL(page));
        serverOf(url.get(), host, sizeof host);
        if (strcmp(host, view->anyway)) {
            fprintf(stderr, "webkit: view %d left %s, its certificate checked again\n", view->id, view->anyway);
            view->anyway[0] = '\0';
        }
    }
    told(view, WEBKIT_COMMITTED);
}

void traceSummary(View*, const char* how);

/*
 * **A page given, fitted to its view** (`docs/mailweb.md`, *Fitted when
 * wider than the pane*): once it has finished, how much wider than its
 * frame it is - asked of the frame's document from outside, with no script
 * of the page's own - and WebKit's page zoom set so it fits, down to half
 * its size and no further: a newsletter's fixed 600 table in a narrower
 * pane is shown smaller rather than cut off, and past half it would be
 * unreadable, so it is cut instead.
 */
void widthArrived(WKTypeRef result, WKErrorRef, void* context)
{
    auto asked = reinterpret_cast<uint64_t>(context);
    auto* view = views.find(static_cast<int>(asked & 0xffffffff));
    if (!view || !result || WKGetTypeID(result) != WKDoubleGetTypeID())
        return;
    double wider = WKDoubleGetValue(static_cast<WKDoubleRef>(result));
    // Another page has been given since, or the one before it answered.
    if (asked >> 32 != view->given || !wider)
        return;
    view->fitted = true;
    if (!(wider > 1.01))
        return;
    double zoom = std::max(0.5 * zoomFactor, view->zoom / wider);
    if (zoom >= view->zoom)
        return;
    view->zoom = zoom;
    WKPageSetPageZoomFactor(view->page, zoom);
    fprintf(stderr, "webkit: view %d's page %.0f%% of its width, fitted at %.0f%%\n", view->id,
        wider * 100, zoom / zoomFactor * 100);
    told(view, WEBKIT_PICTURE);
}

void askWidth(View* view)
{
    auto script = adoptWK(WKStringCreateWithUTF8CString(makeString(
        "(function () { if (document.documentElement.id != 'given"_s, view->given, "') return 0;"
        " var f = document.querySelector('iframe'); var d = f && f.contentDocument;"
        " var e = d && d.documentElement; if (!e || !e.clientWidth) return 0;"
        " return Math.max(e.scrollWidth, d.body ? d.body.scrollWidth : 0) / e.clientWidth; })()"_s).utf8().data()));
    WKPageEvaluateJavaScriptInMainFrame(view->page, script.get(),
        reinterpret_cast<void*>(static_cast<uint64_t>(view->given) << 32 | static_cast<uint32_t>(view->id)), widthArrived);
}

void didFinish(WKPageRef, WKNavigationRef, WKTypeRef, const void* info)
{
    auto* view = viewOf(info);
    // The page before the one just given, whose own load has not begun.
    if (view->wrapped && !view->begun)
        return;
    traceSummary(view, "finished");
    if (view->wrapped && !view->fitted)
        askWidth(view);
    if (view->blocked || view->cookiesBlocked)
        fprintf(stderr, "webkit: view %d kept out %u requests, cookies of %u\n", view->id, view->blocked, view->cookiesBlocked);
    view->loading = false;
    view->asked = false;
    told(view, WEBKIT_FINISHED);
}

void didFail(WKPageRef, WKNavigationRef, WKErrorRef error, WKTypeRef, const void* info)
{
    auto* view = viewOf(info);
    // A navigation that became a download ends here, WebKit's "interrupted
    // by a change of policy": the page stays as it was, and nothing failed.
    if (view->becameDownload) {
        view->becameDownload = false;
        view->loading = false;
        view->asked = false;
        view->going[0] = '\0';
        told(view, WEBKIT_FINISHED);
        return;
    }
    traceSummary(view, "failed");
    view->error = error ? WKErrorGetErrorCode(error) : 0;
    // The page itself refused for its certificate - not a picture of
    // another host's in it, which only goes missing.
    if (view->refusedHost[0] && error) {
        char host[256];
        auto url = adoptWK(WKErrorCopyFailingURL(error));
        serverOf(url.get(), host, sizeof host);
        if (!strcmp(host, view->refusedHost)) {
            view->refused = true;
            auto string = url ? adoptWK(WKURLCopyString(url.get())) : nullptr;
            view->refusedAddress[0] = '\0';
            if (string)
                copy(string.get(), view->refusedAddress, sizeof view->refusedAddress);
        }
    }
    view->loading = false;
    view->asked = false;
    told(view, WEBKIT_FAILED);
}

void didCrash(WKPageRef page, const void* info)
{
    auto* view = viewOf(info);
    view->loading = false;
    view->crashed = true;
    view->crashedPid = view->pid;
    view->crashedAddress[0] = '\0';
    if (view->asked)
        memcpy(view->crashedAddress, view->going, sizeof view->crashedAddress);
    else if (auto url = adoptWK(WKPageCopyActiveURL(page))) {
        auto string = adoptWK(WKURLCopyString(url.get()));
        copy(string.get(), view->crashedAddress, sizeof view->crashedAddress);
    }
    fprintf(stderr, "webkit: view %d's page process %ld ended, at %s\n",
        view->id, view->crashedPid, view->crashedAddress);
    told(view, WEBKIT_CRASHED);
}

/*
 * **A frame's time, traced** (`webkit.md` *Fast*, step 1a; `testing.md`
 * 18.853): with `webkit_trace` on, how long a turn of the wheel took to
 * come back as a picture - the web process's painting, the hop and the UI
 * process taking it in, together - and how long the page took to draw into
 * the window, said as one line when a second passes with no frame.
 */
void frameSeen(View* view, WTF::MonotonicTime now)
{
    if (!view->pictures && !view->drawn.count)
        view->firstFrame = now;
    view->lastFrame = now;
}

void framesSaid(View* view, WTF::MonotonicTime now)
{
    if ((!view->pictures && !view->drawn.count) || now - view->lastFrame < 1_s)
        return;
    auto average = [](const View::Times& t) { return t.count ? t.sum / t.count : 0.0; };
    double takenAverage, takenMost, ringAverage, ringMost, scrolledAverage, scrolledMost;
    unsigned taken = WKKosmosTakeIncorporated(&takenAverage, &takenMost, &ringAverage, &ringMost, &scrolledAverage, &scrolledMost);
    fprintf(stderr, "webkit: frames view %d, %u pictures in %.0f ms: wheel to picture %.1f ms, most %.1f (%u); "
        "wheel to a slice %.1f, most %.1f (%u, %u passes without); "
        "read off the ring to taken %.1f, most %.1f; "
        "taken in %.1f ms, most %.1f (%u), a scrolled one %.1f, most %.1f; drawn into the window %.1f ms, most %.1f (%u)\n",
        view->id, view->pictures, (view->lastFrame - view->firstFrame).milliseconds(),
        average(view->toPicture), view->toPicture.most, view->toPicture.count,
        average(view->toSlice), view->toSlice.most, view->toSlice.count, view->unsliced,
        ringAverage, ringMost,
        takenAverage, takenMost, taken, scrolledAverage, scrolledMost,
        average(view->drawn), view->drawn.most, view->drawn.count);
    view->toPicture = { };
    view->toSlice = { };
    view->unsliced = 0;
    view->drawn = { };
    view->pictures = 0;
}

void needsDisplay(WKViewRef, WKRect rect, const void* info)
{
    auto* view = viewOf(info);
    if (view && rect.size.width > 0 && rect.size.height > 0) {
        int x0 = static_cast<int>(rect.origin.x), y0 = static_cast<int>(rect.origin.y);
        int x1 = x0 + static_cast<int>(rect.size.width), y1 = y0 + static_cast<int>(rect.size.height);
        if (view->damageX1 <= view->damageX0) {
            view->damageX0 = x0, view->damageY0 = y0, view->damageX1 = x1, view->damageY1 = y1;
        } else {
            view->damageX0 = std::min(view->damageX0, x0), view->damageY0 = std::min(view->damageY0, y0);
            view->damageX1 = std::max(view->damageX1, x1), view->damageY1 = std::max(view->damageY1, y1);
        }
    }
    if (tracing && view) {
        auto now = WTF::MonotonicTime::now();
        frameSeen(view, now);
        view->pictures++;
        if (view->wheelWaiting) {
            view->toPicture.add((now - view->wheelAt).milliseconds());
            view->wheelWaiting = false;
        }
    }
    told(view, WEBKIT_PICTURE);
}

// The inspector's view has a picture: its view's, said as the inspector's.
void inspectorNeedsDisplay(WKViewRef, WKRect, const void* info)
{
    told(viewOf(info), WEBKIT_INSPECTOR);
}

/*
 * **The inspector's view, from WebKit** (`WebInspectorUIProxyKosmos.cpp`):
 * the view whose page it inspects keeps it, sized as every inspector is;
 * a null view is the inspector gone.
 */
void inspectorView(WKPageRef inspected, WKViewRef inspector, void*)
{
    for (auto& view : views.all) {
        if (view->page != inspected)
            continue;
        if (view->inspector == inspector)
            return;
        if (view->inspector)
            WKRelease(view->inspector);
        view->inspector = inspector ? static_cast<WKViewRef>(const_cast<void*>(WKRetain(inspector))) : nullptr;
        if (inspector) {
            if (views.inspectorWidth && views.inspectorHeight)
                WKViewSetSize(inspector, WKSizeMake(views.inspectorWidth, views.inspectorHeight));
            WKViewClientV0 client { };
            client.base = { 0, view.get() };
            client.setViewNeedsDisplay = inspectorNeedsDisplay;
            WKViewSetViewClient(inspector, &client.base);
            WKViewSetVisible(inspector, view->shown);
            WKViewSetActive(inspector, view->shown);
        } else
            view->toInspector = false;
        fprintf(stderr, "webkit: view %d's inspector %s\n", view->id, inspector ? "docked" : "closed");
        told(view.get(), WEBKIT_INSPECTOR);
        return;
    }
}

/*
 * **Preferences, two of them** (`webkit.h`, a view's options): every view
 * that runs scripts is given one object, so turning the developer features
 * on or off is one call for all of them (`docs/webkit.html`: Settings,
 * *Show developer features*); every view that does not, the other, with
 * JavaScript off and never the developer features - a message is not
 * something to debug.
 */
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
WKPreferencesRef preferences(bool scripts)
{
    static WKPreferencesRef scripted = WKPreferencesCreate();
    // **A view without scripts** (`docs/mailweb.md` W3): its page's scripts
    // are stopped by the sandboxed frame its page is put in, which WebKit
    // holds to for every script, handler and `javascript:` address in it
    // and in any frame inside it. JavaScript itself stays on, for the
    // kit's own questions of the page: the words selected, and how wide it
    // is (`askSelection`, `askWidth`) - asked from outside, in a frame that
    // has no script of its own. Nothing is fetched ahead of a person: no
    // DNS looked up for a link, no ping when one is pressed.
    static WKPreferencesRef plain = [] {
        auto made = WKPreferencesCreate();
        WKPreferencesSetJavaScriptCanOpenWindowsAutomatically(made, false);
        WKPreferencesSetDNSPrefetchingEnabled(made, false);
        WKPreferencesSetHyperlinkAuditingEnabled(made, false);
        return made;
    }();
    return scripts ? scripted : plain;
}
#pragma clang diagnostic pop

/*
 * **The window views are in** (`webkit_frame`): what `window.outerWidth`,
 * `screenX` and the rest answer. Without it they are all nought, which no
 * browser a person uses says and which a site's robot check reads as a
 * browser with no window at all - the mark of one driven by a program.
 */
WKRect windowFrame;


WKRect getWindowFrame(WKPageRef, const void*)
{
    return windowFrame;
}

/*
 * **The page's store in a region** (`webkit.md` *Fast* 1c): WebKit's UI
 * process asks for its backing store's two buffers and is given a region of
 * Nebula's, mapped here, so that the window manager can be handed it and
 * show the page from it - never copied into the window. Dropped, it is
 * unmapped and its capability let go; a window manager that holds one of
 * its own goes on showing the last picture until it is told another.
 */
static bool makeStore(unsigned long bytes, void** at, long* region)
{
    unsigned long pages = (bytes + 4095) / 4096;
    long cap = kosmos_mem_create(pages);
    if (cap < 0)
        return false;
    long mapped = kosmos_mem_map(cap);
    if (mapped < 0) {
        kosmos_cap_drop(cap);
        return false;
    }
    *at = reinterpret_cast<void*>(mapped);
    *region = cap;
    return true;
}

static void releaseStore(void* at, unsigned long bytes, long region)
{
    kosmos_share_unmap(reinterpret_cast<unsigned long>(at), (bytes + 4095) / 4096);
    kosmos_cap_drop(region);
}

WKContextRef context()
{
    static WKContextRef shared = [] {
        WKKosmosSetStoreMemory(makeStore, releaseStore);
        auto configuration = adoptWK(WKContextConfigurationCreate());
        return WKContextCreateWithConfiguration(configuration.get());
    }();
    return shared;
}

/*
 * **Privacy and Ad Blocking's rule lists** (`docs/adblock.md`, B1 and B2).
 * Every `.json` - or `.json.gz`, as the image carries EasyList and the
 * others, 1.6 MB where the JSON is 25 - in `/Kosmos/Filters` and in
 * `/Home/Settings/Filters`, the person's, is a WebKit content rule list.
 * Each is compiled into `/Home/Settings/Filters/Rules` on a WebKit work
 * queue, and added to the one content controller every view shares, so a
 * list applies to every page at once. A load asked for while any list is
 * still compiling is held, and made when the last one is ready: a page
 * that loaded before its lists would be the one page nothing was kept out
 * of.
 *
 * **Compiled once, not at every start.** A list's identifier carries a
 * hash of its file's bytes as they are kept - the gzip, 1.6 MB for all
 * three - so a list whose file has not changed is found already compiled
 * and used as it is, and nothing is inflated (Diego, 16 November:
 * "Unzipping on every launch should be expensive"). Only a list that is
 * new or has changed is inflated, compiled under its new name, and its old
 * compiled file removed.
 */
struct Rules {
    bool started = false;
    unsigned compiling = 0;
    WTF::MonotonicTime from;
};
Rules rules;

WKUserContentControllerRef contentController()
{
    static WKUserContentControllerRef shared = WKUserContentControllerCreate();
    return shared;
}

/*
 * **Every list the views share, and the one that holds the network**
 * (`webkit_remote`): the lists as each arrives, so a view with a controller
 * of its own is given them too, then and later; and the list that blocks
 * every load of the network, compiled with the rest and given only to the
 * views holding.
 */
struct SharedFilter {
    String name;                                // `easylist`
    String identifier;
    WKRetainPtr<WKUserContentFilterRef> filter;
};
Vector<SharedFilter> sharedFilters;

// Each list wanted now, by its name, and the identifier of its bytes. One
// that finishes compiling after it was turned off is not used.
HashMap<String, String> wantedLists;

// The lists turned off, by name; `*` is every one (`webkit_rule_lists`).
HashSet<String> listsOff;
WKRetainPtr<WKUserContentFilterRef> holdFilter;

const char holdRules[] = "["
    R"({"trigger":{"url-filter":"^https?:"},"action":{"type":"block"}},)"
    R"({"trigger":{"url-filter":"^wss?:"},"action":{"type":"block"}},)"
    R"({"trigger":{"url-filter":"^ftp:"},"action":{"type":"block"}})"
    "]";

// A view's own controller filled as it should be now: every shared list,
// and the hold while it holds.
void fillController(View* view)
{
    if (!view->controller)
        return;
    WKUserContentControllerRemoveAllUserContentFilters(view->controller);
    for (auto& shared : sharedFilters)
        WKUserContentControllerAddUserContentFilter(view->controller, shared.filter.get());
    if (view->holding && holdFilter)
        WKUserContentControllerAddUserContentFilter(view->controller, holdFilter.get());
}

// Every controller given the lists in use again.
void fillControllers()
{
    WKUserContentControllerRemoveAllUserContentFilters(contentController());
    for (auto& shared : sharedFilters)
        WKUserContentControllerAddUserContentFilter(contentController(), shared.filter.get());
    for (auto& each : views.all)
        fillController(each.get());
}

WKUserContentExtensionStoreRef ruleStore();
WKWebsiteDataStoreRef dataStore();

void releaseHeld();

// A list's file, as text: inflated when it is gzipped.
std::optional<Vector<uint8_t>> readList(const String& path)
{
    auto bytes = FileSystem::readEntireFile(path);
    if (!bytes || !path.endsWith(".gz"_s))
        return bytes;

    Vector<uint8_t> text;
    z_stream z { };
    if (inflateInit2(&z, 16 + MAX_WBITS) != Z_OK)
        return std::nullopt;
    z.next_in = const_cast<Bytef*>(bytes->span().data());
    z.avail_in = bytes->size();
    int status = Z_OK;
    while (status == Z_OK) {
        size_t at = text.size();
        text.grow(at + 1024 * 1024);
        z.next_out = text.mutableSpan().data() + at;
        z.avail_out = 1024 * 1024;
        status = inflate(&z, Z_NO_FLUSH);
        text.shrink(text.size() - z.avail_out);
    }
    inflateEnd(&z);
    if (status != Z_STREAM_END)
        return std::nullopt;
    return text;
}

// FNV-1a: a name for a list's bytes, so its compiled file is found again.
uint64_t hashOf(std::span<const uint8_t> bytes)
{
    uint64_t h = 0xcbf29ce484222325ull;
    for (auto b : bytes) {
        h ^= b;
        h *= 0x100000001b3ull;
    }
    return h;
}

struct Pending {
    char identifier[256];
    char base[200];
    String name;
    String path;
    bool held = false;                          // loads wait for it
};

// The person's exceptions to every list, as rules. WebKit applies each list
// alone, so they are put at the end of each one.
const char exceptionsFile[] = "/Home/Settings/Filters/exceptions";

void appendExceptions(Vector<uint8_t>& text)
{
    auto more = FileSystem::readEntireFile(String::fromLatin1(exceptionsFile));
    if (!more)
        return;
    size_t first = 0, last = more->size(), end = text.size();
    while (first < last && more->at(first) != '{')
        first++;
    while (last > first && more->at(last - 1) != '}')
        last--;
    while (end && text[end - 1] != ']')
        end--;
    if (first == last || !end)
        return;
    text.shrink(end - 1);
    text.append(',');
    text.append(more->span().subspan(first, last - first));
    text.append(']');
}

void ruleListLookedUp(WKUserContentFilterRef, WKUserContentExtensionStoreResult, void*);

// Lists waiting to be found or compiled, one at a time: a large one takes
// a hundred megabytes while it compiles.
Deque<Pending*> listQueue;
bool listBusy = false;

void nextList()
{
    if (listBusy || listQueue.isEmpty())
        return;
    listBusy = true;
    auto* pending = listQueue.takeFirst();
    auto id = adoptWK(WKStringCreateWithUTF8CString(pending->identifier));
    WKUserContentExtensionStoreLookup(ruleStore(), id.get(), pending, ruleListLookedUp);
}

void ruleListAdded(WKUserContentFilterRef filter, WKUserContentExtensionStoreResult result, void* context, bool compiled)
{
    auto* pending = static_cast<Pending*>(context);
    auto identifier = String::fromUTF8(pending->identifier);
    if (wantedLists.get(pending->name) != identifier)
        fprintf(stderr, "webkit: rules %s not wanted any more\n", pending->base);
    else if (result == kWKUserContentExtensionStoreSuccess && filter) {
        sharedFilters.removeAllMatching([&](auto& shared) { return shared.name == pending->name; });
        sharedFilters.append({ pending->name, identifier, filter });
        fillControllers();
        auto bytes = FileSystem::fileSize(makeString("/Home/Settings/Filters/Rules/ContentRuleList-"_s,
            identifier));
        fprintf(stderr, "webkit: rules %s %s in %.0f ms, %llu KB\n", pending->base,
            compiled ? "ready" : "found compiled", (WTF::MonotonicTime::now() - rules.from).milliseconds(),
            static_cast<unsigned long long>(bytes.value_or(0) / 1024));
    } else
        fprintf(stderr, "webkit: rules %s refused (%u)\n", pending->base, result);
    bool held = pending->held;
    delete pending;
    listBusy = false;
    if (held && rules.compiling && !--rules.compiling)
        releaseHeld();
    nextList();
}

void ruleListCompiled(WKUserContentFilterRef filter, WKUserContentExtensionStoreResult result, void* context)
{
    ruleListAdded(filter, result, context, true);
}

void ruleListRemoved(WKUserContentFilterRef, WKUserContentExtensionStoreResult, void* context)
{
    free(context);
}

// Not compiled under this name yet: compiled now, and the same list's
// files of other bytes removed from the store.
void ruleListLookedUp(WKUserContentFilterRef filter, WKUserContentExtensionStoreResult result, void* context)
{
    auto* pending = static_cast<Pending*>(context);
    if (result == kWKUserContentExtensionStoreSuccess && filter) {
        ruleListAdded(filter, result, context, false);
        return;
    }

    if (wantedLists.get(pending->name) != String::fromUTF8(pending->identifier)) {
        ruleListAdded(nullptr, kWKUserContentExtensionStoreLookupFailed, context, false);
        return;
    }

    // New, or changed: only now is it read as text.
    auto text = readList(pending->path);
    if (!text) {
        fprintf(stderr, "webkit: rules %s could not be read\n", pending->base);
        ruleListAdded(nullptr, kWKUserContentExtensionStoreCompileFailed, context, true);
        return;
    }
    appendExceptions(*text);
    text->append(0);
    auto json = adoptWK(WKStringCreateWithUTF8CString(reinterpret_cast<const char*>(text->span().data())));
    text = std::nullopt;

    String stem = makeString("ContentRuleList-"_s, String::fromUTF8(pending->base), '-');
    for (auto& name : FileSystem::listDirectory("/Home/Settings/Filters/Rules"_s)) {
        // The same list's, of other bytes: its stem and a hash, nothing
        // more - `kosmos-easylist-` is not `kosmos-easylist-cookie-`.
        if (!name.startsWith(stem) || name.length() != stem.length() + 16
            || !name.substring(stem.length()).containsOnly<isASCIIHexDigit>())
            continue;
        auto old = name.substring(strlen("ContentRuleList-"));
        auto id = adoptWK(WKStringCreateWithUTF8CString(old.utf8().data()));
        WKUserContentExtensionStoreRemove(ruleStore(), id.get(), strdup(old.utf8().data()), ruleListRemoved);
    }

    auto id = adoptWK(WKStringCreateWithUTF8CString(pending->identifier));
    WKUserContentExtensionStoreCompile(ruleStore(), id.get(), json.get(), pending, ruleListCompiled);
}

WKUserContentExtensionStoreRef ruleStore()
{
    static WKUserContentExtensionStoreRef store = [] {
        FileSystem::makeAllDirectories("/Home/Settings/Filters/Rules"_s);
        auto path = adoptWK(WKStringCreateWithUTF8CString("/Home/Settings/Filters/Rules"));
        return WKUserContentExtensionStoreCreate(path.get());
    }();
    return store;
}

/*
 * **Third parties' cookies refused** (`docs/adblock.md` B3, `docs/private.md`
 * P3), in every window: curl's policy `ExclusivelyFromMainDocumentDomain`,
 * under which a cookie is set and sent only for the page's own site, and a
 * tracker's cookie kept before is never sent again. A site a person allowed
 * is a line of `/Home/Settings/Filters/cookies-allowed`, which the network
 * process reads again each time the policy is set (WebKit patch 0047). The
 * first load waits for the policy as it waits for the lists, or a page
 * could set a tracker's cookie before it arrived.
 */
const char cookiesAllowedFile[] = "/Home/Settings/Filters/cookies-allowed";

void cookiePolicySet(void*)
{
    fprintf(stderr, "webkit: third parties' cookies %s\n", thirdPartiesAllowed ? "allowed" : "refused");
    if (rules.compiling && !--rules.compiling)
        releaseHeld();
}

void setCookiePolicy(bool holding)
{
    if (holding)
        rules.compiling++;
    WKHTTPCookieStoreSetHTTPCookieAcceptPolicy(WKWebsiteDataStoreGetHTTPCookieStore(dataStore()),
        thirdPartiesAllowed ? kWKHTTPCookieAcceptPolicyAlways : kWKHTTPCookieAcceptPolicyExclusivelyFromMainDocumentDomain,
        nullptr,
        holding ? cookiePolicySet : nullptr);
}

// The hold, compiled: given to every view holding, and the loads waiting
// for the lists let go when it was the last.
void holdCompiled(WKUserContentFilterRef filter, WKUserContentExtensionStoreResult result, void*)
{
    if (result == kWKUserContentExtensionStoreSuccess && filter) {
        holdFilter = filter;
        for (auto& each : views.all)
            fillController(each.get());
        fprintf(stderr, "webkit: the network hold ready in %.0f ms\n",
            (WTF::MonotonicTime::now() - rules.from).milliseconds());
    } else
        fprintf(stderr, "webkit: the network hold refused (%u)\n", result);
    if (rules.compiling && !--rules.compiling)
        releaseHeld();
}

/*
 * The lists as their files and `listsOff` have them now: each wanted one
 * found or compiled, and the rest taken away. A list in /Home stands in
 * place of the image's of the same name. Loads wait for them at the start,
 * and never for a list changed later.
 */
void readLists(bool starting)
{
    struct Found { String path; const char* tag; };
    HashMap<String, Found> found;
    for (auto folder : { Found { "/Kosmos/Filters"_s, "kosmos-" }, Found { "/Home/Settings/Filters"_s, "home-" } }) {
        for (auto& file : FileSystem::listDirectory(folder.path)) {
            size_t suffix = file.endsWith(".json"_s) ? 5 : file.endsWith(".json.gz"_s) ? 8 : 0;
            auto name = file.left(file.length() - suffix);
            if (suffix && !listsOff.contains("*"_s) && !listsOff.contains(name))
                found.set(name, Found { FileSystem::pathByAppendingComponent(folder.path, file), folder.tag });
        }
    }

    auto exceptions = FileSystem::readEntireFile(String::fromLatin1(exceptionsFile));
    uint64_t more = exceptions && exceptions->size() ? hashOf(exceptions->span()) : 0;
    Vector<Pending*> missing;
    wantedLists.clear();

    for (auto& [name, file] : found) {
        auto bytes = FileSystem::readEntireFile(file.path);
        if (!bytes)
            continue;
        auto* pending = new Pending;
        pending->path = file.path;
        pending->name = name;
        snprintf(pending->base, sizeof pending->base, "%s%s", file.tag, name.utf8().data());
        snprintf(pending->identifier, sizeof pending->identifier, "%s-%016llx", pending->base,
            static_cast<unsigned long long>(hashOf(bytes->span()) ^ more));
        auto identifier = String::fromUTF8(pending->identifier);
        wantedLists.set(name, identifier);
        if (sharedFilters.containsIf([&](auto& shared) { return shared.identifier == identifier; }))
            delete pending;
        else
            missing.append(pending);
    }

    if (sharedFilters.removeAllMatching([](auto& shared) { return !wantedLists.contains(shared.name); }))
        fillControllers();

    for (auto* pending : missing) {
        pending->held = starting;
        rules.compiling += starting;
        listQueue.append(pending);
    }
    nextList();
}

void startRules()
{
    if (rules.started)
        return;
    rules.started = true;
    rules.from = WTF::MonotonicTime::now();
    setCookiePolicy(true);

    // Before anything is loaded: a view holding must never load before its
    // hold is in place, so it waits as every load waits for the lists.
    rules.compiling++;
    {
        auto id = adoptWK(WKStringCreateWithUTF8CString("kosmos-hold-network-1"));
        auto json = adoptWK(WKStringCreateWithUTF8CString(holdRules));
        WKUserContentExtensionStoreCompile(ruleStore(), id.get(), json.get(), nullptr, holdCompiled);
    }

    readLists(true);
}

/*
 * **Where cookies are kept**: a file of curl's `CookieJarDB`, on SQLite, in
 * `/Home/Settings/JetSki` beside the cache - which only the network
 * process reaches (`WebsiteDataStoreKosmos.cpp`). WebKit names a cookie
 * file for a data store only on Cocoa; everywhere else the network process
 * falls back to `cookie.jar.db` in no folder at all, which on Kosmos is
 * nowhere, so no cookie was ever kept - not even for the page that set it,
 * and Google's script, setting one and reloading, came back a stranger.
 */
WKWebsiteDataStoreRef dataStore()
{
    static WKWebsiteDataStoreRef shared = [] {
        // **A private window's** (`docs/private.md` P1): WebKit's own
        // ephemeral store - cookies in a SQLite of `:memory:`
        // (`NetworkStorageSessionCurl.cpp`), no disk cache, a site's
        // storage in memory - all of it gone with the process.
        if (privately)
            return WKWebsiteDataStoreCreateNonPersistentDataStore();
        auto configuration = adoptWK(WKWebsiteDataStoreConfigurationCreate());
        auto path = adoptWK(WKStringCreateWithUTF8CString("/Home/Settings/JetSki/cookies.db"));
        WKWebsiteDataStoreConfigurationSetCookieStorageFile(configuration.get(), path.get());
        return WKWebsiteDataStoreCreateWithConfiguration(configuration.get());
    }();
    return shared;
}

void copy(WKStringRef string, char* into, size_t room)
{
    into[0] = '\0';
    if (string) {
        WKStringGetUTF8CStringNonStrict(string, into, room);
        into[room - 1] = '\0';
    }
}

double since(const View* view, WTF::MonotonicTime when)
{
    return (when - view->traceFrom).milliseconds();
}

void urlInto(WKURLRef url, char* into, size_t room)
{
    auto string = url ? adoptWK(WKURLCopyString(url)) : nullptr;
    copy(string.get(), into, room);
}

// The oldest request for this address not yet ended.
Load* loadOf(View* view, WKURLRef url)
{
    char at[sizeof(Load::url)];
    urlInto(url, at, sizeof at);
    for (auto& load : view->loads) {
        if (!strcmp(load.url, at))
            return &load;
    }
    return nullptr;
}

void loadSent(const void* info, WKPageRef, WKURLRequestRef request)
{
    if (!tracing)
        return;
    auto* view = viewOf(info);
    Load load;
    auto url = adoptWK(WKURLRequestCopyURL(request));
    urlInto(url.get(), load.url, sizeof load.url);
    load.sent = WTF::MonotonicTime::now();
    view->loads.append(load);
}

void loadAnswered(const void* info, WKPageRef, WKURLRef url, WKURLResponseRef response)
{
    if (!tracing)
        return;
    if (auto* load = loadOf(viewOf(info), url)) {
        load->answered = WTF::MonotonicTime::now();
        load->answeredYet = true;
        load->status = response ? WKURLResponseHTTPStatusCode(response) : 0;
    }
}

void loadEnded(const void* info, WKPageRef, WKURLRef url, WKURLResponseRef response, WKErrorRef error)
{
    if (!tracing)
        return;
    auto* view = viewOf(info);
    auto* load = loadOf(view, url);
    if (!load)
        return;
    auto now = WTF::MonotonicTime::now();
    int status = load->status ? load->status : (response ? WKURLResponseHTTPStatusCode(response) : 0);
    double first = load->answeredYet ? (load->answered - load->sent).milliseconds() : -1;
    fprintf(stderr, "webkit: load view %d at %6.0f ms, first byte %6.0f, took %6.0f, %3d%s%d %s\n",
           view->id, since(view, load->sent), first, (now - load->sent).milliseconds(), status,
           error ? " error " : "", error ? WKErrorGetErrorCode(error) : 0, load->url);
    if (error)
        view->loadsFailed++;
    else
        view->loadsDone++;
    view->loads.removeFirstMatching([&](const Load& each) { return &each == load; });
}

// What has not ended, oldest first, at most a dozen of them.
void tracePending(View* view, WTF::MonotonicTime now)
{
    unsigned shown = 0;
    for (auto& load : view->loads) {
        if (shown++ == 12)
            break;
        fprintf(stderr, "webkit:   waiting %6.0f ms, %s %s\n", (now - load.sent).milliseconds(),
               load.answeredYet ? "answered" : "no answer", load.url);
    }
}

/*
 * **Where a page's time went, by the page's own clock**: the Navigation,
 * Resource and Paint Timing that WebKit keeps for every page - a request's
 * name lookup, connection, TLS, wait for its first byte and download; the
 * page's own, its DOM ready and its load; its first paint - asked of the
 * page as a script and said in the log, a line a part. Times are ms from
 * the navigation's start. A request from another site that does not allow
 * it (`Timing-Allow-Origin`) has its total and nothing finer: "hidden".
 */
const char* TIMING_SCRIPT = R"JS((function () {
  function ms(x) { return Math.round(x || 0); }
  function d(a, b) { return a > 0 && b > a ? b - a : 0; }      // a phase, never negative
  function phases(e) {
    return "dns " + ms(d(e.domainLookupStart, e.domainLookupEnd))
      + " connect " + ms(d(e.connectStart, e.connectEnd))
      + " tls " + ms(d(e.secureConnectionStart, e.connectEnd))
      + " wait " + ms(d(e.requestStart, e.responseStart))
      + " download " + ms(d(e.responseStart, e.responseEnd));
  }
  var out = [];
  var n = performance.getEntriesByType("navigation")[0];
  if (n) {
    out.push("page " + phases(n) + ", first byte at " + ms(n.responseStart)
      + ", dom ready at " + ms(n.domContentLoadedEventEnd) + ", loaded at " + ms(n.loadEventEnd)
      + ", " + ms(n.transferSize / 1024) + " KB, " + (n.nextHopProtocol || "?"));
  }
  var paints = performance.getEntriesByType("paint").map(function (e) { return e.name + " at " + ms(e.startTime); });
  out.push("paint " + (paints.join(", ") || "none yet"));
  var r = performance.getEntriesByType("resource");
  var sum = { dns: 0, connect: 0, tls: 0, wait: 0, download: 0 }, kinds = {}, bytes = 0, hidden = 0, fresh = 0, last = 0;
  r.forEach(function (e) {
    kinds[e.initiatorType] = (kinds[e.initiatorType] || 0) + 1;
    bytes += e.transferSize || 0;
    last = Math.max(last, e.responseEnd);
    if (!e.requestStart) { hidden++; return; }
    sum.dns += d(e.domainLookupStart, e.domainLookupEnd);
    if (e.connectEnd > e.connectStart) fresh++;
    sum.connect += d(e.connectStart, e.connectEnd);
    sum.tls += d(e.secureConnectionStart, e.connectEnd);
    sum.wait += d(e.requestStart, e.responseStart);
    sum.download += d(e.responseStart, e.responseEnd);
  });
  out.push("requests " + r.length + ", " + ms(bytes / 1024) + " KB, last ended at " + ms(last)
    + ", " + fresh + " on new connections, " + hidden + " hidden; "
    + Object.keys(kinds).map(function (k) { return k + " " + kinds[k]; }).join(" "));
  out.push("summed dns " + ms(sum.dns) + " connect " + ms(sum.connect) + " tls " + ms(sum.tls)
    + " wait " + ms(sum.wait) + " download " + ms(sum.download));
  r.slice().sort(function (a, b) { return b.duration - a.duration; }).slice(0, 8).forEach(function (e) {
    out.push("slow " + ms(e.duration) + " from " + ms(e.startTime) + ", "
      + (e.requestStart ? phases(e) : "hidden") + ", " + e.name.slice(0, 110));
  });
  return out.join("\n");
})())JS";

void timingsSaid(WKTypeRef result, WKErrorRef, void* context)
{
    int id = static_cast<int>(reinterpret_cast<intptr_t>(context));
    if (!result || WKGetTypeID(result) != WKStringGetTypeID())
        return;
    static char text[16384];
    copy(static_cast<WKStringRef>(result), text, sizeof text);
    for (char* line = strtok(text, "\n"); line; line = strtok(nullptr, "\n"))
        fprintf(stderr, "webkit: timing view %d: %s\n", id, line);
}

void askTimings(View* view)
{
    if (!view->options.scripts)
        return;                     // a page that runs nothing is not asked
    static WKStringRef script = WKStringCreateWithUTF8CString(TIMING_SCRIPT);
    WKPageEvaluateJavaScriptInMainFrame(view->page, script,
        reinterpret_cast<void*>(static_cast<intptr_t>(view->id)), timingsSaid);
}

void traceSummary(View* view, const char* how)
{
    if (!tracing)
        return;
    askTimings(view);
    auto now = WTF::MonotonicTime::now();
    fprintf(stderr, "webkit: load view %d %s at %.0f ms: %u requests ended, %u failed, %u still open\n",
           view->id, how, since(view, now), view->loadsDone, view->loadsFailed, static_cast<unsigned>(view->loads.size()));
    tracePending(view, now);
}

WKPageRef createNewPage(WKPageRef, WKPageConfigurationRef, WKNavigationActionRef, WKWindowFeaturesRef, const void*);
void closePage(WKPageRef, const void*);

// `window.print()`: the caller shows its Print sheet.
void printAsked(WKPageRef, WKFrameRef, const void* info)
{
    told(viewOf(info), WEBKIT_PRINT_ASKED);
}

// WebKit says what is under the pointer on every move; the view is told
// only when it changed, so the status line's address costs nothing between.
void movedOver(WKPageRef, WKHitTestResultRef hit, WKEventModifiers, WKTypeRef, const void* info)
{
    auto* view = viewOf(info);
    char link[2048] = "", label[256] = "", image[2048] = "";
    if (auto url = adoptWK(WKHitTestResultCopyAbsoluteLinkURL(hit)))
        urlInto(url.get(), link, sizeof link);
    if (auto words = adoptWK(WKHitTestResultCopyLinkLabel(hit)))
        copy(words.get(), label, sizeof label);
    if (auto url = adoptWK(WKHitTestResultCopyAbsoluteImageURL(hit)))
        urlInto(url.get(), image, sizeof image);
    bool editable = WKHitTestResultIsContentEditable(hit);
    if (!strcmp(link, view->underLink) && !strcmp(image, view->underImage) && editable == view->underEditable)
        return;
    memcpy(view->underLink, link, sizeof link);
    memcpy(view->underLabel, label, sizeof label);
    memcpy(view->underImage, image, sizeof image);
    view->underEditable = editable;
    if (view->shown)
        told(view, WEBKIT_HOVER);
}

// The words selected, asked of the page: the answer comes on WebKit's run
// loop, to the view by its id, which may have closed meanwhile.
void selectionArrived(WKTypeRef result, WKErrorRef, void* context)
{
    auto* view = views.find(static_cast<int>(reinterpret_cast<intptr_t>(context)));
    if (!view)
        return;
    view->selected[0] = '\0';
    if (result && WKGetTypeID(result) == WKStringGetTypeID())
        copy(static_cast<WKStringRef>(result), view->selected, sizeof view->selected);
}

void askSelection(View* view)
{
    if (!view || !view->page)
        return;
    // A page given is in its frame, whose selection is its own.
    auto script = adoptWK(WKStringCreateWithUTF8CString(view->wrapped
        ? "(function () { var f = document.querySelector('iframe'); var w = f && f.contentWindow;"
          " return String(w && w.getSelection ? w.getSelection() : ''); })()"
        : "String(window.getSelection ? window.getSelection() : '')"));
    WKPageEvaluateJavaScriptInMainFrame(view->page, script.get(),
        reinterpret_cast<void*>(static_cast<intptr_t>(view->id)), selectionArrived);
}

// The text a page copied last, until webkit_copied takes it.
char* copiedText = nullptr;
size_t copiedBytes = 0;

void copiedInPage(const char* text, size_t length, void*)
{
    free(copiedText);
    copiedText = static_cast<char*>(malloc(length + 1));
    copiedBytes = copiedText ? length : 0;
    if (copiedText)
        memcpy(copiedText, text, length);
}

// **Find on the page**: WebKit's answer - how many, and which is shown.
void foundOnPage(WKPageRef, unsigned count, int index, bool, void* context)
{
    auto* view = static_cast<View*>(context);
    view->foundCount = count == static_cast<unsigned>(-1) ? -1 : static_cast<int>(count);
    view->foundIndex = count && index >= 0 ? index + 1 : 0;
    told(view, WEBKIT_FOUND);
}

void iconOffered(WKPageRef, const char* address, void* context)
{
    auto* view = static_cast<View*>(context);
    snprintf(view->iconPage, sizeof view->iconPage, "%s", address);
    told(view, WEBKIT_ICON_OFFERED);
}

void iconLoaded(WKPageRef, const unsigned char* png, size_t length, void* context)
{
    auto* view = static_cast<View*>(context);
    bool kept = length && !view->iconPath.isEmpty()
        && FileSystem::overwriteEntireFile(view->iconPath, std::span(png, length));
    fprintf(stderr, "webkit: the icon of %s %s, %zu bytes\n", view->iconPage, kept ? "kept" : "not kept", length);
    if (kept)
        told(view, WEBKIT_ICON_KEPT);
}

/*
 * **A view, from a configuration**: the kit's own for one a caller makes,
 * and the one WebKit hands over for one a page opens - `target=_blank`,
 * `window.open` - which carries the page that opened it, and its options.
 */
View* makeView(WKPageConfigurationRef configuration, unsigned width, unsigned height, const struct webkit_options& options)
{
    auto view = std::make_unique<View>();
    view->id = views.nextId++;
    view->options = options;
    view->view = WKViewCreate(configuration);
    if (!view->view)
        return nullptr;
    view->width = width;
    view->height = height;
    WKViewSetSize(view->view, WKSizeMake(width, height));
    WKViewSetVisible(view->view, false);
    WKViewSetActive(view->view, false);

    WKViewClientV0 viewClient { };
    viewClient.base = { 0, view.get() };
    viewClient.setViewNeedsDisplay = needsDisplay;
    WKViewSetViewClient(view->view, &viewClient.base);

    view->page = WKViewGetPage(view->view);
    view->zoom = zoomFactor;
    WKPageSetPageZoomFactor(view->page, zoomFactor);
    WKPageNavigationClientV3 navigation { };
    navigation.base = { 3, view.get() };
    navigation.decidePolicyForNavigationResponse = decideResponse;
    navigation.navigationActionDidBecomeDownload = actionBecameDownload;
    navigation.navigationResponseDidBecomeDownload = responseBecameDownload;
    navigation.contentRuleListNotification = ruleListActed;
    navigation.didStartProvisionalNavigation = didStart;
    navigation.didCommitNavigation = didCommit;
    navigation.didFinishNavigation = didFinish;
    navigation.didFailNavigation = didFail;
    navigation.didFailProvisionalNavigation = didFail;
    navigation.webProcessDidCrash = didCrash;
    navigation.decidePolicyForNavigationAction = decidePolicy;
    navigation.didSameDocumentNavigation = didSameDocument;
    navigation.didReceiveAuthenticationChallenge = challenged;
    WKPageSetPageNavigationClient(view->page, &navigation.base);

    WKPageResourceLoadClientV0 loads { };
    loads.base = { 0, view.get() };
    loads.didSendRequest = loadSent;
    loads.didReceiveResponse = loadAnswered;
    loads.didCompleteWithError = loadEnded;
    WKPageSetResourceLoadClient(view->page, &loads.base);

    WKPageUIClientV8 ui { };
    ui.base = { 8, view.get() };
    ui.getWindowFrame = getWindowFrame;
    ui.createNewPage = createNewPage;
    ui.close = closePage;
    ui.mouseDidMoveOverElement = movedOver;
    ui.printFrame = printAsked;
    WKPageSetFindHandlerKosmos(view->page, foundOnPage, view.get());
    WKKosmosOnCopied(copiedInPage, nullptr);
    WKPageSetIconHandlerKosmos(view->page, iconOffered, iconLoaded, view.get());
    WKPageSetPageUIClient(view->page, &ui.base);

    auto* made = view.get();
    views.all.append(WTF::move(view));
    return made;
}

// A link to a new window, or `window.open`: a new view, the size of the one
// that asked and with its options, dark until the caller shows it. A view
// that does not follow links opens none.
WKPageRef createNewPage(WKPageRef, WKPageConfigurationRef configuration, WKNavigationActionRef, WKWindowFeaturesRef, const void* info)
{
    auto* opener = viewOf(info);
    if (!opener->options.follow || !opener->options.scripts)
        return nullptr;
    auto* view = makeView(configuration, opener->width, opener->height, opener->options);
    if (!view)
        return nullptr;
    views.opened = view->id;
    views.opener = opener->id;
    views.stop();
    return static_cast<WKPageRef>(const_cast<void*>(WKRetain(view->page)));
}

// `window.close()`: the caller says which view, and closes it.
void closePage(WKPageRef, const void* info)
{
    views.closing = viewOf(info)->id;
    views.stop();
}

// What the pointer, the wheel and keys go to: a view's page, or its
// inspector's while the caller says so (`webkit_target`).
WKPageRef input(View* view)
{
    if (!view)
        return nullptr;
    if (view->toInspector && view->inspector)
        return WKViewGetPage(view->inspector);
    return view->page;
}

WKPageRef pageOf(int id)
{
    auto* view = views.find(id);
    return view ? view->page : nullptr;
}

} // namespace

extern "C" int webkit_view(unsigned width, unsigned height, const struct webkit_options* options)
{
    if (!width || !height)
        return 0;
    struct webkit_options chosen = options ? *options : webkit_options { 1, 1, 1 };

    auto configuration = adoptWK(WKPageConfigurationCreate());
    WKPageConfigurationSetContext(configuration.get(), context());
    WKPageConfigurationSetWebsiteDataStore(configuration.get(), dataStore());
    WKPageConfigurationSetPreferences(configuration.get(), preferences(chosen.scripts));
    WKUserContentControllerRef own = nullptr;
    if (!chosen.remote) {
        own = WKUserContentControllerCreate();
        WKPageConfigurationSetUserContentController(configuration.get(), own);
    } else
        WKPageConfigurationSetUserContentController(configuration.get(), contentController());

    // The first view first: making it is what starts WTF's main thread and
    // run loop, which the timer below is made on.
    auto* view = makeView(configuration.get(), width, height, chosen);
    if (!view) {
        if (own)
            WKRelease(own);
        return 0;
    }
    if (own) {
        view->controller = own;
        view->holding = true;
        fillController(view);
    }
    if (!views.slice) {
        static WTF::RunLoop::Timer slice(WTF::RunLoop::mainSingleton(), "webkit slice"_s, [] {
            views.stop();
        });
        views.slice = &slice;
    }
    startRules();
    return view->id;
}

/*
 * **A view closed**: its inspector and its page closed - which ends its
 * web process, unless another page shares it - and its view let go.
 */
extern "C" void webkit_close(int id)
{
    for (size_t i = 0; i < views.all.size(); i++) {
        auto& view = views.all[i];
        if (view->id != id)
            continue;
        if (view->inspector) {
            WKInspectorClose(WKPageGetInspector(view->page));
            if (view->inspector)
                WKRelease(view->inspector);
            view->inspector = nullptr;
        }
        WKPageClose(view->page);
        WKRelease(view->view);
        if (view->controller)
            WKRelease(view->controller);
        views.all.removeAt(i);
        return;
    }
}

extern "C" void webkit_show(int id, int shown)
{
    auto* view = views.find(id);
    if (!view)
        return;
    view->shown = shown != 0;
    WKViewSetVisible(view->view, view->shown);
    WKViewSetActive(view->view, view->shown);
    if (view->inspector) {
        WKViewSetVisible(view->inspector, view->shown);
        WKViewSetActive(view->inspector, view->shown);
    }
    if (view->shown)
        view->happened |= WEBKIT_PICTURE;
    else {
        WKViewSetFocus(view->view, false);
        if (view->inspector)
            WKViewSetFocus(view->inspector, false);
    }
}

extern "C" unsigned webkit_views(struct webkit_view_info* out, unsigned room)
{
    unsigned n = 0;
    for (auto& view : views.all) {
        if (n == room)
            break;
        auto& each = out[n++];
        each.id = view->id;
        each.shown = view->shown;
        each.loading = view->loading || view->asked;
        each.pid = static_cast<int>(view->pid);
        auto title = adoptWK(WKPageCopyTitle(view->page));
        copy(title.get(), each.title, sizeof each.title);
        auto url = adoptWK(WKPageCopyActiveURL(view->page));
        auto string = url ? adoptWK(WKURLCopyString(url.get())) : nullptr;
        copy(string.get(), each.address, sizeof each.address);
        // A page that stopped has no address left in WebKit: the one kept.
        if (!each.address[0] && view->crashed)
            snprintf(each.address, sizeof each.address, "%s", view->crashedAddress);
        if (!each.title[0])
            snprintf(each.title, sizeof each.title, "%s", each.address);
    }
    return n;
}

extern "C" void webkit_frame(int x, int y, unsigned width, unsigned height)
{
    windowFrame = WKRectMake(x, y, width, height);
}

extern "C" void webkit_resize(int id, unsigned width, unsigned height)
{
    auto* view = views.find(id);
    if (!view || !width || !height)
        return;
    view->width = width;
    view->height = height;
    WKViewSetSize(view->view, WKSizeMake(width, height));
}

namespace {

void givePage(View* view);

void releaseHeld()
{
    for (auto& each : views.all) {
        if (each->heldPage) {
            each->heldPage = false;
            givePage(each.get());
            continue;
        }
        if (!each->held[0])
            continue;
        auto url = adoptWK(WKURLCreateWithUTF8CString(each->held));
        each->held[0] = '\0';
        WKPageLoadURL(each->page, url.get());
    }
}

} // namespace

// A page of the disk: its path, out of its address, for its network process.
static void shareFile(const char* address)
{
    char path[1024];
    size_t n = 0;

    if (strncasecmp(address, "file:///", 8))
        return;
    for (const char* c = address + 7; *c && *c != '?' && *c != '#' && n + 1 < sizeof path; c++) {
        if (*c == '%' && isxdigit(static_cast<unsigned char>(c[1])) && isxdigit(static_cast<unsigned char>(c[2]))) {
            char hex[3] = { c[1], c[2], 0 };
            path[n++] = static_cast<char>(strtoul(hex, nullptr, 16));
            c += 2;
        } else
            path[n++] = *c;
    }
    path[n] = '\0';
    WKKosmosShareFile(path);
}

extern "C" void webkit_load(int id, const char* address)
{
    auto page = pageOf(id);
    if (!page || !address)
        return;
    shareFile(address);
    // A view without scripts shows the pages it is given, and no other:
    // a page fetched would run with nothing sandboxing it.
    if (auto* view = views.find(id); view && !view->options.scripts) {
        fprintf(stderr, "webkit: view %d has no scripts, so loads nothing it is not given\n", id);
        return;
    }
    // A page asked for is no longer the one refused: said at once, not
    // when WebKit begins it, so the caller's own page gives way now.
    if (auto* view = views.find(id))
        view->refused = false;
    if (rules.compiling) {
        auto* view = views.find(id);
        snprintf(view->held, sizeof view->held, "%s", address);
        return;
    }
    auto url = adoptWK(WKURLCreateWithUTF8CString(address));
    WKPageLoadURL(page, url.get());
}

namespace {

/*
 * **A page given, wrapped** for a view without scripts: the page as the
 * `srcdoc` of a frame sandboxed with nothing but `allow-same-origin`, so the
 * kit's questions from outside can read it, `allow-popups` and
 * `allow-top-navigation-by-user-activation`, so a link a person presses -
 * `target="_blank"` as newsletters write them, or `_top` - reaches the
 * policy that reports it rather than being dropped by the sandbox. No
 * `allow-scripts`, no `allow-forms`: nothing in the page runs, and nothing
 * is sent. The frame is the view's size and scrolls itself.
 *
 * `held` is for a view that holds the network when the rule for it did not
 * compile. The page then begins with a policy that lets it load only what
 * came inside it.
 */
String wrapped(const String& page, uint32_t given, bool held)
{
    StringBuilder out;
    out.append("<!DOCTYPE html><html id=given"_s, given, "><head><meta charset=\"utf-8\"><style>"
        "html, body { margin: 0; padding: 0; height: 100%; overflow: hidden; background: #fff }"
        " iframe { display: block; border: 0; width: 100%; height: 100% }"
        "</style></head><body><iframe sandbox=\"allow-same-origin allow-popups "
        "allow-top-navigation-by-user-activation\" srcdoc=\""_s,
        held ? "<meta http-equiv='Content-Security-Policy' content=&quot;default-src 'none'; "
            "img-src data:; font-src data:; media-src data:; style-src 'unsafe-inline'&quot;>"_s : ""_s);
    for (unsigned i = 0; i < page.length(); i++) {
        auto c = page[i];
        if (c == '&')
            out.append("&amp;"_s);
        else if (c == '"')
            out.append("&quot;"_s);
        else
            out.append(c);
    }
    out.append("\"></iframe></body></html>"_s);
    return out.toString();
}

void givePage(View* view)
{
    if (rules.compiling) {
        view->heldPage = true;
        return;
    }
    view->refused = false;
    view->zoom = zoomFactor;
    view->fitted = false;
    view->given++;
    view->begun = false;
    WKPageSetPageZoomFactor(view->page, zoomFactor);
    view->heldByPolicy = view->wrapped && view->holding && !holdFilter;
    String text = view->wrapped ? wrapped(view->pageText, view->given, view->heldByPolicy) : view->pageText;
    auto html = adoptWK(WKStringCreateWithUTF8CString(text.utf8().data()));
    auto base = view->pageBase.isEmpty() ? nullptr
        : adoptWK(WKURLCreateWithUTF8CString(view->pageBase.utf8().data()));
    WKPageLoadHTMLString(view->page, html.get(), base.get());
}

} // namespace

extern "C" void webkit_html(int id, const char* html, const char* base)
{
    auto* view = views.find(id);
    if (!view || !html)
        return;
    view->pageText = String::fromUTF8ReplacingInvalidSequences(std::span(reinterpret_cast<const char8_t*>(html), strlen(html)));
    view->pageBase = base ? String::fromUTF8(base) : String();
    view->wrapped = !view->options.scripts;
    givePage(view);
}

extern "C" void webkit_remote(int id, int on)
{
    auto* view = views.find(id);
    if (!view || !view->controller)
        return;
    if (view->holding == !on)
        return;
    view->holding = !on;
    fillController(view);
    fprintf(stderr, "webkit: view %d's network %s\n", id, on ? "let through" : "held");
}

extern "C" void webkit_back(int id)
{
    auto page = pageOf(id);
    if (page && WKPageCanGoBack(page))
        WKPageGoBack(page);
}

extern "C" void webkit_forward(int id)
{
    auto page = pageOf(id);
    if (page && WKPageCanGoForward(page))
        WKPageGoForward(page);
}

extern "C" void webkit_reload(int id)
{
    if (auto page = pageOf(id))
        WKPageReload(page);
}

extern "C" void webkit_stop(int id)
{
    if (auto* view = views.find(id)) {
        WKPageStopLoading(view->page);
        view->asked = false; // stopped before it began says nothing
    }
}

/*
 * **Woken when WebKit has news** (`testing.md` 18.855). WebKit's messages
 * are handled only inside a slice (`webkit_pump`), and a slice runs after
 * the window's poll - so a picture that arrived between two waited for the
 * poll to time out. Given a code and a door to the window manager
 * (`webkit_wake`), a connection's news pulses it once a slice; the manager
 * answers the window's poll with a `changed` event and the loop pumps now.
 * Called on WebKit's receiving threads, so it touches only atomics.
 */
std::atomic<long> wakeDoor { -1 };
std::atomic<uint32_t> wakeCode { 0 };
std::atomic<bool> woken { false };

void messagesArrived()
{
    long door = wakeDoor.load(std::memory_order_relaxed);
    if (door < 0 || woken.exchange(true))
        return;
    (void)kosmos_pulse(door, wakeCode.load(std::memory_order_relaxed), 0);
}

extern "C" void webkit_wake(long door, unsigned code)
{
    wakeCode.store(code, std::memory_order_relaxed);
    wakeDoor.store(door, std::memory_order_relaxed);
    WKKosmosOnMessages(door >= 0 ? messagesArrived : nullptr);
}

extern "C" void webkit_trace(int on)
{
    tracing = on;
    WKKosmosSetFramesTraced(on);    // and a page's process, when it starts
}

extern "C" void webkit_pump(unsigned ms, struct webkit_events* out)
{
    // News from here on wakes the window again: what arrived before is
    // handled in this slice.
    woken.store(false);
    memset(out, 0, sizeof *out);
    collect();
    bool waiting = false;
    for (auto& each : views.all) {
        if (auto pid = WKPageGetProcessIdentifier(each->page))
            each->pid = pid;
        if (each->shown && each->happened)
            waiting = true;
    }
    if (views.all.isEmpty())
        return;

    // Something already waiting to be said is said now, without a slice.
    if (tracing) {
        bool slicing = !waiting && !views.opened && !views.closing && ms;
        auto now = WTF::MonotonicTime::now();
        for (auto& each : views.all) {
            if (!each->wheelWaiting || each->wheelSliced)
                continue;
            if (!slicing) {
                each->unsliced++;
                continue;
            }
            each->toSlice.add((now - each->wheelAt).milliseconds());
            each->wheelSliced = true;
        }
    }
    if (!waiting && !views.opened && !views.closing && ms) {
        views.running = true;
        views.slice->startOneShot(WTF::Seconds::fromMilliseconds(ms));
        WTF::RunLoop::run();
        views.running = false;
        views.slice->stop();
    }

    // A traced page still loading: what it waits on, every five seconds;
    // and its frames, once they have stopped for a second.
    if (tracing) {
        auto now = WTF::MonotonicTime::now();
        for (auto& each : views.all)
            framesSaid(each.get(), now);
        for (auto& each : views.all) {
            if (each->loading && now - each->lastReport >= 5_s) {
                each->lastReport = now;
                traceSummary(each.get(), "still loading");
            }
        }
    }

    // A view in the dark that began, finished or ended: its caller draws
    // it again, for its title and whether it is loading.
    for (auto& each : views.all) {
        if (!each->shown && each->happened & ~WEBKIT_PICTURE) {
            out->others = 1;
            each->happened &= WEBKIT_PICTURE;
        }
    }
    downloadsMoved();
    out->downloads = downloadsChanged;
    downloadsChanged = false;
    for (auto& d : downloads)
        out->downloading += d->state == WEBKIT_DOWNLOADING;
    out->opened = views.opened;
    out->opener = views.opener;
    out->closing = views.closing;
    views.opened = views.opener = views.closing = 0;
}

extern "C" unsigned webkit_downloads(struct webkit_download* out, unsigned room)
{
    unsigned n = 0;
    auto now = WTF::MonotonicTime::now();
    // The newest first, as the list shows them.
    for (size_t i = downloads.size(); i-- > 0 && n < room;) {
        auto& d = *downloads[i];
        auto& o = out[n++];
        memset(&o, 0, sizeof o);
        o.id = d.id;
        o.view = d.view;
        o.state = d.state;
        o.received = d.received;
        o.expected = d.expected;
        o.seconds = ((d.state == WEBKIT_DOWNLOADING ? now : d.ended) - d.began).seconds();
        o.error = d.error;
        memcpy(o.name, d.name, sizeof o.name);
        memcpy(o.path, d.path, sizeof o.path);
        memcpy(o.address, d.address, sizeof o.address);
        memcpy(o.reason, d.reason, sizeof o.reason);
    }
    return n;
}

extern "C" int webkit_download_cancel(int id)
{
    for (auto& d : downloads) {
        if (d->id != id || d->state != WEBKIT_DOWNLOADING)
            continue;
        d->state = WEBKIT_DOWNLOAD_CANCELLED;
        d->ended = WTF::MonotonicTime::now();
        if (d->download)
            WKDownloadCancel(d->download.get(), nullptr, [](WKDataRef, const void*) { });
        d->download = nullptr;
        if (d->from)
            unlink(d->path);         // half moved: not the person's file yet
        downloadUnwritten(d.get());
        downloadTold(d.get(), "cancelled");
        return 1;
    }
    return 0;
}

extern "C" void webkit_download_forget(int id)
{
    downloads.removeFirstMatching([&](auto& d) {
        return d->id == id && d->state != WEBKIT_DOWNLOADING;
    });
}

// The most matches counted and marked: past it the count is "more than".
static constexpr unsigned FIND_MOST = 1000;

extern "C" void webkit_edit(int id, const char* kind, const char* text, size_t bytes)
{
    auto* view = views.find(id);
    if (!view || !view->page)
        return;
    if (!strcmp(kind, "paste")) {
        WKPagePasteKosmos(view->page, text, bytes);
        return;
    }
    const char* name = !strcmp(kind, "copy") ? "Copy" : !strcmp(kind, "cut") ? "Cut"
        : !strcmp(kind, "selectall") ? "SelectAll" : nullptr;
    if (name)
        WKPageExecuteCommand(view->page, adoptWK(WKStringCreateWithUTF8CString(name)).get());
    askSelection(view);
}

extern "C" char* webkit_copied(size_t* bytes)
{
    *bytes = copiedBytes;
    copiedBytes = 0;
    return std::exchange(copiedText, nullptr);
}

extern "C" void webkit_find(int id, const char* words, int matchCase, int backwards, int fresh)
{
    auto* view = views.find(id);
    if (!view || !view->page)
        return;
    if (!words || !*words) {
        WKPageHideFindUI(view->page);
        view->foundCount = view->foundIndex = 0;
        return;
    }
    // Words that changed are looked for from where the match shown began:
    // WebKit counts which match it is from the selection only when that is
    // a caret, and steps the count on otherwise - right for Next, wrong for
    // one letter more. The script and the find are one page's messages,
    // taken in order.
    if (fresh) {
        auto script = adoptWK(WKStringCreateWithUTF8CString(
            "(function(){var s=window.getSelection();if(s&&s.rangeCount)s.collapseToStart();})()"));
        WKPageEvaluateJavaScriptInMainFrame(view->page, script.get(), nullptr, nullptr);
    }
    WKPageFindKosmos(view->page, words, matchCase, backwards, FIND_MOST);
}

// **Save page as**: WebKit's bytes - MHTML, or the main resource as it
// came - written where the person chose, then said (`WEBKIT_SAVED`). The
// view is found again by its number, since it may have closed meanwhile.
static void savedPage(WKDataRef data, WKErrorRef error, void* context)
{
    auto* view = views.find(static_cast<int>(reinterpret_cast<intptr_t>(context)));
    if (!view)
        return;
    view->saved = 0;
    if (error || !data)
        view->saveWhy = "WebKit gave nothing to save"_s;
    else if (!WKDataGetSize(data))
        view->saveWhy = "the page is empty"_s;
    else if (auto wrote = FileSystem::overwriteEntireFile(view->savePath, WKDataGetSpan(data)))
        view->saved = static_cast<long long>(*wrote);
    else
        view->saveWhy = "the file could not be written"_s;
    told(view, WEBKIT_SAVED);
}

extern "C" void webkit_save(int id, const char* path, int complete)
{
    auto* view = views.find(id);
    if (!view || !view->page)
        return;
    view->savePath = String::fromUTF8(path);
    view->saved = 0;
    view->saveWhy = String();
    auto* context = reinterpret_cast<void*>(static_cast<intptr_t>(id));
    if (complete)
        WKPageGetContentsAsMHTMLData(view->page, context, savedPage);
    else
        WKFrameGetMainResourceData(WKPageGetMainFrame(view->page), savedPage, context);
}

// The PDF WebKit drew, written where it was asked for.
static void printedPage(const unsigned char* pdf, size_t length, unsigned pages, void* context)
{
    auto* view = views.find(static_cast<int>(reinterpret_cast<intptr_t>(context)));
    if (!view)
        return;
    view->printPages = 0;
    if (!length)
        view->printWhy = "the page has nothing to print"_s;
    else if (!FileSystem::overwriteEntireFile(view->printPath, std::span(pdf, length)))
        view->printWhy = "the file could not be written"_s;
    else
        view->printPages = pages;
    fprintf(stderr, "webkit: view %d printed, %u pages, %zu bytes\n", view->id, pages, length);
    told(view, WEBKIT_PRINTED);
}

extern "C" void webkit_print(int id, const char* path, const struct webkit_paper* paper)
{
    auto* view = views.find(id);
    if (!view || !view->page)
        return;
    view->printPath = String::fromUTF8(path);
    view->printWhy = String();
    view->printPages = 0;

    WKKosmosPrint how { };
    how.width = paper->width;
    how.height = paper->height;
    how.margin = 36;
    how.backgrounds = paper->backgrounds;
    how.words = paper->words;
    how.date = paper->date ? paper->date : "";
    how.first = paper->first;
    how.count = paper->count;
    WKPagePrintKosmos(view->page, &how, printedPage, reinterpret_cast<void*>(static_cast<intptr_t>(id)));
}

extern "C" unsigned webkit_printed(int id, char* why, unsigned room)
{
    auto* view = views.find(id);
    if (room)
        snprintf(why, room, "%s", view ? view->printWhy.utf8().data() : "");
    return view ? view->printPages : 0;
}

namespace {

// Past this many characters the source is shown without colours, since
// every coloured word is an element of the page.
constexpr unsigned COLOURED_MOST = 400000;

// A page's HTML written as a page: a line an element, so CSS numbers them,
// and tag names, attributes, values and comments in colours.
class SourcePage {
public:
    explicit SourcePage(const String& text)
        : m_text(text)
    {
    }

    String make()
    {
        m_out.append("<!doctype html><meta charset=utf-8><meta http-equiv=Content-Security-Policy "
            "content=\"default-src 'none'; style-src 'unsafe-inline'\"><title>Page Source</title><style>"
            "body{margin:0;padding:10px 0;background:#fff;color:#1c1f26;font:13px/1.5 monospace;counter-reset:n}"
            "div{white-space:pre-wrap;overflow-wrap:anywhere;padding:0 12px 0 68px;position:relative;min-height:1.5em}"
            "div:hover{background:#f3f6fb}"
            "div:before{counter-increment:n;content:counter(n);position:absolute;left:0;width:52px;"
            "text-align:right;color:#9aa1ad}"
            "b,i,u,s{font-style:normal;font-weight:400;text-decoration:none}"
            "b{color:#8a1f6b}i{color:#8a5200}u{color:#1a4fb5}s{color:#4f7a3a}</style><div>"_s);
        while (m_at < m_text.length())
            piece();
        m_out.append("</div>"_s);
        return m_out.toString();
    }

private:
    void put(char16_t c)
    {
        if (c == '\n') {
            if (m_colour)
                m_out.append("</"_s, m_colour, '>');
            m_out.append("</div>\n<div>"_s);
            if (m_colour)
                m_out.append('<', m_colour, '>');
        } else if (c == '&')
            m_out.append("&amp;"_s);
        else if (c == '<')
            m_out.append("&lt;"_s);
        else if (c == '>')
            m_out.append("&gt;"_s);
        else if (c != '\r')
            m_out.append(c);
    }

    // The characters up to `end` in one colour: b, i, u or s, or none.
    void run(unsigned end, char colour)
    {
        end = std::min(end, m_text.length());
        if (m_at >= end)
            return;
        m_colour = m_at < COLOURED_MOST ? colour : 0;
        if (m_colour)
            m_out.append('<', m_colour, '>');
        while (m_at < end)
            put(m_text[m_at++]);
        if (m_colour)
            m_out.append("</"_s, m_colour, '>');
        m_colour = 0;
    }

    unsigned endOf(ASCIILiteral what, unsigned from)
    {
        size_t at = m_text.findIgnoringASCIICase(what, from);
        return at == notFound ? m_text.length() : static_cast<unsigned>(at);
    }

    void piece()
    {
        size_t open = m_text.find('<', m_at);
        if (open == notFound) {
            run(m_text.length(), 0);
            return;
        }
        run(open, 0);
        if (m_text.substring(m_at, 4) == "<!--"_s) {
            run(endOf("-->"_s, m_at) + 3, 's');
            return;
        }
        unsigned name = m_at + 1;
        if (name < m_text.length() && (m_text[name] == '/' || m_text[name] == '!'))
            name++;
        if (name >= m_text.length() || !isASCIIAlpha(m_text[name])) {
            run(m_at + 1, 0);
            return;
        }
        unsigned end = name;
        while (end < m_text.length() && !isASCIIWhitespace(m_text[end]) && m_text[end] != '>' && m_text[end] != '/')
            end++;
        auto word = m_text.substring(name, end - name);
        bool opening = name == m_at + 1;
        run(end, 'b');
        attributes();
        if (opening && equalLettersIgnoringASCIICase(word, "script"_s))
            run(endOf("</script"_s, m_at), 0);
        else if (opening && equalLettersIgnoringASCIICase(word, "style"_s))
            run(endOf("</style"_s, m_at), 0);
    }

    // From after a tag's name to its end.
    void attributes()
    {
        while (m_at < m_text.length()) {
            char16_t c = m_text[m_at];
            if (c == '>') {
                run(m_at + 1, 'b');
                return;
            }
            if (c == '"' || c == '\'') {
                size_t close = m_text.find(c, m_at + 1);
                run(close == notFound ? m_text.length() : close + 1, 'u');
                continue;
            }
            unsigned end = m_at;
            if (isASCIIWhitespace(c) || c == '=' || c == '/') {
                while (end < m_text.length() && (isASCIIWhitespace(m_text[end]) || m_text[end] == '=' || m_text[end] == '/'))
                    end++;
                m_valued = m_text[end - 1] == '=';
                run(end, 0);
                continue;
            }
            while (end < m_text.length() && !isASCIIWhitespace(m_text[end]) && m_text[end] != '>' && m_text[end] != '=')
                end++;
            run(end, m_valued ? 'u' : 'i');
            m_valued = false;
        }
    }

    const String& m_text;
    StringBuilder m_out;
    unsigned m_at = 0;
    char m_colour = 0;
    bool m_valued = false;
};

void sourceCame(WKDataRef data, WKErrorRef error, void* context)
{
    auto* view = views.find(static_cast<int>(reinterpret_cast<intptr_t>(context)));
    auto* to = view ? views.find(view->sourceTo) : nullptr;
    if (!to)
        return;
    std::span<const uint8_t> bytes;
    if (!error && data)
        bytes = WKDataGetSpan(data);
    String page;
    if (bytes.empty() || memchr(bytes.data(), 0, std::min<size_t>(bytes.size(), 4096)))
        page = "<!doctype html><title>Page Source</title><body style='font:15px sans-serif;margin:40px'>This page has no source to show."_s;
    else
        page = SourcePage(String::fromUTF8WithLatin1Fallback(bytes)).make();
    fprintf(stderr, "webkit: view %d's source, %zu bytes, shown in view %d\n", view->id, bytes.size(), to->id);
    to->pageText = page;
    to->pageBase = String();
    to->wrapped = false;
    givePage(to);
}

} // namespace

extern "C" void webkit_source(int id, int to)
{
    auto* view = views.find(id);
    if (!view || !view->page || !views.find(to))
        return;
    view->sourceTo = to;
    WKFrameGetMainResourceData(WKPageGetMainFrame(view->page), sourceCame, reinterpret_cast<void*>(static_cast<intptr_t>(id)));
}

extern "C" int webkit_icon_page(int id, char* into, unsigned room)
{
    auto* view = views.find(id);
    return snprintf(into, room, "%s", view ? view->iconPage : "");
}

extern "C" void webkit_icon(int id, const char* path)
{
    auto* view = views.find(id);
    if (!view || !view->page)
        return;
    view->iconPath = path ? String::fromUTF8(path) : String();
    WKPageAnswerIconKosmos(view->page, path);
}

extern "C" long long webkit_saved(int id, char* why, unsigned room)
{
    auto* view = views.find(id);
    if (room)
        why[0] = 0;
    if (!view)
        return 0;
    if (room && !view->saveWhy.isEmpty()) {
        auto utf8 = view->saveWhy.utf8();
        snprintf(why, room, "%s", utf8.data());
    }
    return view->saved;
}

/*
 * **A download asked for by its address** (Diego, 6 December 2026: "i
 * should be able to righ click and save image rom the jetski browser").
 * WebKit's C API has no call that starts one - `WKDownload` only ever
 * arrives from a navigation - so the page is made to follow a link to it:
 * an `<a href download>` added to the page, clicked and taken away. The
 * request is then the page's own, with its cookies and its referrer, and
 * comes through the policy path every other download does - WebKit's
 * `download` where the address is the page's own site, and `wanted` in
 * `decidePolicy` where it is another's and WebKit makes it a navigation.
 * A view that runs no scripts - Mail's, or any with JavaScript turned off
 * in Settings - loads the address instead, which `wanted` turns into a
 * download in the same place, without a referrer.
 */
namespace {

// `address` as a JavaScript string's inside: every character that could
// end it or begin an escape written as one.
void scriptString(const char* address, char* into, size_t room)
{
    size_t n = 0;
    for (const unsigned char* c = reinterpret_cast<const unsigned char*>(address); *c && n + 7 < room; c++) {
        if (*c < 0x80 && !isalnum(*c) && !strchr(":/.?=&%#+-_~,;@!$*()[]", *c))
            n += snprintf(into + n, room - n, "\\x%02x", *c);
        else
            into[n++] = static_cast<char>(*c);
    }
    into[n] = '\0';
}

bool downloadable(const char* address)
{
    for (const char* scheme : { "http://", "https://", "data:", "blob:", "file:" })
        if (!strncasecmp(address, scheme, strlen(scheme)))
            return true;
    return false;
}

void followedToDownload(WKTypeRef result, WKErrorRef, void* context)
{
    auto* view = views.find(static_cast<int>(reinterpret_cast<intptr_t>(context)));
    if (!view || (result && WKGetTypeID(result) == WKBooleanGetTypeID() && WKBooleanGetValue(static_cast<WKBooleanRef>(result))))
        return;
    // Scripts turned off in Settings, or a page that would not: the
    // address loaded, which `wanted` makes a download all the same - unless
    // the link was followed after all, and `wanted` is spent.
    if (!view->wanted[0] || !view->page)
        return;
    fprintf(stderr, "webkit: view %d: the page did not follow a link to %s; loaded instead\n", view->id, view->wanted);
    auto url = adoptWK(WKURLCreateWithUTF8CString(view->wanted));
    WKPageLoadURL(view->page, url.get());
}

} // namespace

extern "C" int webkit_download(int id, const char* address)
{
    auto* view = views.find(id);
    if (!view || !view->page || !address || !downloadable(address) || strlen(address) >= sizeof view->wanted)
        return 0;
    snprintf(view->wanted, sizeof view->wanted, "%s", address);
    fprintf(stderr, "webkit: view %d downloads %s\n", id, address);
    if (!view->options.scripts) {
        auto url = adoptWK(WKURLCreateWithUTF8CString(address));
        WKPageLoadURL(view->page, url.get());
        return 1;
    }
    static char quoted[sizeof view->wanted * 4 + 1];
    static char script[sizeof quoted + 512];
    scriptString(address, quoted, sizeof quoted);
    snprintf(script, sizeof script,
        "(function(){var a=document.createElement('a');a.href='%s';a.download='';a.target='_self';"
        "var at=document.body||document.documentElement;if(!at)return false;"
        "a.style.display='none';at.appendChild(a);a.click();a.remove();return true;})()", quoted);
    auto text = adoptWK(WKStringCreateWithUTF8CString(script));
    WKPageEvaluateJavaScriptInMainFrame(view->page, text.get(),
        reinterpret_cast<void*>(static_cast<intptr_t>(id)), followedToDownload);
    return 1;
}

extern "C" unsigned long webkit_session(int id, void* out, unsigned long room)
{
    auto page = pageOf(id);
    if (!page)
        return 0;
    // An even context: WebKit hands back its bytes, not an object (WKPage.cpp).
    auto data = adoptWK(static_cast<WKDataRef>(WKPageCopySessionState(page, nullptr, nullptr)));
    if (!data)
        return 0;
    unsigned long size = WKDataGetSize(data.get());
    if (out && room)
        memcpy(out, WKDataGetBytes(data.get()), size < room ? size : room);
    return size;
}

extern "C" int webkit_restore(int id, const void* bytes, unsigned long size)
{
    auto page = pageOf(id);
    if (!page || !bytes || !size)
        return 0;
    auto data = adoptWK(WKDataCreate(static_cast<const unsigned char*>(bytes), size));
    WKPageRestoreFromSessionState(page, data.get());
    // Read or not, WebKit says nothing: a list with a page in it is the answer.
    return WKBackForwardListGetCurrentItem(WKPageGetBackForwardList(page)) != nullptr;
}

extern "C" int webkit_found(int id, int* count, int* current)
{
    auto* view = views.find(id);
    *count = view ? view->foundCount : 0;
    *current = view ? view->foundIndex : 0;
    return view != nullptr;
}

extern "C" int webkit_under(int id, struct webkit_under* out)
{
    auto* view = views.find(id);
    memset(out, 0, sizeof *out);
    if (!view)
        return 0;
    memcpy(out->link, view->underLink, sizeof out->link);
    memcpy(out->label, view->underLabel, sizeof out->label);
    memcpy(out->image, view->underImage, sizeof out->image);
    out->editable = view->underEditable;
    memcpy(out->selected, view->selected, sizeof out->selected);
    return 1;
}

extern "C" int webkit_state(int id, struct webkit_state* out)
{
    memset(out, 0, sizeof *out);
    auto* view = views.find(id);
    if (!view)
        return 0;

    out->happened = view->happened;
    out->error = view->error;
    view->happened = 0;
    view->error = 0;

    // Asked and never begun - a navigation a script cancelled, say - is
    // not loading for ever: thirty seconds is longer than any start.
    if (view->asked && WTF::MonotonicTime::now() - view->askedAt > 30_s)
        view->asked = false;
    out->loading = view->loading || view->asked;
    if (view->asked || out->happened & WEBKIT_ASKED)
        memcpy(out->going, view->going, sizeof out->going);
    out->progress = WKPageGetEstimatedProgress(view->page);
    out->can_back = WKPageCanGoBack(view->page);
    out->can_forward = WKPageCanGoForward(view->page);
    // A page held by its own policy reports no count, so it says one when it
    // names an address.
    out->blocked = !view->blocked && view->heldByPolicy && view->pageText.contains("http"_s) ? 1 : view->blocked;
    out->cookies_blocked = view->cookiesBlocked;
    out->unblocked = view->unblocked;
    if (view->refused) {
        out->refused = 1;
        out->certificate_error = view->refusedError;
        memcpy(out->refused_reason, view->refusedReason, sizeof out->refused_reason);
        memcpy(out->refused_address, view->refusedAddress, sizeof out->refused_address);
    }
    if (view->held[0] || view->heldPage)
        out->loading = 1;
    out->zoom = static_cast<int>(view->zoom / zoomFactor * 100 + 0.5);

    auto title = adoptWK(WKPageCopyTitle(view->page));
    copy(title.get(), out->title, sizeof out->title);

    auto url = adoptWK(WKPageCopyActiveURL(view->page));
    if (url) {
        auto string = adoptWK(WKURLCopyString(url.get()));
        copy(string.get(), out->address, sizeof out->address);
    }
    return 1;
}

extern "C" int webkit_security(int id, struct webkit_security* out)
{
    memset(out, 0, sizeof *out);
    auto* view = views.find(id);
    if (!view)
        return 0;

    auto url = adoptWK(WKPageCopyCommittedURL(view->page));
    auto scheme = url ? adoptWK(WKURLCopyScheme(url.get())) : nullptr;
    char how[16] = "";
    if (scheme)
        copy(scheme.get(), how, sizeof how);

    WKSecurityKosmos seen;
    WKPageGetSecurityKosmos(view->page, &seen);
    out->error = seen.verificationError;
    out->chain = seen.chainLength;
    memcpy(out->subject, seen.subject, sizeof out->subject);
    memcpy(out->issuer, seen.issuer, sizeof out->issuer);
    memcpy(out->names, seen.names, sizeof out->names);
    memcpy(out->connection, seen.connection, sizeof out->connection);
    out->valid_from = seen.validFrom;
    out->valid_until = seen.validUntil;

    if (!strcmp(how, "file"))
        out->came = WEBKIT_CAME_FILE;
    else if (!strcmp(how, "http"))
        out->came = WEBKIT_CAME_PLAIN;
    else if (!strcmp(how, "https")) {
        char host[256];
        serverOf(url.get(), host, sizeof host);
        if (view->anyway[0] && !strcmp(host, view->anyway))
            out->came = WEBKIT_CAME_ANYWAY;
        else if (seen.insecureContent || !seen.secureOnly)
            out->came = WEBKIT_CAME_MIXED;
        else
            out->came = WEBKIT_CAME_SECURE;
    } else
        out->came = WEBKIT_CAME_NONE;
    return 1;
}

extern "C" int webkit_certificate(int id, unsigned index, struct webkit_certificate* out)
{
    memset(out, 0, sizeof *out);
    auto* view = views.find(id);
    WKCertificateKosmos seen;
    if (!view || !WKPageGetCertificateKosmos(view->page, index, &seen))
        return 0;
    memcpy(out->subject, seen.subject, sizeof out->subject);
    memcpy(out->issuer, seen.issuer, sizeof out->issuer);
    memcpy(out->fingerprint, seen.fingerprint, sizeof out->fingerprint);
    out->valid_from = seen.validFrom;
    out->valid_until = seen.validUntil;
    return 1;
}

extern "C" void webkit_ask_cookies(int id)
{
    auto* view = views.find(id);
    if (!view)
        return;
    view->cookiesKept = -1;
    // The view may be gone when the answer comes, so it is found again.
    WKPageCountCookiesKosmos(view->page, reinterpret_cast<void*>(static_cast<intptr_t>(id)), [](void* context, unsigned count) {
        if (auto* asked = views.find(static_cast<int>(reinterpret_cast<intptr_t>(context)))) {
            asked->cookiesKept = static_cast<int>(count);
            told(asked, WEBKIT_COOKIES);
        }
    });
}

extern "C" int webkit_cookies(int id)
{
    auto* view = views.find(id);
    return view ? view->cookiesKept : -1;
}

extern "C" unsigned webkit_kept(int id, struct webkit_kept* out, unsigned room)
{
    auto* view = views.find(id);
    if (!view)
        return 0;
    auto list = view->kept;
    std::sort(list.begin(), list.end(), [](auto& a, auto& b) { return a.count > b.count; });
    unsigned n = std::min<unsigned>(room, list.size());
    for (unsigned i = 0; i < n; i++)
        out[i] = list[i];
    return list.size();
}

extern "C" void webkit_allow_sites(const char* list)
{
    allowedSites.clear();
    // A private window has every list on every page (`docs/private.md`
    // P3): no site is allowed past them, whatever an ordinary window was
    // told.
    if (privately) {
        fprintf(stderr, "webkit: a private window - no site allowed past blocking\n");
        return;
    }
    for (const char* at = list ? list : ""; *at;) {
        size_t length = strcspn(at, "\n");
        const char* from = at;
        const char* to = at + length;
        while (from < to && (*from == ' ' || *from == '\t' || *from == '\r'))
            from++;
        while (to > from && (to[-1] == ' ' || to[-1] == '\t' || to[-1] == '\r'))
            to--;
        if (to > from)
            allowedSites.append(String::fromUTF8(std::span<const char>(from, to - from)).convertToASCIILowercase());
        at += length;
        if (*at)
            at++;
    }
    fprintf(stderr, "webkit: %zu site%s allowed past blocking\n",
        static_cast<size_t>(allowedSites.size()), allowedSites.size() == 1 ? "" : "s");
}

// Which lists are off, one name a line, `*` for every one, and the lists'
// files read again. Each open page follows at its next load.
extern "C" void webkit_rule_lists(const char* off)
{
    listsOff.clear();
    for (auto& name : String::fromUTF8(off ? off : "").split('\n'))
        listsOff.add(name);
    if (!rules.started)
        return;
    rules.from = WTF::MonotonicTime::now();
    readLists(false);
    fprintf(stderr, "webkit: %u rule lists wanted\n", wantedLists.size());
}

/*
 * **Sites allowed cross-site cookies** (`adblock.md` B3): the list, one
 * site a line, written where the network process reads it, and the policy
 * set again so that it does. Refused in a private window, whose network
 * process could not read it, and which keeps nothing.
 */
extern "C" int webkit_allow_cookies(const char* list)
{
    if (privately)
        return 0;
    FileSystem::makeAllDirectories("/Home/Settings/Filters"_s);
    const char* text = list ? list : "";
    size_t length = strlen(text);
    if (!FileSystem::overwriteEntireFile(String::fromLatin1(cookiesAllowedFile),
            std::span(reinterpret_cast<const uint8_t*>(text), length)))
        return 0;
    if (rules.started)
        setCookiePolicy(false);
    unsigned sites = 0;
    for (const char* at = text; *at; at += strcspn(at, "\n"), at += *at ? 1 : 0)
        sites += strspn(at, " \t\r") != strcspn(at, "\n");
    fprintf(stderr, "webkit: cross-site cookies allowed on %u site%s\n", sites, sites == 1 ? "" : "s");
    return 1;
}

extern "C" void webkit_third_parties(int allowed)
{
    bool now = allowed && !privately;
    if (now == thirdPartiesAllowed)
        return;
    thirdPartiesAllowed = now;
    if (rules.started)
        setCookiePolicy(true);
}

// The cookies as they were last told, and the removals not finished yet.
struct KeptCookie {
    std::string name, domain, path, site;
    double expires, used;
    unsigned size;
    bool secure, httpOnly;
};
static std::vector<KeptCookie> cookieJar;
static bool cookieJarNew = false;
static int cookiesGoing = 0;

extern "C" void webkit_ask_jar(void)
{
    WKWebsiteDataStoreGetCookiesKosmos(dataStore(), nullptr, [](void*, const WKCookieKosmos* list, size_t count) {
        cookieJar.clear();
        for (size_t i = 0; i < count; i++) {
            auto& c = list[i];
            cookieJar.push_back({ c.name, c.domain, c.path, c.site,
                c.expires, c.used, c.size, c.secure, c.httpOnly });
        }
        cookieJarNew = true;
    });
}

extern "C" int webkit_jar_news(void)
{
    return std::exchange(cookieJarNew, false);
}

extern "C" int webkit_jar(unsigned index, struct webkit_cookie* out)
{
    if (index >= cookieJar.size())
        return 0;
    auto& c = cookieJar[index];
    *out = { c.name.c_str(), c.domain.c_str(), c.path.c_str(), c.site.c_str(), c.expires, c.used, c.size, c.secure, c.httpOnly };
    return 1;
}

static void cookiesGone(void*)
{
    cookiesGoing--;
}

static void cookiesGoneAndPagesLetGo(void* context)
{
    cookiesGone(context);
    if (rules.compiling && !--rules.compiling)
        releaseHeld();
}

static std::vector<std::string> linesOf(const char* text)
{
    std::vector<std::string> lines;
    std::istringstream in(text ? text : "");
    for (std::string line; std::getline(in, line);) {
        if (!line.empty())
            lines.push_back(line);
    }
    return lines;
}

static void forgetCookiesOf(const std::vector<std::string>& domains, void (*done)(void*))
{
    std::vector<const char*> list;
    for (auto& domain : domains)
        list.push_back(domain.c_str());
    WKWebsiteDataStoreDeleteCookiesOfKosmos(dataStore(), list.data(), list.size(), nullptr, done);
}

extern "C" void webkit_forget_cookie(const char* name, const char* domain, const char* path)
{
    cookiesGoing++;
    WKWebsiteDataStoreDeleteCookieKosmos(dataStore(), name, domain, path, nullptr, cookiesGone);
}

extern "C" void webkit_forget_cookies(const char* domains)
{
    cookiesGoing++;
    forgetCookiesOf(linesOf(domains), cookiesGone);
}

extern "C" void webkit_forget_cookies_but(const char* sites)
{
    static std::vector<std::string> kept;
    kept = linesOf(sites);
    cookiesGoing++;
    rules.compiling++;
    WKWebsiteDataStoreGetCookiesKosmos(dataStore(), nullptr, [](void*, const WKCookieKosmos* list, size_t count) {
        std::vector<std::string> domains;
        unsigned gone = 0;
        for (size_t i = 0; i < count; i++) {
            if (std::count(kept.begin(), kept.end(), list[i].site))
                continue;
            gone++;
            if (!std::count(domains.begin(), domains.end(), list[i].domain))
                domains.push_back(list[i].domain);
        }
        fprintf(stderr, "webkit: %u of %zu cookies let go\n", gone, count);
        forgetCookiesOf(domains, cookiesGoneAndPagesLetGo);
    });
}

extern "C" int webkit_forgetting(void)
{
    return cookiesGoing;
}

extern "C" int webkit_anyway(int id)
{
    auto* view = views.find(id);
    if (!view || !view->refused || !view->refusedHost[0])
        return 0;
    memcpy(view->anyway, view->refusedHost, sizeof view->anyway);
    view->refused = false;
    fprintf(stderr, "webkit: view %d opens %s anyway, for this tab\n", view->id, view->anyway);
    webkit_load(id, view->refusedAddress);
    return 1;
}

extern "C" int webkit_crash(int id, struct webkit_crash* out)
{
    memset(out, 0, sizeof *out);
    auto* view = views.find(id);
    if (!view || !view->crashed)
        return 0;
    collect();
    out->pid = static_cast<int>(view->crashedPid);
    memcpy(out->address, view->crashedAddress, sizeof out->address);
    if (auto* d = deathOf(view->crashedPid)) {
        out->known = 1;
        out->code = d->code;
        out->faulted = d->death.faulted != 0;
        memcpy(out->fault, d->death.name, sizeof out->fault);
        out->kind = d->death.kind;
        out->thread = d->death.thread;
        out->pc = d->death.pc;
        out->addr = d->death.addr;
        out->sp = d->death.sp;
        out->detail = d->death.detail;
    }
    return 1;
}

extern "C" void webkit_paint(int id, uint32_t* pixels, unsigned width, unsigned height, unsigned pitch,
    int px, int py, int pw, int ph)
{
    auto page = pageOf(id);
    if (!page)
        return;
    auto* view = tracing ? views.find(id) : nullptr;
    auto from = view ? WTF::MonotonicTime::now() : WTF::MonotonicTime();
    WKPagePaintKosmos(page, pixels, width, height, pitch, WKRectMake(px, py, pw, ph));
    if (view) {
        auto now = WTF::MonotonicTime::now();
        frameSeen(view, now);
        view->drawn.add((now - from).milliseconds());
    }
}

extern "C" int webkit_shown(int id, int everything, struct webkit_shown* out)
{
    auto page = pageOf(id);
    WKKosmosShown shown;
    if (!page || !WKPageShowKosmos(page, everything != 0, &shown))
        return 0;
    out->region = shown.region;
    out->width = shown.width;
    out->height = shown.height;
    out->pitch = shown.pitch;
    out->bytes = shown.bytes;
    out->buffer = shown.buffer;
    out->x = shown.x;
    out->y = shown.y;
    out->w = shown.w;
    out->h = shown.h;
    out->generation = shown.generation;
    // What WebKit said changed, as `webkit_damage` would have handed it: the
    // buffer's own damage is what is shown now.
    if (auto* view = views.find(id))
        view->damageX0 = view->damageY0 = view->damageX1 = view->damageY1 = 0;
    return 1;
}

extern "C" int webkit_damage(int id, int* x, int* y, int* w, int* h)
{
    auto* view = views.find(id);
    if (!view || view->damageX1 <= view->damageX0)
        return 0;
    *x = view->damageX0;
    *y = view->damageY0;
    *w = view->damageX1 - view->damageX0;
    *h = view->damageY1 - view->damageY0;
    view->damageX0 = view->damageY0 = view->damageX1 = view->damageY1 = 0;
    return 1;
}

//
// **The pointer**: which buttons are held, as the DOM counts them, and the
// last press, so a second one soon after and close by is a double click -
// WebKit is told how many, it does not count them itself.
//
namespace {

struct Pointer {
    unsigned held = 0;
    int button = -2, x = 0, y = 0, clicks = 0;
    MonotonicTime at;
} pointer;

constexpr Seconds doubleClickTime = 500_ms;
constexpr int doubleClickRoom = 4;

unsigned modifiersOf(unsigned mods)
{
    return (mods & 1 ? kWKKosmosModifierShift : 0) | (mods & 2 ? kWKKosmosModifierAlt : 0)
        | (mods & 4 ? kWKKosmosModifierControl : 0) | (mods & 8 ? kWKKosmosModifierMeta : 0);
}

unsigned heldBit(int button)
{
    return button == WEBKIT_LEFT ? 1 : button == WEBKIT_RIGHT ? 2 : button == WEBKIT_MIDDLE ? 4 : 0;
}

}

extern "C" void webkit_mouse(int id, enum webkit_mouse action, enum webkit_button button, int x, int y, unsigned mods)
{
    auto page = input(views.find(id));
    if (!page)
        return;

    if (action == WEBKIT_PRESS) {
        auto now = MonotonicTime::now();
        bool again = button == pointer.button && now - pointer.at < doubleClickTime
            && abs(x - pointer.x) <= doubleClickRoom && abs(y - pointer.y) <= doubleClickRoom;
        pointer.clicks = again ? pointer.clicks + 1 : 1;
        pointer.button = button;
        pointer.x = x;
        pointer.y = y;
        pointer.at = now;
        pointer.held |= heldBit(button);
        WKPageMouseKosmos(page, kWKKosmosMouseDown, button, pointer.held, x, y, pointer.clicks, modifiersOf(mods));
    } else if (action == WEBKIT_RELEASE) {
        pointer.held &= ~heldBit(button);
        WKPageMouseKosmos(page, kWKKosmosMouseUp, button, pointer.held, x, y, pointer.clicks, modifiersOf(mods));
        if (button == WEBKIT_LEFT)
            askSelection(views.find(id));
    } else {
        // A move with a button held is a drag of that button, as WebKit has it.
        int moving = pointer.held & 1 ? WEBKIT_LEFT : pointer.held & 4 ? WEBKIT_MIDDLE : pointer.held & 2 ? WEBKIT_RIGHT : WEBKIT_NONE;
        WKPageMouseKosmos(page, kWKKosmosMouseMove, moving, pointer.held, x, y, 0, modifiersOf(mods));
    }
}

//
// **The wheel**: a notch is three of WebKit's lines, 40 pixels each, as
// the kit scrolls three rows a notch (`ui.WHEEL_ROWS`). Shift turns it
// sideways, as it does on every desktop.
//
extern "C" void webkit_wheel(int id, int x, int y, int notches, unsigned mods)
{
    auto* view = views.find(id);
    auto page = input(view);
    if (!page || !notches)
        return;
    if (tracing && !view->wheelWaiting) {
        view->wheelAt = WTF::MonotonicTime::now();
        view->wheelWaiting = true;
        view->wheelSliced = false;
    }
    float ticks = notches, pixels = notches * 3 * 40;
    if (mods & 1)
        WKPageWheelKosmos(page, x, y, pixels, 0, ticks, 0, modifiersOf(mods & ~1u));
    else
        WKPageWheelKosmos(page, x, y, 0, pixels, 0, ticks, modifiersOf(mods));
}

//
// **Keys**: `keys.lua`'s numbers as the DOM's names and Windows's codes,
// which are what WebCore's editing commands are keyed by off the Mac -
// Backspace in a text field is virtual key 8, not the character.
//
namespace {

struct Named {
    int code;
    const char* key;
    const char* dom;
    int virtualKey;
};

// The keys that are not characters, by `keys.lua`'s numbers.
const Named namedKeys[] = {
    { -1, "ArrowUp", "ArrowUp", 0x26 }, { -2, "ArrowDown", "ArrowDown", 0x28 },
    { -3, "ArrowRight", "ArrowRight", 0x27 }, { -4, "ArrowLeft", "ArrowLeft", 0x25 },
    { -5, "Home", "Home", 0x24 }, { -6, "End", "End", 0x23 },
    { -7, "PageUp", "PageUp", 0x21 }, { -8, "PageDown", "PageDown", 0x22 },
    { -9, "Insert", "Insert", 0x2d }, { -10, "Delete", "Delete", 0x2e },
};

// Punctuation, unshifted and shifted, with the key it is on.
struct Punctuation {
    char plain, shifted;
    const char* dom;
    int virtualKey;
};

const Punctuation punctuation[] = {
    { ';', ':', "Semicolon", 0xba }, { '=', '+', "Equal", 0xbb }, { ',', '<', "Comma", 0xbc },
    { '-', '_', "Minus", 0xbd }, { '.', '>', "Period", 0xbe }, { '/', '?', "Slash", 0xbf },
    { '`', '~', "Backquote", 0xc0 }, { '[', '{', "BracketLeft", 0xdb }, { '\\', '|', "Backslash", 0xdc },
    { ']', '}', "BracketRight", 0xdd }, { '\'', '"', "Quote", 0xde },
};

const char shiftedDigits[] = ")!@#$%^&*(";

// The punctuation keys' places, ñ's among them: evdev's number, the DOM's
// name for the place and Windows's code.
struct Place {
    int code;
    const char* dom;
    int virtualKey;
};

const Place places[] = {
    { 12, "Minus", 0xbd }, { 13, "Equal", 0xbb }, { 26, "BracketLeft", 0xdb },
    { 27, "BracketRight", 0xdd }, { 39, "Semicolon", 0xba }, { 40, "Quote", 0xde },
    { 41, "Backquote", 0xc0 }, { 43, "Backslash", 0xdc }, { 51, "Comma", 0xbc },
    { 52, "Period", 0xbe }, { 53, "Slash", 0xbf }, { 86, "IntlBackslash", 0xe2 },
};

// The letters and digits by evdev's number, from Escape's, on a US keyboard.
const char placed[] = "..1234567890....QWERTYUIOP....ASDFGHJKL.....ZXCVBNM";

// The DOM's name for the place of evdev's key `code`, and its virtual key,
// which stays the letter typed when there was one. False when the key is not
// in the tables.
bool placeOf(int code, char* dom, int& virtualKey)
{
    bool letter = virtualKey >= 'A' && virtualKey <= 'Z';
    for (auto& at : places) {
        if (at.code == code) {
            strcpy(dom, at.dom);
            virtualKey = letter ? virtualKey : at.virtualKey;
            return true;
        }
    }
    if (code <= 0 || code >= (int)sizeof placed - 1 || placed[code] == '.')
        return false;
    bool digit = placed[code] <= '9';
    strcpy(dom, digit ? "Digit0" : "KeyA");
    dom[digit ? 5 : 3] = placed[code];
    virtualKey = letter ? virtualKey : placed[code];
    return true;
}

// What is told of a key: that it went down, that it came up, or both; and
// where it is and whether Shift is held, when a keyboard made it.
struct Stroke {
    int what;
    int place;
    bool shift;
};

void send(WKPageRef page, Stroke stroke, const char* key, const char* dom, const char* text, int virtualKey, unsigned mods)
{
    if (stroke.what != WEBKIT_KEY_UP)
        WKPageKeyKosmos(page, true, key, dom, text, virtualKey, modifiersOf(mods), stroke.what == WEBKIT_KEY_AGAIN);
    if (stroke.what == WEBKIT_KEY_UP || stroke.what == WEBKIT_KEY_BOTH)
        WKPageKeyKosmos(page, false, key, dom, nullptr, virtualKey, modifiersOf(mods), false);
}

}

static int keyInto(int id, int c, Stroke stroke)
{
    auto page = input(views.find(id));
    if (!page)
        return 0;

    // `keys.parts`: the key, and its modifiers in steps of 2^21 below it -
    // past every code point since `docs/keys.md` K3, when a character
    // stopped being a byte.
    unsigned mods = (unsigned)((0x10ffff - c) / 0x200000);
    int key = c + 0x200000 * (int)mods;

    for (auto& named : namedKeys) {
        if (named.code == key) {
            send(page, stroke, named.key, named.dom, nullptr, named.virtualKey, mods);
            return 1;
        }
    }
    if (key <= -11 && key >= -22) {
        char name[4] = { 'F', 0, 0, 0 };
        int n = -10 - key;
        if (n >= 10) {
            name[1] = '1';
            name[2] = (char)('0' + n - 10);
        } else
            name[1] = (char)('0' + n);
        send(page, stroke, name, name, nullptr, 0x6f + n, mods);
        return 1;
    }
    if (key < 0 || key > 0x10ffff || (key >= 0xd800 && key <= 0xdfff))
        return 0;

    switch (key) {
    case 8: case 127:
        send(page, stroke, "Backspace", "Backspace", nullptr, 0x08, mods);
        return 1;
    case 9:
        send(page, stroke, "Tab", "Tab", "\t", 0x09, mods);
        return 1;
    case 10: case 13:
        send(page, stroke, "Enter", "Enter", "\r", 0x0d, mods);
        return 1;
    case 27:
        send(page, stroke, "Escape", "Escape", nullptr, 0x1b, mods);
        return 1;
    }

    // Control with a letter arrives as the letter's control character.
    if (key >= 1 && key <= 26) {
        char letter[2] = { (char)('a' + key - 1), 0 };
        char dom[5] = { 'K', 'e', 'y', (char)('A' + key - 1), 0 };
        send(page, stroke, letter, dom, nullptr, 'A' + key - 1, mods | 4);
        return 1;
    }
    if (key < 32)
        return 0;

    // A character: what it types, in UTF-8 - any code point, ñ and € and
    // the rest, as the layout made them.
    char text[5] = { 0, 0, 0, 0, 0 };
    if (key < 0x80)
        text[0] = (char)key;
    else if (key < 0x800) {
        text[0] = (char)(0xc0 | (key >> 6));
        text[1] = (char)(0x80 | (key & 0x3f));
    } else if (key < 0x10000) {
        text[0] = (char)(0xe0 | (key >> 12));
        text[1] = (char)(0x80 | ((key >> 6) & 0x3f));
        text[2] = (char)(0x80 | (key & 0x3f));
    } else {
        text[0] = (char)(0xf0 | (key >> 18));
        text[1] = (char)(0x80 | ((key >> 12) & 0x3f));
        text[2] = (char)(0x80 | ((key >> 6) & 0x3f));
        text[3] = (char)(0x80 | (key & 0x3f));
    }

    char dom[16] = "";
    int virtualKey = 0;
    if (key == ' ') {
        strcpy(dom, "Space");
        virtualKey = 0x20;
    } else if ((key >= 'a' && key <= 'z') || (key >= 'A' && key <= 'Z')) {
        int upper = key & ~0x20;
        strcpy(dom, "KeyA");
        dom[3] = (char)upper;
        virtualKey = upper;
        if (key == upper)
            mods |= 1;
    } else if (key >= '0' && key <= '9') {
        strcpy(dom, "Digit0");
        dom[5] = (char)key;
        virtualKey = key;
    } else if (const char* at = key < 0x80 ? strchr(shiftedDigits, key) : nullptr; at && key) {
        strcpy(dom, "Digit0");
        dom[5] = (char)('0' + (at - shiftedDigits));
        virtualKey = dom[5];
        mods |= 1;
    } else {
        for (auto& p : punctuation) {
            if (key == p.plain || key == p.shifted) {
                strcpy(dom, p.dom);
                virtualKey = p.virtualKey;
                if (key == p.shifted)
                    mods |= 1;
                break;
            }
        }
    }
    // From a keyboard, the place and Shift are known, not guessed as above.
    if (placeOf(stroke.place, dom, virtualKey))
        mods = (mods & ~1u) | stroke.shift;
    send(page, stroke, text, dom[0] ? dom : "Unidentified", text, virtualKey, mods);
    return 1;
}

// A key the page took may have changed what is selected - Control-A,
// Shift with an arrow - so the page is asked again.
extern "C" int webkit_key(int id, int c, enum webkit_stroke what, int place, int shift)
{
    int taken = keyInto(id, c, { what, place, shift != 0 });
    if (taken && what != WEBKIT_KEY_UP)
        askSelection(views.find(id));
    return taken;
}

extern "C" void webkit_focus(int id, int focused)
{
    auto* view = views.find(id);
    if (!view)
        return;
    bool toInspector = view->toInspector && view->inspector;
    WKViewSetFocus(view->view, focused && !toInspector);
    if (view->inspector)
        WKViewSetFocus(view->inspector, focused && toInspector);
}

extern "C" void webkit_developer(int on)
{
    WKPreferencesSetDeveloperExtrasEnabled(preferences(true), on);
}

/*
 * **What JetSki's Settings say of every page** (`docs/webkit.html`,
 * *Pages*; `roadmap.md`, S1): scripts on or off for the views that run
 * them - a view made without scripts keeps them off whatever this says -
 * and pictures loaded or not for all of them. One object a kind, so a
 * change reaches every open tab at once, as Settings promises.
 */
extern "C" void webkit_settings(int scripts, int images)
{
    WKPreferencesSetJavaScriptEnabled(preferences(true), scripts);
    WKPreferencesSetLoadsImagesAutomatically(preferences(true), images);
    WKPreferencesSetLoadsImagesAutomatically(preferences(false), images);
}

/*
 * **The zoom, all of a page** (Settings' *Zoom*, Chrome's four): WebKit's
 * page zoom, which scales words, pictures and boxes together, for every
 * view there is and every one made after.
 */
extern "C" void webkit_zoom(int percent)
{
    double before = zoomFactor;
    zoomFactor = percent / 100.0;
    for (auto& view : views.all) {
        // One fitted to its view stays as much smaller.
        view->zoom *= zoomFactor / before;
        WKPageSetPageZoomFactor(view->page, view->zoom);
    }
}

extern "C" void webkit_inspector_files(const char* folder)
{
    WKInspectorSetResourcesKosmos(folder);
    WKInspectorSetViewHandlerKosmos(inspectorView, nullptr);
}

extern "C" void webkit_inspect(int id, int show)
{
    auto* view = views.find(id);
    if (!view || !view->options.scripts)
        return;
    auto inspector = WKPageGetInspector(view->page);
    if (show) {
        WKInspectorShow(inspector);
        WKInspectorAttach(inspector);
    } else
        WKInspectorClose(inspector);
}

extern "C" int webkit_inspecting(int id)
{
    auto* view = views.find(id);
    return view && view->inspector;
}

extern "C" void webkit_inspector_size(unsigned width, unsigned height)
{
    if (!width || !height)
        return;
    views.inspectorWidth = width;
    views.inspectorHeight = height;
    for (auto& view : views.all) {
        if (view->inspector)
            WKViewSetSize(view->inspector, WKSizeMake(width, height));
    }
}

extern "C" void webkit_paint_inspector(int id, uint32_t* pixels, unsigned width, unsigned height, unsigned pitch)
{
    auto* view = views.find(id);
    if (!view || !view->inspector)
        return;
    WKPagePaintKosmos(WKViewGetPage(view->inspector), pixels, width, height, pitch, WKRectMake(0, 0, width, height));
}

extern "C" void webkit_target(int id, int inspector)
{
    if (auto* view = views.find(id))
        view->toInspector = inspector != 0;
}

extern "C" int webkit_private(void)
{
    // The store is chosen with the first view, and kept: too late after it.
    if (!views.all.isEmpty())
        return privately;
    privately = true;
    WKKosmosSetPrivate(true);
    fprintf(stderr, "webkit: a private window - its data in memory, its network process handed no /Home\n");
    return 1;
}

extern "C" void webkit_store_forgets(int on)
{
    WKKosmosSetStoreForgets(on != 0);
}
