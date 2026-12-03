#!/usr/bin/env python3
#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
"""Made-up DOCX files in the shapes Word, Pages and LibreOffice write them,
for `tools/test_docxread.lua` (`docs/write.md` R3, `docs/office.md` O7).

    python3 tools/fixtures/docx/make.py OUT_DIR

Each document is written here by hand as its XML parts and zipped - stored,
not deflated, so the Mac's test reads it through `zip.lua` without the
Compression Kit. Nothing in them is anybody's: the words are invented, and
the one picture is a red pixel made below.

What each one carries is what that program does differently, because that
is what a reader has to forgive:

- **word.docx** - Word 365: theme fonts, docDefaults, `Normal` as the
  default style and lower-case built-in names (`heading 1`), rsids
  everywhere, a tracked insertion and deletion, a DATE field with its last
  result, a floating picture, a text box in `mc:AlternateContent` with a
  VML fallback, a footnote, a content control, a comment, a hyperlink, a
  table with a repeated header row, a page break, Letter paper, and a
  footer whose page number is a complex field.
- **pages.docx** - Pages: faces by name (Helvetica Neue), a style called
  Body that is not the default, `fldSimple` for the page number, an inline
  picture, A4, a bulleted list - and its main namespace under a prefix of
  its own (`ns0:`), as some writers do, which a reader must not care about.
- **libreoffice.docx** - LibreOffice: a chain of three styles (Heading 1 on
  Heading on Normal), Spanish as the document's language, a link as a
  HYPERLINK field, a numbered list with a second level, a table with cells
  merged across and down, a VML text box, and A4 landscape.
"""

import os
import struct
import sys
import zipfile
import zlib

W = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
R = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
WP = "http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
A = "http://schemas.openxmlformats.org/drawingml/2006/main"
PIC = "http://schemas.openxmlformats.org/drawingml/2006/picture"
MC = "http://schemas.openxmlformats.org/markup-compatibility/2006"
WPS = "http://schemas.microsoft.com/office/word/2010/wordprocessingShape"
V = "urn:schemas-microsoft-com:vml"
REL = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"
CT = "application/vnd.openxmlformats-officedocument.wordprocessingml"
HEAD = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'


def png_pixel():
    """One red pixel, as a PNG."""
    def chunk(kind, data):
        body = kind + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body))
    raw = b"\x00\xff\x00\x00"
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


def types(extra):
    out = [HEAD, '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">',
           '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>',
           '<Default Extension="xml" ContentType="application/xml"/>',
           '<Default Extension="png" ContentType="image/png"/>',
           '<Override PartName="/word/document.xml" ContentType="%s.document.main+xml"/>' % CT]
    for part, kind in extra:
        out.append('<Override PartName="/word/%s" ContentType="%s.%s+xml"/>' % (part, CT, kind))
    out.append("</Types>")
    return "".join(out)


def rels(items):
    out = [HEAD, '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">']
    for rid, kind, target, *ext in items:
        out.append('<Relationship Id="%s" Type="%s%s" Target="%s"%s/>'
                   % (rid, REL, kind, target, ' TargetMode="External"' if ext else ""))
    out.append("</Relationships>")
    return "".join(out)


PACKAGE_RELS = rels([("rId1", "officeDocument", "word/document.xml")])


def write(path, parts):
    with zipfile.ZipFile(path, "w", zipfile.ZIP_STORED) as z:
        for name, data in parts:
            z.writestr(name, data if isinstance(data, bytes) else data.encode("utf-8"))


# --------------------------------------------------------------------------
# Word
# --------------------------------------------------------------------------

