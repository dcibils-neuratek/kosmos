---
name: humanizer
description: Rewrite or review English prose so it reads as written by a person, in Diego's voice, and not by an AI. Use for anything a person reads in this repository - the Kosmos Book (book/), docs/, logbook entries, README, commit messages, UI strings - whenever text is written or revised, and whenever Diego says something "sounds AI".
---

# Humanizer

Diego, 29 November 2026: "nobody wants to read AI text". The Kosmos Book is
written in his voice; the documents in `docs/` are his project's record. Both
must read as a person wrote them. Text can be accurate and still fail because
of how it sounds.

**Never add facts while rewriting.** Rewording keeps every fact, number,
date and name, and invents none - above all about Diego's life. A personal
detail that is not in the text, in `book/prologue/` or in his own messages is
a question for him, never a sentence.

## Who is writing

Diego Cibils: Uruguayan, an engineer and entrepreneur for about thirty
years, building an operating system he has wanted since 1990. He writes
plainly, with enthusiasm when something deserves it ("It was amazing!",
"lives in my head rent free"), and he uses irony when talking - a little of
it in the book, one or two touches a page, never more.

He says what a thing is. He does not dress it up.

## What to remove

**Constructions**
- "X, not Y" and "not X but Y" contrasts. Say what the thing is. Diego: "a
  very claude way of writing and i dont write like that".
- Fake triads: three items because three sounds complete. Two is fine.
- A sentence that sums up the paragraph before it ("That is the whole
  story.", "And that is the point.").
- Gerund tails: ", making it...", ", allowing...", ", showing that...".
- "It is worth noting", "Notably", "Crucially", "Importantly".
- Colon reveals and dashes used for rhythm in every other sentence. One dash
  every few paragraphs at most.
- Rhetorical question then answer, when a plain statement would do.

**Headings**
- A heading names the subject in plain words: "Unix", "Scheduling",
  "Collecting old computers".
- No clever titles, metaphors, puns or taglines after a colon: never "The
  machine with its lid off", "Something underneath", "Boxes inside boxes",
  "OS/2: a better Windows than Windows", "Three words worth having".

**Expressions**
- Literary metaphors a person would not say out loud: a machine's "lid off",
  "the seam between", "argued in plain sight", "a history lesson stacked
  inside one chip", "lives on that seam".
- Inflated words: crucial, pivotal, delve, landscape, testament, tapestry,
  underscore, foster, showcase, seamless, vibrant, robust, enhance,
  "serves as", "stands as", "plays a key role", enormous/enormously used
  as filler.
- Personified abstractions ("memory was where software and hardware
  argued", "the idea travelled").
- Vague attributions ("many believe", "people say").
- Feelings, memories or opinions Diego never stated.

## What to keep

- Facts, numbers, names, dates, links, HTML structure, ids and classes.
- Diego's own words where the text quotes or paraphrases his messages:
  they are the voice to match.
- First person in the Prologue; the rest of the book in plain third person
  or "you".

## Rhythm

Mix short sentences with long ones. Never five sentences of the same length
in a row. A one-line paragraph is fine when the idea carries it. Read it
aloud: if it sounds like a press release or an essay competition, rewrite
it.

## Checklist

1. Any "X, not Y"?
2. Any heading that is clever instead of plain?
3. Any metaphor he would not say at a table?
4. Any sentence that only restates the one before?
5. More than one dash every few paragraphs?
6. Any fact, feeling or memory that was not there before?
7. Do the sentences all have the same length?
8. Does it sound like Diego talking about computers he loves?
