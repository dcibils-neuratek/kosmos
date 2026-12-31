/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * `WKPagePaintKosmos` (`WKPageKosmos.h`): PlayStation's `WKPagePaint` with
 * a pitch, on Skia alone, and with the background drawn where the drawing
 * area had nothing - PlayStation's draws it only for a colour that cannot
 * be seen.
 *
 * And the pointer, the wheel and keys (`WKPageMouseKosmos` and the rest):
 * WebKit's events made here from numbers, and given to the page through
 * the `NativeWeb*Event` constructors patch 0024 adds for Kosmos.
 */

#include "config.h"
#include "WKPageKosmos.h"

#include "APIData.h"
#include "APIFindClient.h"
#include "APIHTTPCookieStore.h"
#include "APIIconLoadingClient.h"
#include "AuthenticationDecisionListener.h"
#include "DrawingAreaProxyCoordinatedGraphics.h"
#include "KosmosFrameTimes.h"
#include "KosmosLaunch.h"
#include "KosmosStore.h"
#include "KosmosWake.h"
#include "NativeWebKeyboardEvent.h"
#include "NativeWebMouseEvent.h"
#include "NativeWebWheelEvent.h"
#include "WKAPICast.h"
#include "PageLoadState.h"
#include "WebFindOptions.h"
#include "PrintInfo.h"
#include "WebFrameProxy.h"
#include "WebPageMessages.h"
#include "WebPageProxy.h"
#include "WebProcessProxy.h"
#include "WebsiteDataStore.h"
#include <WebCore/CertificateInfo.h>
#include <WebCore/CertificateSummary.h>
#include <WebCore/Color.h>
#include <WebCore/Cookie.h>
#include <WebCore/ImageDecoder.h>
#include <WebCore/PublicSuffixStore.h>
#include <WebCore/Region.h>
#include <WebCore/SharedBuffer.h>
#include <skia/core/SkCanvas.h>
#include <skia/core/SkImage.h>
#include <skia/core/SkStream.h>
#include <skia/core/SkSurface.h>
#include <skia/encode/SkPngEncoder.h>
#include <wtf/HexNumber.h>
#include <wtf/MonotonicTime.h>
#include <wtf/text/MakeString.h>
#include <wtf/text/WTFString.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <openssl/evp.h>
#include <openssl/pem.h>
#include <openssl/x509.h>

static void paintBackground(SkCanvas* canvas, const std::optional<WebCore::Color>& color, const WebCore::IntRect& rect)
{
    SkPaint paint;
    paint.setColor(color ? SkColor(*color) : SK_ColorWHITE);
    canvas->drawRect(SkRect::MakeXYWH(rect.x(), rect.y(), rect.width(), rect.height()), paint);
}

void WKPagePaintKosmos(WKPageRef pageRef, uint32_t* pixels, unsigned width, unsigned height, unsigned pitch, WKRect wkPaintRect)
{
    if (!pixels || !width || !height || pitch < width * 4)
        return;
    auto info = SkImageInfo::MakeN32Premul(width, height, SkColorSpace::MakeSRGB());
    auto surface = SkSurfaces::WrapPixels(info, pixels, pitch, nullptr);
    if (!surface)
        return;
    auto* canvas = surface->getCanvas();
    auto paintRect = WebKit::toIntRect(wkPaintRect);
    paintRect.intersect(WebCore::IntRect(0, 0, width, height));

    RefPtr page = WebKit::toImpl(pageRef);
    auto& backgroundColor = page->backgroundColor();
    if (auto* drawingArea = page->drawingArea()) {
        WebCore::Region unpainted;
        downcast<WebKit::DrawingAreaProxyCoordinatedGraphics>(*drawingArea).paint(canvas, paintRect, unpainted);
        for (const auto& rect : unpainted.rects())
            paintBackground(canvas, backgroundColor, rect);
    } else
        paintBackground(canvas, backgroundColor, paintRect);
}

static OptionSet<WebKit::WebEventModifier> modifiersOf(unsigned bits)
{
    OptionSet<WebKit::WebEventModifier> out;
    if (bits & kWKKosmosModifierShift)
        out.add(WebKit::WebEventModifier::ShiftKey);
    if (bits & kWKKosmosModifierControl)
        out.add(WebKit::WebEventModifier::ControlKey);
    if (bits & kWKKosmosModifierAlt)
        out.add(WebKit::WebEventModifier::AltKey);
    if (bits & kWKKosmosModifierMeta)
        out.add(WebKit::WebEventModifier::MetaKey);
    return out;
}