def word(out):
    ns = ('xmlns:w="%s" xmlns:r="%s" xmlns:wp="%s" xmlns:a="%s" xmlns:pic="%s" '
          'xmlns:mc="%s" xmlns:wps="%s" xmlns:v="%s" '
          'xmlns:w14="http://schemas.microsoft.com/office/word/2010/wordml" mc:Ignorable="w14"'
          % (W, R, WP, A, PIC, MC, WPS, V))
    rs = 'w:rsidR="00A1B2C3" w:rsidRDefault="00A1B2C3" w:rsidP="00D4E5F6"'

    def p(body, ppr=""):
        return '<w:p %s>%s%s</w:p>' % (rs, "<w:pPr>%s</w:pPr>" % ppr if ppr else "", body)

    def r(text, rpr=""):
        return '<w:r w:rsidRPr="00A1B2C3">%s<w:t xml:space="preserve">%s</w:t></w:r>' % (
            "<w:rPr>%s</w:rPr>" % rpr if rpr else "", text)

    floating = (
        '<w:r><w:drawing><wp:anchor distT="0" distB="0" distL="114300" distR="114300" '
        'simplePos="0" relativeHeight="251659264" behindDoc="0" locked="0" layoutInCell="1" '
        'allowOverlap="1"><wp:simplePos x="0" y="0"/><wp:positionH relativeFrom="column">'
        '<wp:posOffset>0</wp:posOffset></wp:positionH><wp:positionV relativeFrom="paragraph">'
        '<wp:posOffset>0</wp:posOffset></wp:positionV><wp:extent cx="720000" cy="360000"/>'
        '<wp:wrapSquare wrapText="bothSides"/><wp:docPr id="1" name="Picture 1"/>'
        '<a:graphic><a:graphicData uri="%s"><pic:pic><pic:nvPicPr><pic:cNvPr id="0" name="red.png"/>'
        '<pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed="rIdPic"/></pic:blipFill>'
        '<pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="720000" cy="360000"/></a:xfrm>'
        '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData>'
        '</a:graphic></wp:anchor></w:drawing></w:r>' % PIC)

    textbox = (
        '<w:r><mc:AlternateContent><mc:Choice Requires="wps"><w:drawing>'
        '<wp:anchor distT="0" distB="0" distL="0" distR="0" simplePos="0" relativeHeight="2" '
        'behindDoc="0" locked="0" layoutInCell="1" allowOverlap="1"><wp:simplePos x="0" y="0"/>'
        '<wp:positionH relativeFrom="page"><wp:posOffset>900000</wp:posOffset></wp:positionH>'
        '<wp:positionV relativeFrom="page"><wp:posOffset>900000</wp:posOffset></wp:positionV>'
        '<wp:extent cx="1800000" cy="540000"/><wp:wrapNone/><wp:docPr id="2" name="Text Box 2"/>'
        '<a:graphic><a:graphicData uri="%s"><wps:wsp><wps:cNvSpPr txBox="1"/><wps:spPr>'
        '<a:xfrm><a:off x="0" y="0"/><a:ext cx="1800000" cy="540000"/></a:xfrm>'
        '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom><a:solidFill><a:srgbClr val="FFF2CC"/>'
        '</a:solidFill></wps:spPr><wps:txbx><w:txbxContent>%s</w:txbxContent></wps:txbx>'
        '<wps:bodyPr/></wps:wsp></a:graphicData></a:graphic></wp:anchor></w:drawing></mc:Choice>'
        '<mc:Fallback><w:pict><v:shape style="width:141.75pt;height:42.5pt"><v:textbox>'
        '<w:txbxContent>%s</w:txbxContent></v:textbox></v:shape></w:pict></mc:Fallback>'
        '</mc:AlternateContent></w:r>'
        % (WPS, p(r("Boxed aside")), p(r("Fallback words that must not appear"))))

    date_field = ('<w:r><w:fldChar w:fldCharType="begin"/></w:r>'
                  '<w:r><w:instrText xml:space="preserve"> DATE \\@ "d MMMM yyyy" </w:instrText></w:r>'
                  '<w:r><w:fldChar w:fldCharType="separate"/></w:r>'
                  + r("3 December 2026") +
                  '<w:r><w:fldChar w:fldCharType="end"/></w:r>')

    cell = lambda text, bold=False: (
        '<w:tc><w:tcPr><w:tcW w:w="4675" w:type="dxa"/></w:tcPr>%s</w:tc>'
        % p(r(text, "<w:b/>" if bold else "")))

    table = ('<w:tbl><w:tblPr><w:tblStyle w:val="TableGrid"/><w:tblW w:w="0" w:type="auto"/>'
             '<w:tblLook w:val="04A0"/></w:tblPr><w:tblGrid><w:gridCol w:w="4675"/>'
             '<w:gridCol w:w="4675"/></w:tblGrid>'
             '<w:tr><w:trPr><w:tblHeader/></w:trPr>%s%s</w:tr>'
             '<w:tr>%s%s</w:tr></w:tbl>'
             % (cell("Crater", True), cell("Depth", True), cell("Tycho"), cell("4.8 km")))

    body = "".join([
        p(r("A Field Report"), '<w:pStyle w:val="Title"/>'),
        p('<w:sdt><w:sdtPr><w:rPr><w:b/></w:rPr><w:alias w:val="Author"/></w:sdtPr>'
          '<w:sdtContent>' + r("Written by the survey team") + '</w:sdtContent></w:sdt>'),
        p(r("Survey", "") , '<w:pStyle w:val="Heading1"/>'),
        p(r("The ridge was ") + r("steeper", "<w:b/><w:i/>") + r(" than the maps said")
          + '<w:ins w:id="1" w:author="Ana" w:date="2026-11-30T10:00:00Z">' + r(" by far") + '</w:ins>'
          + '<w:del w:id="2" w:author="Ana" w:date="2026-11-30T10:01:00Z"><w:r><w:delText>'
          ' and nobody knew</w:delText></w:r></w:del>' + r(".")
          + '<w:r><w:footnoteReference w:id="1"/></w:r>'),
        p(r("Recorded on ") + date_field + r(" in ")
          + '<w:hyperlink r:id="rIdLink" w:history="1">'
          + r("the log", '<w:rStyle w:val="Hyperlink"/>') + '</w:hyperlink>' + r(".")),
        p('<w:commentRangeStart w:id="0"/>' + r("Check the second camp")
          + '<w:commentRangeEnd w:id="0"/><w:r><w:commentReference w:id="0"/></w:r>'
          + floating),
        p(r("Pack the ropes"), '<w:pStyle w:val="ListParagraph"/><w:numPr><w:ilvl w:val="0"/>'
          '<w:numId w:val="1"/></w:numPr>'),
        p(r("Pack the lamps"), '<w:pStyle w:val="ListParagraph"/><w:numPr><w:ilvl w:val="0"/>'
          '<w:numId w:val="1"/></w:numPr>'),
        table,
        p(r("Red ink", '<w:color w:val="C00000"/><w:sz w:val="28"/><w:u w:val="single"/>')
          + r(" and a box") + textbox),
        p('<w:r><w:br w:type="page"/></w:r>'),
        p(r("After the break"), '<w:jc w:val="center"/>'),
        '<w:sectPr %s><w:headerReference w:type="default" r:id="rIdHeader"/>'
        '<w:footerReference w:type="default" r:id="rIdFooter"/>'
        '<w:pgSz w:w="12240" w:h="15840"/>'
        '<w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="708" '
        'w:footer="708" w:gutter="0"/><w:cols w:space="708"/><w:docGrid w:linePitch="360"/>'
        '</w:sectPr>' % 'w:rsidR="00A1B2C3"',
    ])

    document = HEAD + '<w:document %s><w:body>%s</w:body></w:document>' % (ns, body)

    styles = (HEAD + '<w:styles xmlns:w="%s" xmlns:mc="%s" mc:Ignorable="w14">' % (W, MC) +
              '<w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:asciiTheme="minorHAnsi" '
              'w:hAnsiTheme="minorHAnsi" w:eastAsiaTheme="minorEastAsia" w:cstheme="minorBidi"/>'
              '<w:kern w:val="2"/><w:sz w:val="24"/><w:szCs w:val="24"/><w:lang w:val="en-US" '
              'w:eastAsia="ja-JP" w:bidi="ar-SA"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr>'
              '<w:spacing w:after="160" w:line="278" w:lineRule="auto"/></w:pPr></w:pPrDefault>'
              '</w:docDefaults><w:latentStyles w:defLockedState="0" w:defUIPriority="99">'
              '<w:lsdException w:name="Normal" w:uiPriority="0" w:qFormat="1"/></w:latentStyles>'
              '<w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/>'
              '<w:qFormat/></w:style>'
              '<w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/>'
              '<w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:link w:val="Heading1Char"/>'
              '<w:uiPriority w:val="9"/><w:qFormat/><w:pPr><w:keepNext/><w:keepLines/>'
              '<w:spacing w:before="360" w:after="80"/><w:outlineLvl w:val="0"/></w:pPr><w:rPr>'
              '<w:rFonts w:asciiTheme="majorHAnsi" w:hAnsiTheme="majorHAnsi"/>'
              '<w:color w:val="0F4761"/><w:sz w:val="40"/></w:rPr></w:style>'
              '<w:style w:type="paragraph" w:styleId="Title"><w:name w:val="Title"/>'
              '<w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/><w:pPr>'
              '<w:spacing w:after="80" w:line="240" w:lineRule="auto"/><w:contextualSpacing/></w:pPr>'
              '<w:rPr><w:rFonts w:asciiTheme="majorHAnsi" w:hAnsiTheme="majorHAnsi"/>'
              '<w:spacing w:val="-10"/><w:kern w:val="28"/><w:sz w:val="56"/></w:rPr></w:style>'
              '<w:style w:type="paragraph" w:styleId="ListParagraph"><w:name w:val="List Paragraph"/>'
              '<w:basedOn w:val="Normal"/><w:qFormat/><w:pPr><w:ind w:left="720"/>'
              '<w:contextualSpacing/></w:pPr></w:style>'
              '<w:style w:type="paragraph" w:styleId="Footer"><w:name w:val="footer"/>'
              '<w:basedOn w:val="Normal"/><w:pPr><w:spacing w:after="0"/></w:pPr></w:style>'
              '<w:style w:type="character" w:default="1" w:styleId="DefaultParagraphFont">'
              '<w:name w:val="Default Paragraph Font"/></w:style>'
              '<w:style w:type="character" w:styleId="Hyperlink"><w:name w:val="Hyperlink"/>'
              '<w:basedOn w:val="DefaultParagraphFont"/><w:rPr><w:color w:val="467886"/>'
              '<w:u w:val="single"/></w:rPr></w:style>'
              '<w:style w:type="table" w:default="1" w:styleId="TableNormal"><w:name w:val="Normal Table"/>'
              '<w:tblPr><w:tblCellMar><w:top w:w="0" w:type="dxa"/></w:tblCellMar></w:tblPr></w:style>'
              '</w:styles>')

    theme = (HEAD + '<a:theme xmlns:a="%s" name="Office Theme"><a:themeElements>'
             '<a:fontScheme name="Office"><a:majorFont><a:latin typeface="Aptos Display"/>'
             '<a:ea typeface=""/></a:majorFont><a:minorFont><a:latin typeface="Aptos"/>'
             '<a:ea typeface=""/></a:minorFont></a:fontScheme></a:themeElements></a:theme>' % A)

    numbering = (HEAD + '<w:numbering xmlns:w="%s"><w:abstractNum w:abstractNumId="0">'
                 '<w:multiLevelType w:val="hybridMultilevel"/><w:lvl w:ilvl="0"><w:start w:val="1"/>'
                 '<w:numFmt w:val="bullet"/><w:lvlText w:val=""/><w:lvlJc w:val="left"/>'
                 '<w:pPr><w:ind w:left="720" w:hanging="360"/></w:pPr><w:rPr>'
                 '<w:rFonts w:ascii="Symbol" w:hAnsi="Symbol" w:hint="default"/></w:rPr></w:lvl>'
                 '</w:abstractNum><w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num>'
                 '</w:numbering>' % W)

    settings = (HEAD + '<w:settings xmlns:w="%s"><w:zoom w:percent="100"/>'
                '<w:proofState w:spelling="clean"/><w:defaultTabStop w:val="720"/>'
                '<w:characterSpacingControl w:val="doNotCompress"/><w:rsids>'
                '<w:rsidRoot w:val="00A1B2C3"/></w:rsids></w:settings>' % W)

    comments = (HEAD + '<w:comments xmlns:w="%s"><w:comment w:id="0" w:author="Ana" '
                'w:date="2026-11-30T10:02:00Z" w:initials="A"><w:p><w:r><w:annotationRef/></w:r>'
                '<w:r><w:t>Which camp is second?</w:t></w:r></w:p></w:comment></w:comments>' % W)

    footnotes = (HEAD + '<w:footnotes xmlns:w="%s"><w:footnote w:id="1"><w:p><w:r>'
                 '<w:t>Measured twice.</w:t></w:r></w:p></w:footnote></w:footnotes>' % W)

    header = (HEAD + '<w:hdr xmlns:w="%s"><w:p><w:pPr><w:pStyle w:val="Header"/></w:pPr>'
              '<w:r><w:t>Expedition notes</w:t></w:r></w:p></w:hdr>' % W)

    footer = (HEAD + '<w:ftr xmlns:w="%s"><w:p><w:pPr><w:pStyle w:val="Footer"/>'
              '<w:jc w:val="center"/></w:pPr><w:r><w:fldChar w:fldCharType="begin"/></w:r>'
              '<w:r><w:instrText xml:space="preserve"> PAGE   \\* MERGEFORMAT </w:instrText></w:r>'
              '<w:r><w:fldChar w:fldCharType="separate"/></w:r><w:r><w:t>1</w:t></w:r>'
              '<w:r><w:fldChar w:fldCharType="end"/></w:r></w:p></w:ftr>' % W)

    write(os.path.join(out, "word.docx"), [
        ("[Content_Types].xml", types([("styles.xml", "styles"), ("numbering.xml", "numbering"),
                                       ("settings.xml", "settings"), ("comments.xml", "comments"),
                                       ("footnotes.xml", "footnotes"), ("header1.xml", "header"),
                                       ("footer1.xml", "footer")])),
        ("_rels/.rels", PACKAGE_RELS),
        ("word/_rels/document.xml.rels", rels([
            ("rId1", "styles", "styles.xml"), ("rId2", "numbering", "numbering.xml"),
            ("rId3", "settings", "settings.xml"), ("rId4", "theme", "theme/theme1.xml"),
            ("rId5", "comments", "comments.xml"), ("rId6", "footnotes", "footnotes.xml"),
            ("rIdHeader", "header", "header1.xml"), ("rIdFooter", "footer", "footer1.xml"),
            ("rIdPic", "image", "media/image1.png"),
            ("rIdLink", "hyperlink", "https://example.com/log", "External")])),
        ("word/document.xml", document), ("word/styles.xml", styles),
        ("word/theme/theme1.xml", theme), ("word/numbering.xml", numbering),
        ("word/settings.xml", settings), ("word/comments.xml", comments),
        ("word/footnotes.xml", footnotes), ("word/header1.xml", header),
        ("word/footer1.xml", footer), ("word/media/image1.png", png_pixel()),
    ])


