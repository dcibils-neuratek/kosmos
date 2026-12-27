/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The clipboard, for the pages of this process.
 *
 * What a page copies is kept here and its text handed to the application,
 * which puts it on the window manager's clipboard. The HTML and the page's
 * own types stay here, and are pasted while the clipboard still holds the
 * same text. A page reads only during WKPagePasteKosmos, and only the page
 * being pasted into.
 */

#include "config.h"
#include "WebPasteboardProxy.h"

#include "Connection.h"
#include "WKAPICast.h"
#include "WKPageKosmos.h"
#include "WebPageProxy.h"
#include "WebProcessProxy.h"
#include <WebCore/PasteboardCustomData.h>
#include <WebCore/PasteboardItemInfo.h>
#include <WebCore/SharedBuffer.h>
#include <wtf/CompletionHandler.h>
#include <wtf/NeverDestroyed.h>
#include <wtf/text/CString.h>

namespace WebKit {
using namespace WebCore;

struct KosmosClipboard {
    String text, markup;
    RefPtr<SharedBuffer> custom;
    std::optional<ProcessIdentifier> reader;    // the process a person is pasting into
    unsigned pastes { 0 };
    int64_t changes { 0 };
    WKClipboardCopiedKosmos copied { nullptr };
    void* context { nullptr };
};

static KosmosClipboard& clipboard()
{
    static NeverDestroyed<KosmosClipboard> held;
    return held;
}

static bool mayRead(WebProcessProxy* process)
{
    return process && clipboard().reader == process->coreProcessIdentifier();
}

void WebPasteboardProxy::typesSafeForDOMToReadAndWrite(IPC::Connection& connection, const String&, const String& origin, std::optional<WebPageProxyIdentifier>, CompletionHandler<void(Vector<String>&&)>&& answer)
{
    Vector<String> types;
    if (mayRead(webProcessProxyForConnection(connection).get())) {
        auto& held = clipboard();
        if (held.custom) {
            auto custom = PasteboardCustomData::fromSharedBuffer(*held.custom);
            if (custom.origin() == origin)
                types = custom.orderedTypes();
        }
        if (!held.text.isEmpty())
            types.appendIfNotContains("text/plain"_s);
        if (!held.markup.isEmpty())
            types.appendIfNotContains("text/html"_s);
    }
    answer(WTF::move(types));
}

void WebPasteboardProxy::writeCustomData(IPC::Connection&, const Vector<PasteboardCustomData>& data, const String&, std::optional<WebPageProxyIdentifier>, CompletionHandler<void(int64_t)>&& answer)
{
    auto& held = clipboard();
    held.text = held.markup = { };
    held.custom = nullptr;
    ++held.changes;

    if (data.size() == 1) {
        data[0].forEachPlatformString([&](auto& type, auto& value) {
            if (type == "text/plain"_s)
                held.text = value;
            else if (type == "text/html"_s)
                held.markup = value;
        });
        held.custom = data[0].createSharedBuffer();
    }
    if (!held.text.isEmpty() && held.copied) {
        auto text = held.text.utf8();
        held.copied(text.data(), text.length(), held.context);
    }
    answer(held.changes);
}

void WebPasteboardProxy::readStringFromPasteboard(IPC::Connection& connection, uint64_t index, const String& type, const String&, std::optional<WebPageProxyIdentifier>, CompletionHandler<void(String&&)>&& answer)
{
    auto& held = clipboard();
    if (index || !mayRead(webProcessProxyForConnection(connection).get()))
        answer({ });
    else if (type == "text/html"_s)
        answer(String { held.markup });
    else
        answer(type.startsWith("text/plain"_s) ? String { held.text } : String { });
}

void WebPasteboardProxy::readBufferFromPasteboard(IPC::Connection& connection, std::optional<uint64_t>, const String& type, const String&, std::optional<WebPageProxyIdentifier>, CompletionHandler<void(RefPtr<SharedBuffer>&&)>&& answer)
{
    bool ours = type == PasteboardCustomData::kosmosType() && mayRead(webProcessProxyForConnection(connection).get());
    answer(ours ? RefPtr { clipboard().custom } : nullptr);
}

void WebPasteboardProxy::getPasteboardItemsCount(IPC::Connection& connection, const String&, std::optional<WebPageProxyIdentifier>, CompletionHandler<void(uint64_t)>&& answer)
{
    answer(mayRead(webProcessProxyForConnection(connection).get()) && !clipboard().text.isEmpty());
}

void WebPasteboardProxy::readURLFromPasteboard(IPC::Connection&, uint64_t, const String&, std::optional<WebPageProxyIdentifier>, CompletionHandler<void(String&& url, String&& title)>&& answer)
{
    answer({ }, { });
}

void WebPasteboardProxy::allPasteboardItemInfo(IPC::Connection&, const String&, int64_t, std::optional<WebPageProxyIdentifier>, CompletionHandler<void(std::optional<Vector<PasteboardItemInfo>>&&)>&& answer)
{
    answer(std::nullopt);
}

void WebPasteboardProxy::informationForItemAtIndex(IPC::Connection&, uint64_t, const String&, int64_t, std::optional<WebPageProxyIdentifier>, CompletionHandler<void(std::optional<PasteboardItemInfo>&&)>&& answer)
{
    answer(std::nullopt);
}

} // namespace WebKit

void WKKosmosOnCopied(WKClipboardCopiedKosmos copied, void* context)
{
    WebKit::clipboard().copied = copied;
    WebKit::clipboard().context = context;
}

void WKPagePasteKosmos(WKPageRef pageRef, const char* text, size_t length)
{
    RefPtr page = WebKit::toImpl(pageRef);
    if (!page->hasRunningProcess())
        return;

    auto& held = WebKit::clipboard();
    auto pasted = String::fromUTF8ReplacingInvalidSequences(std::span { reinterpret_cast<const char8_t*>(text), length });
    if (pasted != held.text) {
        held.text = pasted;
        held.markup = { };
        held.custom = nullptr;
        ++held.changes;
    }
    held.reader = page->legacyMainFrameProcess().coreProcessIdentifier();

    // The last paste begun is the one whose end closes the clipboard.
    page->executeEditCommand("Paste"_s, { }, [paste = ++held.pastes] {
        if (WebKit::clipboard().pastes == paste)
            WebKit::clipboard().reader = std::nullopt;
    });
}