void WKPageMouseKosmos(WKPageRef pageRef, int type, int button, unsigned buttons, int x, int y, int clicks, unsigned modifiers)
{
    auto eventType = type == kWKKosmosMouseDown ? WebKit::WebEventType::MouseDown
        : type == kWKKosmosMouseUp ? WebKit::WebEventType::MouseUp
        : WebKit::WebEventType::MouseMove;
    auto which = button == 0 ? WebKit::WebMouseEventButton::Left
        : button == 1 ? WebKit::WebMouseEventButton::Middle
        : button == 2 ? WebKit::WebMouseEventButton::Right
        : WebKit::WebMouseEventButton::None;
    WebCore::DoublePoint position(x, y);

    WebKit::WebMouseEvent event({ eventType, modifiersOf(modifiers), MonotonicTime::now() }, which,
        static_cast<unsigned short>(buttons), position, position, 0, 0, 0,
        eventType == WebKit::WebEventType::MouseMove ? 0 : clicks, 0, WebKit::WebEventInputSource::UserDriven);
    WebKit::toImpl(pageRef)->handleMouseEvent(WebKit::NativeWebMouseEvent(event));
}

void WKPageWheelKosmos(WKPageRef pageRef, int x, int y, float dx, float dy, float ticksX, float ticksY, unsigned modifiers)
{
    WebCore::IntPoint position(x, y);

    WebKit::WebWheelEvent event({ WebKit::WebEventType::Wheel, modifiersOf(modifiers), MonotonicTime::now() },
        position, position, WebCore::FloatSize(dx, dy), WebCore::FloatSize(ticksX, ticksY),
        WebKit::WebWheelEvent::Granularity::ScrollByPixelWheelEvent);
    WebKit::toImpl(pageRef)->handleNativeWheelEvent(WebKit::NativeWebWheelEvent(event));
}

void WKPageKeyKosmos(WKPageRef pageRef, bool down, const char* key, const char* code, const char* text, int virtualKey, unsigned modifiers, bool again)
{
    auto keyName = String::fromUTF8(key ? key : "Unidentified");
    auto codeName = String::fromUTF8(code ? code : "Unidentified");
    auto typed = down && text ? String::fromUTF8(text) : String();

    // WebCore's old name for a key: "U+0041" for a character, the DOM's
    // name otherwise, which for the keys WebCore asks about is the same.
    String identifier = keyName;
    if (keyName.length() == 1)
        identifier = makeString("U+"_s, hex(keyName.convertToASCIIUppercase()[0], 4));

    WebKit::WebKeyboardEvent event({ down ? WebKit::WebEventType::KeyDown : WebKit::WebEventType::KeyUp, modifiersOf(modifiers), MonotonicTime::now() },
        typed, typed, keyName, codeName, identifier, virtualKey, virtualKey, 0, again, false, false);
    WebKit::toImpl(pageRef)->handleKeyboardEvent(WebKit::NativeWebKeyboardEvent(event));
}

// A string into a fixed field, cut to fit and always ended.
static void copyInto(const String& string, char* out, size_t room)
{
    auto utf8 = string.utf8();
    size_t length = std::min<size_t>(utf8.length(), room - 1);
    memcpy(out, utf8.data(), length);
    out[length] = '\0';
}

// A name in a certificate as a person reads it: the common name, else the
// organisation, else the whole of it.
static void nameOf(const X509_NAME* name, char* out, size_t room)
{
    for (int nid : { NID_commonName, NID_organizationName }) {
        int index = X509_NAME_get_index_by_NID(name, nid, -1);
        const ASN1_STRING* data = index < 0 ? nullptr : X509_NAME_ENTRY_get_data(X509_NAME_get_entry(name, index));
        unsigned char* utf8 = nullptr;
        int length = data ? ASN1_STRING_to_UTF8(&utf8, data) : -1;
        if (length > 0) {
            size_t n = std::min<size_t>(length, room - 1);
            memcpy(out, utf8, n);
            out[n] = '\0';
            OPENSSL_free(utf8);
            return;
        }
        OPENSSL_free(utf8);
    }
    X509_NAME_oneline(name, out, static_cast<int>(room));
}

