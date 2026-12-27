<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# Xavier, redesigned

Diego, 27 December 2026: "One of the things that I want to do is have a full
redesign of the Xavier application. I think it's too basic, and I think nowadays
we should be able to also use external LLM models hosted in things like Open
Router, OpenAI, Anthropic, not only local models, but we should be able to have
Xavier as an LLM client that uses models from anywhere."

**The mockup is agreed** ("Xavier mockup is perfect", 27 December), the $10 limit it
shows with it. Nothing here is built. The window is `xavierclient.html`,
which works, and the diagram is `xavierclient-architecture.png`. The engine that
runs models on this computer stays as `xavier.md` has it, and becomes one of the
places a model can be. This page replaces that one's window (X4) and carries its
*Using the computer* (X10).

## What a person can do

**Models from anywhere**

- Choose from one list: models on this computer, Anthropic's, OpenAI's,
  OpenRouter's (496 in its public list on 27 December), and any address that speaks
  the common chat protocol, such as Ollama or llama.cpp on another computer at home.
- Search the list and star the ones used most. Each row says what the model sees, how
  much it holds and its price.
- Change the model at any question. Ask the same question again with another, or ask
  two at once and keep one answer.
- Add a service by pasting its key, or sign in to OpenRouter in JetSki.

**A conversation worth reading**

- Answers with headings, lists, tables, links, and code with a Copy button.
- Attach pictures, PDFs, Word documents, text and code: by the button, by dropping
  them from Tracker, or by pasting. A model that can't see pictures says so before the
  question is sent.
- Edit a question already asked; what followed it is kept as another branch.
- Stop an answer, copy it, or save it as Markdown or to Kosmos Write.

**Conversations kept in order**

- Search every conversation, pin some, and rename them.
- A project is a folder of conversations with instructions and files of its own.

**What it costs**

- Each answer says what it cost. The foot of the sidebar has the month's total.
- A monthly limit, $10 to begin with. Xavier stops there and asks.

**Doing things in Kosmos**

- Xavier can look for files, read them, read a web page, and use applications by
  their controls' names. Reading what it was handed is done and shown. A step that changes anything
  waits for a yes, and sending, deleting and paying are never done for you.

**From anywhere**: Super X, as today, with the same models.

**Later**: speaking and listening (`xavier.md` X8, X9), pictures made by a model, and
tools from other programs through MCP.

## Where the words go

The box says it beside the model, always: *Stays on this computer* or *Goes to
Anthropic*. When a conversation held on this computer is about to go to a service,
Xavier asks once, because the whole conversation goes with each question. A file read
by a tool goes the same way, so a tool's result is shown before it leaves the first time.

OpenRouter passes a question to companies of its own choosing. Its requests can ask
for those that don't keep or train on what they are sent (`data_collection: "deny"`,
`zdr: true`), and Xavier asks for both unless the switch is turned off.

## What it is made of

| Piece | Supplied by | New? |
|---|---|---|
| A model on this computer | the LLM server, by `llm.lua` | exists |
| **One door to every model** | `askmodel.lua`, with one file a service in `/Kosmos/Libraries/askmodel/` | **new**. Write, Mail and the IDE want it too |
| HTTPS | `http.lua` over the Network and TLS Kits | exists |
| **A reply read as it arrives** | `http.lua`, an `on_part` for a body | **new**; it returns a reply only when whole |
| Events in a stream (SSE) | `sse.lua` | **new**, small; the service files share it |
| JSON | `json.lua` | exists |
| **Keys** | the keyring, by a door for model services as Wi-Fi has its own | the door is **new**; `modelservices.lua` keeps the services, prices and limit |
| Signing in to OpenRouter | `oauth.lua`'s way through JetSki, PKCE | exists for Mail; a provider is **new** |
| Answers laid out | `docview.lua` and the Markdown reader Preview uses | exists; must take text that is still growing |
| Reading a PDF, a Word document, a picture | the PDF Kit, `docxread.lua`, the picture translators | exist |
| Conversations as files | `conversations.lua` | exists; a second version of its format |
| Using applications | Automations' controls by name (`automate.lua`) | exists |
| The window | `assistant.lua`, rewritten | **rewritten** |