# --------------------------------------------------------------------------
# Pages
# --------------------------------------------------------------------------

def pages(out):
    ns = 'xmlns:ns0="%s" xmlns:r="%s" xmlns:wp="%s" xmlns:a="%s" xmlns:pic="%s"' % (W, R, WP, A, PIC)

    def p(body, ppr=""):
        return '<ns0:p>%s%s</ns0:p>' % ("<ns0:pPr>%s</ns0:pPr>" % ppr if ppr else "", body)

    def r(text, rpr=""):
        return '<ns0:r>%s<ns0:t xml:space="preserve">%s</ns0:t></ns0:r>' % (
            "<ns0:rPr>%s</ns0:rPr>" % rpr if rpr else "", text)

    inline = ('<ns0:r><ns0:drawing><wp:inline><wp:extent cx="1080000" cy="1080000"/>'
              '<wp:docPr id="1" name="pixel.png"/><a:graphic><a:graphicData uri="%s"><pic:pic>'
              '<pic:nvPicPr><pic:cNvPr id="1" name="pixel.png"/><pic:cNvPicPr/></pic:nvPicPr>'
              '<pic:blipFill><a:blip r:embed="rId9"/></pic:blipFill><pic:spPr/></pic:pic>'
              '</a:graphicData></a:graphic></wp:inline></ns0:drawing></ns0:r>' % PIC)

    cell = lambda t: '<ns0:tc>%s</ns0:tc>' % p(r(t), '<ns0:pStyle ns0:val="Body"/>')

    body = "".join([
        p(r("Garden Plan"), '<ns0:pStyle ns0:val="Title"/>'),
        p(r("Spring beds, ") + r("first draft", '<ns0:i/>') + r("."), '<ns0:pStyle ns0:val="Body"/>'),
        p(r("Tomatoes"), '<ns0:pStyle ns0:val="Body"/><ns0:numPr><ns0:ilvl ns0:val="0"/>'
          '<ns0:numId ns0:val="3"/></ns0:numPr>'),
        p(r("Basil"), '<ns0:pStyle ns0:val="Body"/><ns0:numPr><ns0:ilvl ns0:val="0"/>'
          '<ns0:numId ns0:val="3"/></ns0:numPr>'),
        p(inline, '<ns0:pStyle ns0:val="Body"/><ns0:jc ns0:val="center"/>'),
        '<ns0:tbl><ns0:tblPr><ns0:tblW ns0:w="9000" ns0:type="dxa"/></ns0:tblPr>'
        '<ns0:tr>%s%s%s</ns0:tr><ns0:tr>%s%s%s</ns0:tr></ns0:tbl>'
        % (cell("Bed"), cell("Plant"), cell("Water"), cell("North"), cell("Kale"), cell("Daily")),
        p(r("Water before nine.", '<ns0:rFonts ns0:ascii="Helvetica Neue Medium" '
            'ns0:hAnsi="Helvetica Neue Medium"/><ns0:sz ns0:val="26"/>'),
          '<ns0:pStyle ns0:val="Body"/>'),
        '<ns0:sectPr><ns0:footerReference ns0:type="default" r:id="rId7"/>'
        '<ns0:pgSz ns0:w="11906" ns0:h="16838"/><ns0:pgMar ns0:top="1134" ns0:right="1134" '
        'ns0:bottom="1134" ns0:left="1134" ns0:header="567" ns0:footer="567"/></ns0:sectPr>',
    ])

    document = HEAD + '<ns0:document %s><ns0:body>%s</ns0:body></ns0:document>' % (ns, body)

    styles = (HEAD + '<w:styles xmlns:w="%s"><w:docDefaults><w:rPrDefault><w:rPr>'
              '<w:rFonts w:ascii="Helvetica Neue" w:hAnsi="Helvetica Neue"/><w:sz w:val="22"/>'
              '<w:lang w:val="en-GB"/></w:rPr></w:rPrDefault></w:docDefaults>'
              '<w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/>'
              '</w:style>'
              '<w:style w:type="paragraph" w:customStyle="1" w:styleId="Body"><w:name w:val="Body"/>'
              '<w:pPr><w:spacing w:after="120" w:line="288" w:lineRule="auto"/></w:pPr>'
              '<w:rPr><w:color w:val="222222"/></w:rPr></w:style>'
              '<w:style w:type="paragraph" w:customStyle="1" w:styleId="Title"><w:name w:val="Title"/>'
              '<w:next w:val="Body"/><w:pPr><w:keepNext/><w:spacing w:after="240"/></w:pPr><w:rPr>'
              '<w:rFonts w:ascii="Helvetica Neue" w:hAnsi="Helvetica Neue"/><w:b/><w:sz w:val="56"/>'
              '</w:rPr></w:style></w:styles>' % W)

    numbering = (HEAD + '<w:numbering xmlns:w="%s"><w:abstractNum w:abstractNumId="7">'
                 '<w:lvl w:ilvl="0"><w:numFmt w:val="bullet"/><w:lvlText w:val="•"/></w:lvl>'
                 '</w:abstractNum><w:num w:numId="3"><w:abstractNumId w:val="7"/></w:num>'
                 '</w:numbering>' % W)

    footer = (HEAD + '<w:ftr xmlns:w="%s"><w:p><w:pPr><w:jc w:val="right"/></w:pPr>'
              '<w:fldSimple w:instr=" PAGE "><w:r><w:t>2</w:t></w:r></w:fldSimple></w:p></w:ftr>' % W)

    write(os.path.join(out, "pages.docx"), [
        ("[Content_Types].xml", types([("styles.xml", "styles"), ("numbering.xml", "numbering"),
                                       ("footer1.xml", "footer")])),
        ("_rels/.rels", PACKAGE_RELS),
        ("word/_rels/document.xml.rels", rels([
            ("rId1", "styles", "styles.xml"), ("rId2", "numbering", "numbering.xml"),
            ("rId7", "footer", "footer1.xml"), ("rId9", "image", "media/pixel.png")])),
        ("word/document.xml", document), ("word/styles.xml", styles),
        ("word/numbering.xml", numbering), ("word/footer1.xml", footer),
        ("word/media/pixel.png", png_pixel()),
    ])