static double secondsOf(const ASN1_TIME* time)
{
    struct tm t { };
    return time && ASN1_TIME_to_tm(time, &t) == 1 ? static_cast<double>(timegm(&t)) : 0;
}

bool WKPageGetCertificateKosmos(WKPageRef pageRef, unsigned index, WKCertificateKosmos* out)
{
    memset(out, 0, sizeof *out);
    RefPtr page = WebKit::toImpl(pageRef);
    auto& chain = page->pageLoadState().certificateInfo().certificateChain();
    if (index >= chain.size())
        return false;

    BIO* bio = BIO_new_mem_buf(chain[index].span().data(), static_cast<int>(chain[index].size()));
    X509* certificate = bio ? PEM_read_bio_X509(bio, nullptr, nullptr, nullptr) : nullptr;
    BIO_free(bio);
    if (!certificate)
        return false;

    nameOf(X509_get_subject_name(certificate), out->subject, sizeof out->subject);
    nameOf(X509_get_issuer_name(certificate), out->issuer, sizeof out->issuer);
    out->validFrom = secondsOf(X509_get0_notBefore(certificate));
    out->validUntil = secondsOf(X509_get0_notAfter(certificate));

    unsigned char digest[EVP_MAX_MD_SIZE];
    unsigned length = 0;
    if (X509_digest(certificate, EVP_sha256(), digest, &length)) {
        for (unsigned i = 0; i < length && i < 32; i++)
            snprintf(out->fingerprint + 2 * i, 3, "%02x", digest[i]);
    }
    X509_free(certificate);
    return true;
}

void WKPageCountCookiesKosmos(WKPageRef pageRef, void* context, void (*answered)(void*, unsigned))
{
    RefPtr page = WebKit::toImpl(pageRef);
    Ref store = page->websiteDataStore().cookieStore();
    store->cookiesForURL(URL { page->pageLoadState().activeURL() }, [context, answered](Vector<WebCore::Cookie>&& cookies) {
        answered(context, cookies.size());
    });
}

void WKWebsiteDataStoreGetCookiesKosmos(WKWebsiteDataStoreRef store, void* context,
    void (*answered)(void*, const WKCookieKosmos*, size_t))
{
    Ref cookies = WebKit::toImpl(store)->cookieStore();
    cookies->cookies([context, answered](Vector<WebCore::Cookie>&& all) {
        Vector<WKCookieKosmos> list;
        Vector<CString> words;
        double now = WallTime::now().secondsSinceEpoch().seconds();
        auto word = [&](const String& text) {
            words.append(text.utf8());
            return words.last().data();
        };
        words.reserveInitialCapacity(all.size() * 4);
        for (auto& cookie : all) {
            // The database keeps milliseconds, and 0 for a session's cookie.
            double expires = cookie.session ? 0 : cookie.expires.value_or(0) / 1000;
            if (expires && expires < now)
                continue;
            auto host = cookie.domain.startsWith('.') ? cookie.domain.substring(1) : cookie.domain;
            auto site = WebCore::PublicSuffixStore::singleton().topPrivatelyControlledDomain(host);
            WKCookieKosmos one { };
            one.name = word(cookie.name);
            one.domain = word(cookie.domain);
            one.path = word(cookie.path);
            one.site = word(site.isEmpty() ? host : site);
            one.expires = expires;
            one.used = cookie.created;
            one.size = words[words.size() - 4].length() + cookie.value.utf8().length();
            one.secure = cookie.secure;
            one.httpOnly = cookie.httpOnly;
            list.append(one);
        }
        answered(context, list.span().data(), list.size());
    });
}

void WKWebsiteDataStoreDeleteCookieKosmos(WKWebsiteDataStoreRef store, const char* name, const char* domain,
    const char* path, void* context, void (*deleted)(void*))
{
    WebCore::Cookie cookie;
    cookie.name = String::fromUTF8(name);
    cookie.domain = String::fromUTF8(domain);
    cookie.path = String::fromUTF8(path);
    Ref cookies = WebKit::toImpl(store)->cookieStore();
    cookies->deleteCookie(cookie, [context, deleted] { deleted(context); });
}

