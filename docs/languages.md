<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Kosmos in other languages

Diego, 31 December 2026: "be smart and add a labels or messages localization
file where possible so one day we can translate the entire os easily to other
languages".

Agreed 31 December 2026 ("Yes to all"). T1 and T2 come in Release 1, and
are built (0.12.551). To see Network in Spanish, `/Home/Preferences/language`
holds `language es`; there is no choice in Preferences until T5.

## What a person can do

- Choose a language in Preferences. It shows only when Kosmos has more than one.
- Read every window, menu, dialog and notification in it.
- See English for any sentence nobody has translated yet.
- Translate Kosmos by filling in text files, with no code to read.
- Install a language as a package.

## How it works

**The English sentence is the key.** Code keeps the words a person reads:

    ui.button{ text = "Move to Trash" }
    tr("Couldn't read {file}: {why}", { file = name, why = reason })

There are no invented names such as `MSG_ERR_142`, so the code stays readable
and a missing translation is never blank.

**A language is a folder of text files**, one per application and one for the
kit and the system:

    /Kosmos/Documentation/languages/es/system.txt
    /Kosmos/Documentation/languages/es/network.txt

    # network.lua, a button
    en  Move to Trash
    es  Mover a la papelera

    en  Couldn't read {file}: {why}
    es  No se pudo leer {file}: {why}

In the source they are in `user/languages`. An installed application will
bring its own files in its own folder (not built).

**Values have names.** Languages put words in a different order, and Lua's
`%s` cannot change places. `{file}` can.

**Counts have one line per form.** `tr.count(n, "{n} file", "{n} files")`.
English and Spanish have two forms, Polish and Russian have more, and each
language's file says which form a number takes.

**The kit translates labels by itself.** A button, a label, a heading, a menu
item, a tooltip and an empty state look their words up as they draw and as the
kit measures them. An application calls `local tr = ui.words("network")` once,
and writes `tr` only for a sentence with a value in it. In English nothing is
looked up.

**A control keeps its English name for scripts.** `automate press Network
"Join"` works in every language, and so do the test suites.

**A person's own words stay as they are.** File names, mail and web pages
never change. A text field never looks up what a person types. An application
marks a name it draws as a label with `tr.own(name)`, as Network does with each
Wi-Fi network and VPN.

**One English word can need two in another language.** "Open" was a menu's verb
and a network with no password, "Abrir" and "Abierta". The answer is a more
exact English word: the network says "No password".

**Dates, numbers and units** follow the language in one library.

**Logs and commands stay in English.** A log helps whoever fixes a fault, and
scripts read what a command prints.

**Servers.** A server answers with a number, as `diskfs` does, and the
application says the sentence. A few send English sentences to a window
(`smbfs`, the SSH and TLS kits). Those need a number and the values instead.

## Tools

- `tools/messages.py` reads the source and writes the list of sentences for
  each application. It keeps the translations that still match, and lists the
  new ones and the ones the code no longer uses. A source file joins with
  `-- kosmos: words network`, and names what the tool can't find with
  `-- kosmos: says weak | strong`.
- A test fails a translation that loses a `{value}`, one that is also another
  English sentence, and a file that does not parse. Failing a sentence glued
  with `..` comes with T3.
- **A pretend language**, `xx`, makes every sentence a third longer and
  accents it, and the window prints each text it draws that has no translation.
  `x86-language` fails on one. Cut text in a screenshot shows where a window has
  no room.

## Letters

IBM Plex Sans, the desktop's face, has the letters of Spanish, Portuguese,
French, German, Polish, Russian and Greek (checked in the font's own table).
It has no Arabic, Japanese or Chinese. Those need another font, and Arabic
also needs text from right to left and letters that join. Neither is in this
design.

## How much there is

In the applications and their libraries (counted 31 December 2026, by pattern,
so roughly): 1,850 different labels, 2,500 sentences with values, and 1,060
places that glue a sentence from pieces. The labels need almost no work in the
code. The glued ones do.

## Steps

| | |
|---|---|
| T1, built | The library, the file format, the kit's lookup, `tools/messages.py`, the pretend language |
| T2, built | One application whole, Network, as the model, with its Spanish |
| T3 | The other applications, a few at a time, and the test that keeps them so |
| T4 | Notifications, the lock, the servers that send sentences |
| T5 | Spanish for all of it, and Language in Preferences |
| T6 | Languages as packages, and a page on how to translate Kosmos |

## Agreed, 31 December 2026

1. The English sentence is the key.
2. Spanish comes first, in Latin American words, and it says "tú", never "vos".
   Diego reads it and corrects it.
3. T1 and T2 are in Release 1, the rest after it.
4. Logs and commands stay in English.