# --------------------------------------------------------------------------
# LibreOffice
# --------------------------------------------------------------------------

def libreoffice(out):
    ns = 'xmlns:w="%s" xmlns:r="%s" xmlns:v="%s" xmlns:mc="%s"' % (W, R, V, MC)

    def p(body, ppr=""):
        return '<w:p>%s%s</w:p>' % ("<w:pPr>%s</w:pPr>" % ppr if ppr else "", body)

    def r(text, rpr=""):
        return '<w:r>%s<w:t xml:space="preserve">%s</w:t></w:r>' % (
            "<w:rPr>%s</w:rPr>" % rpr if rpr else "", text)

    link = ('<w:r><w:fldChar w:fldCharType="begin"/></w:r>'
            '<w:r><w:instrText xml:space="preserve"> HYPERLINK "https://example.org/actas" </w:instrText></w:r>'
            '<w:r><w:fldChar w:fldCharType="separate"/></w:r>'
            + r("las actas", '<w:rStyle w:val="InternetLink"/>') +
            '<w:r><w:fldChar w:fldCharType="end"/></w:r>')

    vml_box = ('<w:r><w:pict><v:rect style="position:absolute;width:120pt;height:40pt" '
               'fillcolor="#DDEEFF"><v:textbox><w:txbxContent>%s</w:txbxContent></v:textbox>'
               '</v:rect></w:pict></w:r>' % p(r("Nota al margen")))

    num = lambda lvl: '<w:numPr><w:ilvl w:val="%d"/><w:numId w:val="2"/></w:numPr>' % lvl

    tc = lambda inner, pr="": '<w:tc><w:tcPr>%s</w:tcPr>%s</w:tc>' % (pr, inner)

    body = "".join([
        p(r("Acta de la reunión"), '<w:pStyle w:val="Heading1"/>'),
        p(r("Se leyeron ") + link + r(" anteriores.") + vml_box, '<w:pStyle w:val="TextBody"/>'),
        p(r("Presupuesto"), '<w:pStyle w:val="TextBody"/>' + num(0)),
        p(r("Calendario"), '<w:pStyle w:val="TextBody"/>' + num(1)),
        '<w:tbl><w:tblPr><w:tblW w:w="9638" w:type="dxa"/><w:jc w:val="left"/></w:tblPr>'
        '<w:tblGrid><w:gridCol w:w="3212"/><w:gridCol w:w="3213"/><w:gridCol w:w="3213"/></w:tblGrid>'
        '<w:tr>%s%s</w:tr><w:tr>%s%s%s</w:tr></w:tbl>'
        % (tc(p(r("Tema")), '<w:vMerge w:val="restart"/>'),
           tc(p(r("Responsable")), '<w:gridSpan w:val="2"/>'),
           tc(p(""), '<w:vMerge/>'), tc(p(r("Lucía"))), tc(p(r("Martes")))),
        p(r("Fin del acta.", "<w:b/>"), '<w:pStyle w:val="TextBody"/><w:jc w:val="both"/>'),
        '<w:sectPr><w:type w:val="nextPage"/><w:pgSz w:w="16838" w:h="11906" w:orient="landscape"/>'
        '<w:pgMar w:left="1134" w:right="1134" w:gutter="0" w:header="0" w:top="1134" '
        'w:footer="0" w:bottom="1134"/><w:pgNumType w:fmt="decimal"/><w:formProt w:val="false"/>'
        '<w:textDirection w:val="lrTb"/></w:sectPr>',
    ])

    document = HEAD + '<w:document %s><w:body>%s</w:body></w:document>' % (ns, body)

    styles = (HEAD + '<w:styles xmlns:w="%s"><w:docDefaults><w:rPrDefault><w:rPr>'
              '<w:rFonts w:ascii="Liberation Serif" w:hAnsi="Liberation Serif" w:cs="Lohit Devanagari"/>'
              '<w:kern w:val="2"/><w:sz w:val="24"/><w:lang w:val="es-ES" w:eastAsia="zh-CN" '
              'w:bidi="hi-IN"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:suppressAutoHyphens w:val="true"/>'
              '</w:pPr></w:pPrDefault></w:docDefaults>'
              '<w:style w:type="paragraph" w:styleId="Normal" w:default="1"><w:name w:val="Normal"/>'
              '<w:qFormat/><w:pPr><w:widowControl/></w:pPr></w:style>'
              '<w:style w:type="paragraph" w:styleId="Heading"><w:name w:val="Heading"/>'
              '<w:basedOn w:val="Normal"/><w:next w:val="TextBody"/><w:qFormat/><w:pPr><w:keepNext w:val="true"/>'
              '<w:spacing w:before="240" w:after="120"/></w:pPr><w:rPr>'
              '<w:rFonts w:ascii="Liberation Sans" w:hAnsi="Liberation Sans"/><w:sz w:val="28"/>'
              '</w:rPr></w:style>'
              '<w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/>'
              '<w:basedOn w:val="Heading"/><w:next w:val="TextBody"/><w:qFormat/><w:pPr>'
              '<w:spacing w:before="240" w:after="120"/><w:outlineLvl w:val="0"/></w:pPr>'
              '<w:rPr><w:b/><w:bCs/><w:sz w:val="36"/></w:rPr></w:style>'
              '<w:style w:type="paragraph" w:styleId="TextBody"><w:name w:val="Body Text"/>'
              '<w:basedOn w:val="Normal"/><w:pPr><w:spacing w:before="0" w:after="140" w:line="276" '
              'w:lineRule="auto"/></w:pPr></w:style>'
              '<w:style w:type="character" w:styleId="InternetLink"><w:name w:val="Hyperlink"/>'
              '<w:rPr><w:color w:val="000080"/><w:u w:val="single"/></w:rPr></w:style>'
              '</w:styles>' % W)

    numbering = (HEAD + '<w:numbering xmlns:w="%s"><w:abstractNum w:abstractNumId="1">'
                 '<w:lvl w:ilvl="0"><w:numFmt w:val="decimal"/><w:lvlText w:val="%%1."/></w:lvl>'
                 '<w:lvl w:ilvl="1"><w:numFmt w:val="lowerLetter"/><w:lvlText w:val="%%2)"/></w:lvl>'
                 '</w:abstractNum><w:num w:numId="2"><w:abstractNumId w:val="1"/></w:num>'
                 '</w:numbering>' % W)

    settings = (HEAD + '<w:settings xmlns:w="%s"><w:zoom w:percent="100"/>'
                '<w:autoHyphenation w:val="true"/><w:defaultTabStop w:val="709"/></w:settings>' % W)

    write(os.path.join(out, "libreoffice.docx"), [
        ("[Content_Types].xml", types([("styles.xml", "styles"), ("numbering.xml", "numbering"),
                                       ("settings.xml", "settings")])),
        ("_rels/.rels", PACKAGE_RELS),
        ("word/_rels/document.xml.rels", rels([
            ("rId1", "styles", "styles.xml"), ("rId2", "numbering", "numbering.xml"),
            ("rId3", "settings", "settings.xml")])),
        ("word/document.xml", document), ("word/styles.xml", styles),
        ("word/numbering.xml", numbering), ("word/settings.xml", settings),
    ])


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    word(out)
    pages(out)
    libreoffice(out)


if __name__ == "__main__":
    main()