void WKWebsiteDataStoreDeleteCookiesOfKosmos(WKWebsiteDataStoreRef store, const char* const* domains, size_t count,
    void* context, void (*deleted)(void*))
{
    Vector<String> list;
    for (size_t i = 0; i < count; i++)
        list.append(String::fromUTF8(domains[i]));
    Ref cookies = WebKit::toImpl(store)->cookieStore();
    cookies->deleteCookiesForHostnames(list, [context, deleted] { deleted(context); });
}

void WKPageGetSecurityKosmos(WKPageRef pageRef, WKSecurityKosmos* out)
{
    memset(out, 0, sizeof *out);
    RefPtr page = WebKit::toImpl(pageRef);
    auto& state = page->pageLoadState();

    out->secureOnly = state.hasOnlySecureContent();
    out->insecureContent = state.committedHasInsecureContent();

    auto& info = state.certificateInfo();
    auto& chain = info.certificateChain();
    out->verificationError = info.verificationError();
    out->chainLength = chain.size();
    if (chain.isEmpty())
        return;

    if (auto summary = info.summary()) {
        copyInto(summary->subject, out->subject, sizeof out->subject);
        out->validFrom = summary->validFrom.seconds();
        out->validUntil = summary->validUntil.seconds();
        // Its DNS names, then its addresses: a server named by an address
        // is held to the second (`run_tls.pki`).
        String names;
        for (const auto* list : { &summary->dnsNames, &summary->ipAddresses }) {
            for (const String& name : *list)
                names = names.isEmpty() ? name : makeString(names, ", "_s, name);
        }
        copyInto(names, out->names, sizeof out->names);
    }

    WKCertificateKosmos own;
    if (WKPageGetCertificateKosmos(pageRef, 0, &own))
        memcpy(out->issuer, own.issuer, sizeof out->issuer);
    copyInto(info.connection(), out->connection, sizeof out->connection);
}

void WKAuthenticationDecisionListenerPerformDefaultHandlingKosmos(WKAuthenticationDecisionListenerRef listener)
{
    protect(WebKit::toImpl(listener))->completeChallenge(WebKit::AuthenticationChallengeDisposition::PerformDefaultHandling);
}

void WKKosmosSetFramesTraced(bool on)
{
    WebKit::kosmosFramesTraced = on;
}

void WKKosmosOnMessages(void (*told)(void))
{
    WebKit::kosmosOnMessages(told);
}

unsigned WKKosmosTakeIncorporated(double* average, double* most, double* fromRing, double* fromRingMost, double* scrolled, double* scrolledMost)
{
    return WebKit::kosmosTakeIncorporated(average, most, fromRing, fromRingMost, scrolled, scrolledMost);
}

bool WKPageShowKosmos(WKPageRef pageRef, bool everything, WKKosmosShown* out)
{
    RefPtr page = WebKit::toImpl(pageRef);
    auto* drawingArea = page->drawingArea();
    if (!drawingArea)
        return false;
    auto* store = downcast<WebKit::DrawingAreaProxyCoordinatedGraphics>(*drawingArea).kosmosBackingStore();
    WebKit::BackingStore::KosmosShown shown;
    if (!store || !store->kosmosShow(shown, everything))
        return false;
    out->region = shown.region;
    out->width = shown.width;
    out->height = shown.height;
    out->pitch = shown.pitch;
    out->bytes = shown.bytes;
    out->buffer = shown.buffer;
    out->x = shown.damage.x();
    out->y = shown.damage.y();
    out->w = shown.damage.width();
    out->h = shown.damage.height();
    out->generation = shown.generation;
    return true;
}

// The kit's memory, as `KosmosStore.h` asks for it: `unsigned long` at the
// C door, `size_t` inside, which are one type on both of Kosmos's machines.
static bool (*storeMake)(unsigned long, void**, long*);
static void (*storeRelease)(void*, unsigned long, long);

static bool makeStore(size_t bytes, void** at, long* region)
{
    return storeMake(bytes, at, region);
}

static void releaseStore(void* at, size_t bytes, long region)
{
    storeRelease(at, bytes, region);
}

void WKKosmosSetStoreMemory(bool (*make)(unsigned long, void**, long*), void (*release)(void*, unsigned long, long))
{
    storeMake = make;
    storeRelease = release;
    WebKit::kosmosOnStoreMemory(make && release ? makeStore : nullptr, make && release ? releaseStore : nullptr);
}

void WKKosmosSetStoreForgets(bool forgets)
{
    WebKit::kosmosStoreForgets = forgets;
}

