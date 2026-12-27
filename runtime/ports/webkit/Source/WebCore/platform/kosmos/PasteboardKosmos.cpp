/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The pasteboard of a page. The clipboard is the window manager's, and only
 * the UI process reaches it, so every read and write here is asked of the UI
 * process (WebPasteboardProxyKosmos.cpp). A write is text and HTML with the
 * page's origin; a read answers only while a person is pasting.
 */

#include "config.h"
#include "Pasteboard.h"

#include "CommonAtomStrings.h"
#include "PasteboardContext.h"
#include "PasteboardCustomData.h"
#include "PasteboardStrategy.h"
#include "PlatformStrategies.h"
#include "SharedBuffer.h"

namespace WebCore {

static PasteboardStrategy& strategy()
{
    return *platformStrategies()->pasteboardStrategy();
}

Pasteboard::Pasteboard(std::unique_ptr<PasteboardContext>&& context)
    : m_context(WTF::move(context))
{
}

std::unique_ptr<Pasteboard> Pasteboard::createForCopyAndPaste(std::unique_ptr<PasteboardContext>&& context)
{
    return makeUnique<Pasteboard>(WTF::move(context));
}

bool Pasteboard::hasData()
{
    return strategy().getPasteboardItemsCount(name(), context()) > 0;
}

Vector<String> Pasteboard::typesSafeForBindings(const String& origin)
{
    return strategy().typesSafeForDOMToReadAndWrite(name(), origin, context());
}

Vector<String> Pasteboard::typesForLegacyUnsafeBindings()
{
    return strategy().typesSafeForDOMToReadAndWrite(name(), { }, context());
}

// What a page wrote with types of its own, and the origin that wrote it.
static PasteboardCustomData customDataOf(Pasteboard& pasteboard)
{
    auto buffer = pasteboard.readBuffer(std::nullopt, PasteboardCustomData::kosmosType());
    return buffer ? PasteboardCustomData::fromSharedBuffer(*buffer) : PasteboardCustomData();
}

String Pasteboard::readOrigin()
{
    return customDataOf(*this).origin();
}

String Pasteboard::readString(const String& type)
{
    return readString(0, type);
}

String Pasteboard::readStringInCustomData(const String& type)
{
    return customDataOf(*this).readStringInCustomData(type);
}

void Pasteboard::writeCustomData(const Vector<PasteboardCustomData>& data)
{
    strategy().writeCustomData(data, name(), context());
}

void Pasteboard::writeString(const String& type, const String& value)
{
    PasteboardCustomData data;
    data.writeString(type, value);
    writeCustomData({ data });
}

void Pasteboard::clear()
{
    writeCustomData({ });
}

void Pasteboard::clear(const String&)
{
    clear();
}

void Pasteboard::read(PasteboardPlainText& plain, PlainTextURLReadingPolicy, std::optional<size_t>)
{
    plain.text = readString(textPlainContentTypeAtom());
}

void Pasteboard::read(PasteboardWebContentReader& reader, WebContentReadingPolicy policy, std::optional<size_t>)
{
    reader.setContentOrigin(readOrigin());

    auto markup = readString(textHTMLContentTypeAtom());
    if (!markup.isEmpty() && reader.readHTML(markup))
        return;
    if (policy == WebContentReadingPolicy::OnlyRichTextTypes)
        return;

    auto text = readString(textPlainContentTypeAtom());
    if (!text.isEmpty())
        reader.readPlainText(text);
}

void Pasteboard::read(PasteboardFileReader&, std::optional<size_t>) { }

void Pasteboard::write(const PasteboardWebContent& content)
{
    PasteboardCustomData data;
    data.setOrigin(content.contentOrigin);
    data.writeString(textPlainContentTypeAtom(), content.text);
    data.writeString(textHTMLContentTypeAtom(), content.markup);
    writeCustomData({ data });
}

void Pasteboard::write(const PasteboardURL& url)
{
    writeString(textPlainContentTypeAtom(), url.url.string());
}

// A picture is copied as its address; its pixels are not.
void Pasteboard::write(const PasteboardImage& image)
{
    write(image.url);
}

void Pasteboard::writeMarkup(const String& markup)
{
    writeString(textHTMLContentTypeAtom(), markup);
}

void Pasteboard::writePlainText(const String& text, SmartReplaceOption)
{
    writeString(textPlainContentTypeAtom(), text);
}

void Pasteboard::write(const Color&) { }
void Pasteboard::write(const PasteboardBuffer&) { }
void Pasteboard::writeTrustworthyWebURLsPboardType(const PasteboardURL&) { }

Pasteboard::FileContentState Pasteboard::fileContentState()
{
    return FileContentState::NoFileOrImageData;
}

bool Pasteboard::canSmartReplace()
{
    return false;
}

} // namespace WebCore
