<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Kosmos in other languages

Diego, 31 December 2026: "be smart and add a labels or messages localization
file where possible so one day we can translate the entire os easily to other
languages".

Agreed 31 December 2026 ("Yes to all"). T1 and T2 come in Release 1.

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

    /Kosmos/Languages/es/system.txt
    /Kosmos/Languages/es/network.txt

    # network.lua, a button
    en  Move to Trash
    es  Mover a la papelera

    en  Couldn't read {file}: {why}
    es  No se pudo leer {file}: {why}

An installed application brings its own files in its own folder.

**Values have names.** Languages put words in a different order, and Lua's
`%s` cannot change places. `{file}` can.

**Counts have one line per form.** `tr.count(n, "{n} file", "{n} files")`.
English and Spanish have two forms, Polish and Russian have more, and each
language's file says which form a number takes.

**The kit translates labels by itself.** A button, a label, a heading, a menu
item, a tooltip and an empty state look their words up as they draw. An
application only writes `tr` for a sentence with a value in it.

**A control keeps its English name for scripts.** `automate press Network
"Join"` works in every language, and so do the test suites.

**A person's own words stay as they are.** File names, mail and web pages
never go through the lookup. The kit marks a label that holds one with
`plain = true`.

**Dates, numbers and units** follow the language in one library.

**Logs and commands stay in English.** A log helps whoever fixes a fault, and
scripts read what a command prints.

**Servers.** A server answers with a number, as `diskfs` does, and the
application says the sentence. A few send English sentences to a window
(`smbfs`, the SSH and TLS kits). Those need a number and the values instead.

## Tools

- `tools/messages.py` reads the source and writes the list of sentences for
  each application. It keeps the translations that still match, and lists the
  new ones and the ones the code no longer uses.
- A test fails a sentence glued with `..`, a translation that loses a
  `{value}`, and a file that does not parse.
- **A pretend language**, `xx`, makes every sentence a third longer and puts
  marks around it. In a screenshot, text with no marks never went through the
  lookup, and cut text shows where a window has no room.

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
| T1 | The library, the file format, the kit's lookup, `tools/messages.py`, the pretend language |
| T2 | One application whole, Network, as the model, with its Spanish |
| T3 | The other applications, a few at a time, and the test that keeps them so |
| T4 | Notifications, the lock, the servers that send sentences |
| T5 | Spanish for all of it, and Language in Preferences |
| T6 | Languages as packages, and a page on how to translate Kosmos |

## Agreed, 31 December 2026

1. The English sentence is the key.
2. Spanish comes first. Diego reads it and corrects it.
3. T1 and T2 are in Release 1, the rest after it.
4. Logs and commands stay in English.