void WKKosmosSetPrivate(bool privately)
{
    WebKit::kosmosPrivate = privately;
}

void WKKosmosShareFile(const char* path)
{
    WebKit::kosmosShareFile(path);
}

namespace {

class KosmosFindClient final : public API::FindClient {
    WTF_MAKE_TZONE_ALLOCATED_INLINE(KosmosFindClient);
public:
    KosmosFindClient(WKPageFoundKosmos found, void* context)
        : m_found(found)
        , m_context(context)
    {
    }

private:
    void didFindString(WebKit::WebPageProxy* page, const String&, const Vector<WebCore::IntRect>&, uint32_t count, int32_t index, bool wrapped) override
    {
        m_found(WebKit::toAPI(page), count, index, wrapped, m_context);
    }

    void didFailToFindString(WebKit::WebPageProxy* page, const String&) override
    {
        m_found(WebKit::toAPI(page), 0, -1, false, m_context);
    }

    WKPageFoundKosmos m_found;
    void* m_context;
};

}

void WKPageSetFindHandlerKosmos(WKPageRef pageRef, WKPageFoundKosmos found, void* context)
{
    WebKit::toImpl(pageRef)->setFindClient(found ? makeUnique<KosmosFindClient>(found, context) : nullptr);
}

void WKPageFindKosmos(WKPageRef pageRef, const char* words, bool matchCase, bool backwards, unsigned most)
{
    using WebKit::FindOptions;
    OptionSet<FindOptions> options { FindOptions::WrapAround, FindOptions::ShowHighlight,
        FindOptions::ShowFindIndicator, FindOptions::DetermineMatchIndex };
    if (!matchCase)
        options.add(FindOptions::CaseInsensitive);
    if (backwards)
        options.add(FindOptions::Backwards);
    WebKit::toImpl(pageRef)->findString(String::fromUTF8(words), options, most);
}

namespace {

constexpr int iconSide = 64;                    // the most a kept icon measures
constexpr int iconMost = 2048;                  // the most one that came may
constexpr size_t iconBytesMost = 2 * 1024 * 1024;

// An icon's bytes decoded, made to fit iconSide without growing, and
// written as a PNG. Returns nullptr for bytes that are no picture.
sk_sp<SkData> iconPNG(std::span<const uint8_t> bytes)
{
    if (bytes.empty() || bytes.size() > iconBytesMost)
        return nullptr;
    Ref data = WebCore::SharedBuffer::create(bytes);
    RefPtr decoder = WebCore::ImageDecoder::create(data.get(), String(), WebCore::AlphaOption::Premultiplied,
        WebCore::GammaAndColorProfileOption::Ignored);
    if (!decoder)
        return nullptr;
    decoder->setData(data.get(), true);
    if (!decoder->isSizeAvailable())
        return nullptr;

    // An ICO holds several sizes: the largest.
    size_t best = 0;
    int bestSide = 0;
    for (size_t i = 0; i < decoder->frameCount(); i++) {
        auto size = decoder->frameSizeAtIndex(i, WebCore::SubsamplingLevel::Default);
        if (size.width() > bestSide && size.width() <= iconMost && size.height() > 0 && size.height() <= iconMost) {
            best = i;
            bestSide = size.width();
        }
    }
    if (!bestSide)
        return nullptr;
    auto image = decoder->createFrameImageAtIndex(best);
    if (!image)
        return nullptr;

    float scale = std::min(1.0f, static_cast<float>(iconSide) / std::max(image->width(), image->height()));
    int width = std::max(1, static_cast<int>(image->width() * scale + 0.5f));
    int height = std::max(1, static_cast<int>(image->height() * scale + 0.5f));
    auto surface = SkSurfaces::Raster(SkImageInfo::MakeN32Premul(width, height, SkColorSpace::MakeSRGB()));
    if (!surface)
        return nullptr;
    if (auto smaller = image->withDefaultMipmaps())
        image = smaller;
    surface->getCanvas()->drawImageRect(image, SkRect::MakeWH(width, height),
        SkSamplingOptions(SkFilterMode::kLinear, SkMipmapMode::kLinear));

    SkPixmap pixels;
    SkDynamicMemoryWStream png;
    if (!surface->peekPixels(&pixels) || !SkPngEncoder::Encode(&png, pixels, { }))
        return nullptr;
    return png.detachAsData();
}

class KosmosIconClient final : public API::IconLoadingClient {
    WTF_MAKE_TZONE_ALLOCATED_INLINE(KosmosIconClient);
public:
    KosmosIconClient(WKPageRef page, WKPageIconOfferedKosmos offered, WKPageIconLoadedKosmos loaded, void* context)
        : m_page(page)
        , m_offered(offered)
        , m_loaded(loaded)
        , m_context(context)
    {
    }