**A service is one file**, as a viewer is in Preview. It says how to list models, how to
write a question, and what each event of the answer means. Every service answers in the same
few words: `text`, `thinking`, `tool`, `cost`, `done`, `failed`. Three protocols cover them:

| Service | Asked at | Its stream |
|---|---|---|
| Anthropic | `/v1/messages` | `content_block_delta`, then `message_delta` with why it stopped and the tokens |
| OpenAI | `/v1/responses` | `response.output_text.delta`, then `response.completed` |
| OpenRouter, other addresses | `/chat/completions` | `data:` lines to `[DONE]`; lines that begin with a colon are ignored |

Read from each service's own documents on 27 December. Two things were not settled there and
were left to L2. OpenAI's list has names alone, with nothing to tell a model that writes from
one that draws. Where its stream reports tokens could not be read there: the code takes
`usage` from the last event's response and shows nothing where it is missing. OpenRouter reports
the cost itself; for the others it is the tokens by the price list, and the window says
"about".

**Subscriptions.** The documents read do not say whether another program may use a Claude or
ChatGPT subscription, so this design uses API keys, which are billed by use.

**Keys.** The keyring hands a key to a program that was granted that door, `kosmos: needs
keyring-models`. At first that is Xavier alone. A key goes in the request's head and nowhere else:
never in a conversation, a log, or an error shown on screen.

A key at another address is kept under that address, so a changed address has no key.

**Prices.** Anthropic and OpenAI list models without prices. OpenRouter's public list has
theirs, and reading it needs no account, so a cost there is worked out from it and marked
"about". A model with no price anywhere is not counted, and the window has to say so (L4).

**What a model reads is not an order.** A page or a mail may hold words written to steer
the model. So a model never grants itself anything: the list of tools is fixed by the program,
and every change needs the person's press on a button the window draws itself.

**Lua and C.** All of this is Lua. The bytes are TLS's and gzip's, already C. A fast
answer is a few hundred tokens a second, a few kilobytes. The answer is laid out again only
from the paragraph being written, at most once a frame.

**The window never waits.** Asking runs in a worker (`nowait.md`); the words so far are kept,
so an answer cut off by the network is shown as far as it came, with Ask Again.

## The steps

1. **L1**: a reply read as it arrives, `sse.lua`, and the door with this computer's
   models behind it. Held by a server in the gate that sends a stream in awkward pieces.
   **Built, 0.12.481** (`testing.md` 18.1382).
2. **L2**: Anthropic, OpenAI, OpenRouter and another address. Each is held to a stream recorded
   in the shape its documents give; the gate never calls a service. **Built, 0.12.481.**
3. **L3**: keys in the keyring, Services, and the monthly limit. **Built, 0.12.482**
   (`testing.md` 18.1383), but for signing in to OpenRouter in JetSki: its key is pasted
   like the others until then.
4. **L4**: the window: conversations, search, pins, the model list, answers laid out.
   **Built, 0.12.483** (`testing.md` 18.1384), and the box over everything asks a service
   too. Signing in to OpenRouter in JetSki is not built.
5. **L5**: attachments, editing a question, asking again, two models at once, projects.
6. **L6**: tools, asking first.

Real services are tried by Diego with keys of his own, typed by him.

## Decisions that are Diego's

1. **When. Answered, 27 December** ("Yes Xavier should be in release 1"): L1 to L4 in Release 1,
   after Tracker's panel; L5 and L6 after it, as recommended. On most computers a model small enough to run is weak, and a service makes Xavier useful at once.
2. **Which services first.** *Recommended*: all four in L2. OpenRouter alone reaches nearly every
   model; the other two are one file each.
3. **The model a new conversation begins with.** *Recommended*: the one used last, and on a new
   machine one on this computer, so nothing leaves until a service is added.
4. **The monthly limit.** *Recommended*: on, at $10, and it can be turned off.
5. **The name.** *Recommended*: Xavier stays.