    ~KosmosIconClient()
    {
        answer(false);
    }

    void answer(bool load)
    {
        if (!m_decide)
            return;
        HashSet<WebKit::CallbackID> chosen;
        if (load)
            chosen.add(m_best);
        std::exchange(m_decide, nullptr)(WTF::move(chosen));
    }

private:
    using Decide = CompletionHandler<void(HashSet<WebKit::CallbackID>&&)>;

    static bool isSVG(const WebCore::LinkIcon& icon)
    {
        return icon.mimeType.containsIgnoringASCIICase("svg"_s) || icon.url.path().endsWithIgnoringASCIICase(".svg"_s);
    }

    // A touch icon before a favicon, and the larger of two alike.
    static unsigned worth(const WebCore::LinkIcon& icon)
    {
        bool favicon = icon.type == WebCore::LinkIconType::Favicon;
        return (favicon ? 0 : 100000) + std::min(icon.size.value_or(favicon ? 16 : 180), 99999u);
    }

    void getLoadDecisionForIcons(const HashMap<WebKit::CallbackID, WebCore::LinkIcon>& icons, Decide&& decide) override
    {
        answer(false);
        const WebCore::LinkIcon* best = nullptr;
        for (auto& [id, icon] : icons) {
            if (isSVG(icon) || (best && worth(icon) <= worth(*best)))
                continue;
            best = &icon;
            m_best = id;
        }
        if (!best)
            return decide({ });
        m_decide = WTF::move(decide);
        m_offered(m_page, WebKit::toImpl(m_page)->pageLoadState().activeURL().string().utf8().data(), m_context);
    }

    void iconLoaded(const WebKit::CallbackID&, const WebCore::LinkIcon&, API::Data* data) override
    {
        auto png = data ? iconPNG(data->span()) : nullptr;
        m_loaded(m_page, png ? static_cast<const unsigned char*>(png->data()) : nullptr, png ? png->size() : 0, m_context);
    }

    WKPageRef m_page;
    WKPageIconOfferedKosmos m_offered;
    WKPageIconLoadedKosmos m_loaded;
    void* m_context;
    Decide m_decide;
    WebKit::CallbackID m_best;
};

}

void WKPageSetIconHandlerKosmos(WKPageRef pageRef, WKPageIconOfferedKosmos offered, WKPageIconLoadedKosmos loaded, void* context)
{
    WebKit::toImpl(pageRef)->setIconLoadingClient(makeUnique<KosmosIconClient>(pageRef, offered, loaded, context));
}

// Only for a page WKPageSetIconHandlerKosmos was called on, not yet closed.
void WKPageAnswerIconKosmos(WKPageRef pageRef, bool load)
{
    static_cast<KosmosIconClient&>(WebKit::toImpl(pageRef)->iconLoadingClient()).answer(load);
}

void WKPagePrintKosmos(WKPageRef pageRef, const WKKosmosPrint* how, WKPagePrintedKosmos printed, void* context)
{
    RefPtr page = WebKit::toImpl(pageRef);
    RefPtr frame = page->mainFrame();
    if (!frame || !page->hasRunningProcess()) {
        printed(nullptr, 0, 0, context);
        return;
    }
    float margin = how->margin;
    WebKit::PrintInfo info(1, how->width - 2 * margin, how->height - 2 * margin, { margin, margin, margin, margin });

    Ref process = page->legacyMainFrameProcess();
    process->sendWithAsyncReply(Messages::WebPage::DrawPagesKosmos(frame->frameID(), info, how->backgrounds, how->words, String::fromUTF8(how->date), how->first, how->count),
        [printed, context](RefPtr<WebCore::SharedBuffer>&& data, uint32_t pages) {
            auto bytes = data ? data->span() : std::span<const uint8_t> { };
            printed(bytes.data(), bytes.size(), pages, context);
        }, page->webPageIDInMainFrameProcess());
}
