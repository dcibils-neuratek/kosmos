<!-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. -->
# News: where the stories come from, checked

The sources behind `docs/news.md`: the wire agencies, the international
outlets by section, and the regional ones, Uruguay first. Diego, 6 December
2026: "For the news app you need to look for sources of news like AFP,
Reuters, etc etc etc for different news from politics, world, tech, sports
etc and also based on region. I am in Uruguay so I would prioritize news
from my region."

**Every address below was fetched on 6 December 2026** from this Mac with
`curl`, and the reply parsed: whether it answered, how many items, whether
the items carry the whole text, a summary or only a headline, and whether
they carry pictures. *Full* means the feed's items hold the article's text
(over about 1,500 characters on average); *summary* means a paragraph or
two; *headline* means little or nothing beyond the title. A feed's contents
change; the starter catalogue is checked again before each release by the
same script (*Keeping it true*, below).

**What was not checked** is each publisher's terms of use. That is done by
hand for each one before it ships in the catalogue (N6), and what the terms
allow decides the catalogue entry's `reader` field (*Terms*, below).

---

## The wire agencies

Diego named AFP and Reuters. **None of the big wire agencies gives a public
feed today**, which is their business: they sell the wire to the papers.
What a person reads from them reaches News through the outlets that buy
them - El País Uruguay, la diaria and El Observador all run AFP, EFE and AP
copy under the agency's name.

| Agency | Public feed | What was found |
|---|---|---|
| **AFP** | **no** | `afp.com/en/rss` and `/es/rss` answer 403. AFP's feeds are a paid product (AFP's own platform and API) |
| **Reuters** | **no** | `feeds.reuters.com` no longer resolves; Reuters closed its public RSS in 2020. `reuters.com/rssFeed/...` answers 401 |
| **AP** | **no** | `apnews.com/index.rss` and the hub's `?output=rss` answer 403. AP's feeds are licensed |
| **EFE** | **no** | `efe.com/feed/` is a WordPress site answering "No feed available" (500); every section's feed the same |
| **DPA** | **no** | none public; sold to subscribers |
| **ANSA** (Italy) | **yes, English** | `https://www.ansa.it/english/news/english_nr_rss.xml`: 100 items, long summaries (about 1,500 characters), pictures. ANSA Latina's guessed address is 404 |
| **Europa Press** (Spain) | **yes** | `https://www.europapress.es/rss/rss.aspx`: 10 items, summaries, pictures |
| **Noticias Argentinas** | **yes** | `https://noticiasargentinas.com/rss`: 20 items, **full text**, pictures. Argentina's private agency |
| **Télam** (Argentina) | **gone** | `telam.com.ar` no longer resolves; the state agency's news service was closed in 2024 |
| **UN News** | **yes** | `https://news.un.org/feed/subscribe/es/news/all/rss.xml` and `.../en/...`: 30 items, summaries, pictures |

So the catalogue's *Agencies* group is ANSA in English, Europa Press,
Noticias Argentinas and UN News, and the reason the others are absent is
written beside it in Add Channel: "AFP, Reuters, AP and EFE do not publish
a public feed."

---

## Uruguay

The region News starts with on Diego's machine.

| Publication | Feed | Section | Lang | Items | Kind | Pictures |
|---|---|---|---|---|---|---|
| **El País** (Uruguay), latest | `https://www.elpais.com.uy/rss/` (redirects to `/rss/latest`) | Uruguay | es | 23 | summary | yes |
| El País, politics | `https://www.elpais.com.uy/rss/informacion/politica` | Politics | es | 20 | summary | yes |
| El País, world | `https://www.elpais.com.uy/rss/mundo` | World | es | 26 | summary | yes |
| **Ovación** (El País's sports) | `https://www.elpais.com.uy/rss/ovacion` | Sports | es | 20 | summary | yes |
| **El Observador** | `https://www.elobservador.com.uy/rss/pages/home.xml` | Uruguay | es | 20 | summary | most |
| **Referí** (El Observador's sports) | `https://www.elobservador.com.uy/rss/pages/referi.xml` | Sports | es | 20 | summary | most |
| **la diaria** | `https://ladiaria.com.uy/feeds/articulos/` | Uruguay | es | 371 | summary | most |
| **Montevideo Portal**, news | `https://www.montevideo.com.uy/anxml.aspx?59` | Uruguay | es | 8 | summary | yes |
| Montevideo Portal, highlights | `https://www.montevideo.com.uy/anxml.aspx?58` | Uruguay | es | 52 | summary | yes |
| **Subrayado** (Canal 10) | `https://www.subrayado.com.uy/rss/pages/home.xml` | Uruguay | es | 20 | summary | yes |
| **Telemundo** (Teledoce, Canal 12) | `https://www.teledoce.com/feed/` | Uruguay | es | 10 | summary | **no** |
| **Telenoche** (Canal 4) | `https://www.telenoche.com.uy/rss/pages/home.xml` | Uruguay | es | 20 | summary | yes |
| **Tenfield** | `https://www.tenfield.com.uy/feed/` | Sports | es | 100 | **full** | yes |
| **Brecha** (weekly) | `https://brecha.com.uy/feed/` | Uruguay, Culture | es | 100 | **full** | few |
| **Caras y Caretas** | `https://www.carasycaretas.com.uy/rss/pages/home.xml` (and a feed per section, listed at `/contenidos/rss.html`) | Uruguay | es | 20 | summary | most |
| **MercoPress** (Montevideo; the region in English) | `https://es.mercopress.com/rss`, `https://en.mercopress.com/rss` | World, Business | es, en | 10 | summary | yes |

**Asked for and not found:**

- **Búsqueda**: `/rss`, `/feed`, `/rss.xml` all 404, and its pages link no feed.
- **Presidencia** (`gub.uy/presidencia`): no feed at the usual addresses
  and none linked from its news page. Without a feed News cannot follow it;
  it is a page to open in JetSki. If gub.uy publishes one later, it is one
  line in the catalogue.
- **Radio Sarandí**: `https://www.sarandi690.com.uy/feed.xml` answers, and
  lists the station's programmes; it is not a news feed.
- **Radio Carve**: `/feed/` answered 503 (a challenge page) from here.
  Unverified.
- **El Espectador** (radio): `/rss` is an HTML page.
- **AUF**: no feed.

---

## The Río de la Plata and Argentina

| Publication | Feed | Section | Lang | Items | Kind | Pictures |
|---|---|---|---|---|---|---|
| **Clarín**, latest | `https://www.clarin.com/rss/lo-ultimo/` | Argentina | es | 10 | summary | yes |
| Clarín, world | `https://www.clarin.com/rss/mundo/` | World | es | 10 | summary | yes |
| **La Nación** | `https://www.lanacion.com.ar/arc/outboundfeeds/rss/?outputType=xml` | Argentina | es | 94 | **full** | yes |
| **Infobae** | `https://www.infobae.com/arc/outboundfeeds/rss/?outputType=xml` | Argentina | es | 100 | **full** | most |
| Infobae, Americas | `https://www.infobae.com/arc/outboundfeeds/rss/category/america/?outputType=xml` | Latin America | es | 100 | **full** | yes |
| Infobae, technology | `https://www.infobae.com/arc/outboundfeeds/rss/category/tecno/?outputType=xml` | Technology | es | 100 | **full** | yes |
| **Página/12** | `https://www.pagina12.com.ar/arc/outboundfeeds/rss/?outputType=xml` (its old `/rss/portada` is 404) | Argentina | es | 25 | summary | yes |
| **Perfil** | `https://www.perfil.com/feed` | Argentina | es | 50 | summary | yes |
| **Ámbito** | `https://www.ambito.com/rss/pages/home.xml` | Business | es | 20 | summary | yes |
| **Olé**, latest | `https://www.ole.com.ar/rss/ultimas-noticias/` | Sports | es | 10 | summary | yes |
| Olé, world football | `https://www.ole.com.ar/rss/futbol-internacional/` | Sports | es | 10 | summary | yes |
| **Noticias Argentinas** | `https://noticiasargentinas.com/rss` | Argentina | es | 20 | **full** | yes |

---

## Latin America, in Spanish

| Publication | Feed | Section | Lang | Items | Kind | Pictures |
|---|---|---|---|---|---|---|
| **BBC Mundo** | `https://feeds.bbci.co.uk/mundo/rss.xml` | World, Latin America | es | 35 | summary | yes |
| **DW Español** | `https://rss.dw.com/xml/rss-sp-all` (RDF: `https://rss.dw.com/rdf/rss-sp-all`) | World | es | 22 | summary | **no** |
| **France 24 Español** | `https://www.france24.com/es/rss` | World | es | 24 | summary | yes |
| France 24, América Latina | `https://www.france24.com/es/am%C3%A9rica-latina/rss` | Latin America | es | 30 | summary | yes |
| **RFI Español** | `https://www.rfi.fr/es/rss` | World | es | 22 | summary | yes |
| **El País** (Spain), América | `https://feeds.elpais.com/mrss-s/pages/ep/site/elpais.com/section/america/portada` | Latin America | es | 103 | summary | yes |
| **UN News**, Spanish | `https://news.un.org/feed/subscribe/es/news/all/rss.xml` | World | es | 30 | summary | yes |
| **CNN en Español** | no feed found (`/feed` 404) | | | | | |
| **EFE** | no feed (above) | | | | | |

---

## International, by section

| Section | Publication | Feed | Lang | Kind | Pictures |
|---|---|---|---|---|---|
| Top | BBC News | `https://feeds.bbci.co.uk/news/rss.xml` | en | summary | yes |
| Top | NPR | `https://feeds.npr.org/1001/rss.xml` | en | summary | yes |
| Top | The New York Times | `https://rss.nytimes.com/services/xml/rss/nyt/HomePage.xml` | en | summary | most |
| Top | El País (Spain) | `https://feeds.elpais.com/mrss-s/pages/ep/site/elpais.com/portada` | es | summary | yes |
| World | BBC News, World | `https://feeds.bbci.co.uk/news/world/rss.xml` | en | summary | yes |
| World | BBC News, Latin America | `https://feeds.bbci.co.uk/news/world/latin_america/rss.xml` | en | summary | yes |
| World | The Guardian, World | `https://www.theguardian.com/world/rss` | en | summary | yes |
| World | The Guardian, Americas | `https://www.theguardian.com/world/americas/rss` | en | summary | yes |
| World | Al Jazeera | `https://www.aljazeera.com/xml/rss/all.xml` | en | summary | **no** |
| World | DW | `https://rss.dw.com/rdf/rss-en-all` | en | summary | **no** |
| World | France 24 | `https://www.france24.com/en/rss` | en | summary | yes |
| World | NYT, World | `https://rss.nytimes.com/services/xml/rss/nyt/World.xml` | en | summary | most |
| World | UN News | `https://news.un.org/feed/subscribe/en/news/all/rss.xml` | en | summary | yes |
| Politics | BBC News, Politics (UK) | `https://feeds.bbci.co.uk/news/politics/rss.xml` | en | summary | yes |
| Politics | The Guardian, Politics | `https://www.theguardian.com/politics/rss` | en | summary | yes |
| Politics | NPR, Politics | `https://feeds.npr.org/1014/rss.xml` | en | summary | yes |
| Politics | NYT, Politics | `https://rss.nytimes.com/services/xml/rss/nyt/Politics.xml` | en | summary | most |
| Business | BBC News, Business | `https://feeds.bbci.co.uk/news/business/rss.xml` | en | summary | yes |
| Business | The Guardian, Business | `https://www.theguardian.com/uk/business/rss` | en | summary | yes |
| Business | NYT, Business | `https://rss.nytimes.com/services/xml/rss/nyt/Business.xml` | en | summary | most |
| Business | El País, Economía | `https://feeds.elpais.com/mrss-s/pages/ep/site/elpais.com/section/economia/portada` | es | summary | yes |
| Technology | Ars Technica | `https://feeds.arstechnica.com/arstechnica/index` | en | summary | yes |
| Technology | The Verge (Atom) | `https://www.theverge.com/rss/index.xml` | en | summary | yes |
| Technology | Wired | `https://www.wired.com/feed/rss` | en | summary | yes |
| Technology | BBC News, Technology | `https://feeds.bbci.co.uk/news/technology/rss.xml` | en | summary | yes |
| Technology | The Guardian, Technology | `https://www.theguardian.com/uk/technology/rss` | en | summary | yes |
| Technology | NYT, Technology | `https://rss.nytimes.com/services/xml/rss/nyt/Technology.xml` | en | summary | most |
| Technology | Rest of World | `https://restofworld.org/feed/latest` | en | summary | yes |
| Technology | Hacker News, front page (hnrss.org, a third party) | `https://hnrss.org/frontpage` | en | headline and link | no |
| Technology | Xataka | `https://www.xataka.com/feedburner.xml` | es | **full** (in the description) | yes |
| Technology | El País, Tecnología | `https://feeds.elpais.com/mrss-s/pages/ep/site/elpais.com/section/tecnologia/portada` | es | summary | most |
| Science | Nature (RDF) | `https://www.nature.com/nature.rss` | en | summary | **no** |
| Science | ScienceDaily | `https://www.sciencedaily.com/rss/all.xml` | en | summary | **no** |
| Science | Quanta Magazine | `https://www.quantamagazine.org/feed/` | en | summary | yes |
| Science | NASA | `https://www.nasa.gov/feed/` | en | **full** | yes |
| Science | BBC News, Science | `https://feeds.bbci.co.uk/news/science_and_environment/rss.xml` | en | summary | yes |
| Science | The Guardian, Science | `https://www.theguardian.com/science/rss` | en | summary | yes |
| Science | El País, Ciencia | `https://feeds.elpais.com/mrss-s/pages/ep/site/elpais.com/section/ciencia/portada` | es | summary | yes |
| Health | BBC News, Health | `https://feeds.bbci.co.uk/news/health/rss.xml` | en | summary | yes |
| Health | The Guardian, Health | `https://www.theguardian.com/society/health/rss` | en | summary | yes |
| Health | NYT, Health | `https://rss.nytimes.com/services/xml/rss/nyt/Health.xml` | en | summary | most |
| Health | WHO news | `https://www.who.int/rss-feeds/news-english.xml` | en | **full** | few |
| Sports | BBC Sport | `https://feeds.bbci.co.uk/sport/rss.xml` | en | summary | yes |
| Sports | BBC Sport, Football | `https://feeds.bbci.co.uk/sport/football/rss.xml` | en | summary | yes |
| Sports | The Guardian, Sport | `https://www.theguardian.com/uk/sport/rss` | en | summary | yes |
| Sports | El País, Deportes | `https://feeds.elpais.com/mrss-s/pages/ep/site/elpais.com/section/deportes/portada` | es | summary | yes |
| Sports | Marca (redirects to its Google News feed) | `https://e00-marca.uecdn.es/rss/portada.xml` | es | summary | yes |
| Culture | BBC News, Entertainment and Arts | `https://feeds.bbci.co.uk/news/entertainment_and_arts/rss.xml` | en | summary | yes |
| Culture | The Guardian, Culture | `https://www.theguardian.com/uk/culture/rss` | en | summary | yes |
| Culture | NYT, Arts | `https://rss.nytimes.com/services/xml/rss/nyt/Arts.xml` | en | summary | some |
| Culture | El País, Cultura | `https://feeds.elpais.com/mrss-s/pages/ep/site/elpais.com/section/cultura/portada` | es | summary | yes |
| Food | The Guardian, Food | `https://www.theguardian.com/food/rss` | en | summary | yes |
| Food | NYT, Food | `https://rss.nytimes.com/services/xml/rss/nyt/DiningandWine.xml` | en | summary | most |

**Left out after checking**: ESPN's `espn/rss/news` answered with Portuguese
headlines and no summaries, and its soccer feed has no pictures; AS's
latest-news feed had no items; the NYT's Sports feed had no items; The
Guardian's `business`, `technology`, `sport` and `culture` without `/uk/`
redirect there, so the `/uk/` addresses are the ones kept.

---

## Two things the checking taught

**An honest User-Agent works better.** The Guardian answered every feed
with 403 to a request claiming to be a Mac browser, and with 200 to
`Kosmos-News/0.1`. News says what it is (`http.agent()`, Kosmos and its
revision), which is also what `docs/news.md`'s privacy table already says.

**Feed addresses move.** Página/12's `/rss/portada` is 404 and its Arc
address works; El País Uruguay's `/rss/` redirects; Marca's redirects to a
Google News feed. News follows a permanent redirect and stores the new
address (`feeds.lua`), and the catalogue is checked before each release.

---

## Terms

Diego's line, through the coordinator: headline, summary and a link to the
publisher's page where a feed gives only that; the reader view only where
the publisher's page allows it. So each catalogue entry carries a field,
`reader`, set by hand when the publisher's terms are read at N6:

- **`reader = "feed"`**: News shows what the feed carries - headline,
  summary, picture - and **Open** goes to the publisher's page in JetSki.
  Nothing is fetched ahead. This is the default for an entry whose terms
  have not been read, and for every agency.
- **`reader = "page"`**: Open shows the article in News's reader, taken
  from the page the person asked for, as a browser's reader mode does; it
  may be fetched ahead, and Save keeps a personal copy.
- **A feed that carries the whole text** is shown whole in the reader
  whatever the field says: the publisher put it in the feed to be read
  that way.

A channel the person adds by address is theirs: the reader works on the
page they opened, as it would in any browser's reader mode, and is not
fetched ahead until they turn that on for the channel.

---

## The region and the languages

**The region is chosen, never guessed from the network.** At News's first
start a sheet asks two things:

- **Region**: Uruguay, Argentina, the rest of Latin America, Spain, the
  United States, the United Kingdom, or none. The choice is preselected from
  the machine's own time zone setting, which is already on the machine
  (`America/Montevideo` preselects Uruguay); nothing is asked of any server,
  and the address the network sees is never used. Diego's machine starts on
  Uruguay.
- **Languages**: Spanish, English, or both. Both on Diego's machine.

What the region does:

1. **A section of its own**, first in the sidebar under Today, named for
   the region ("Uruguay"), holding every followed channel whose entry says
   that region.
2. **Today leans toward it**: a story from a regional channel scores as if
   it were three hours newer, and **two of the five Top Stories are
   regional** when there are two worth showing. The Uruguay row comes
   straight after Most Covered.
3. **The first start offers the region's channels already ticked** - for
   Uruguay: El País, El Observador, la diaria, Montevideo Portal, Subrayado,
   Telenoche, Ovación and Tenfield - beside the international ones for the
   sections picked, in the chosen languages.
4. **Neighbours next**: a region names the regions near it (Uruguay: the
   Río de la Plata and Argentina, then Latin America), and the catalogue
   lists them in that order.

The region and languages can be changed at any time in Settings; changing
them changes only the ordering and the catalogue's order, never what is
followed.

---

## The catalogue as a file

**One file in the image**, `news/catalogue`, in `tabletext`
(`design.md` 8.3e), the text format `/Home/Preferences` uses, so a person
can read it. One entry per feed:

```
{ id = "elpais-uy", name = "El País", home = "https://www.elpais.com.uy",
  feed = "https://www.elpais.com.uy/rss/", region = "uy", lang = "es",
  section = "uruguay", reader = "feed", checked = "2026-12-06" }
```

`region` is a country code, `lat` for Latin America or `int` for
international; `section` is one of News's sections; `checked` is when the
release script last fetched it.

**The person's own copy** is `/Home/News/Catalogue`, made from the image's
at the first start. Add Channel's ⋮ offers **Add to Catalogue** (a channel
found by address, so it is offered again later) and **Remove from
Catalogue**; a removed entry is remembered by its `id`, so a newer image's
catalogue, merged in at an update, brings new entries and never brings
back one the person removed.

## Keeping it true

`tools/news_sources.py`, written at N6, does what was done by hand for the
tables above: it fetches every entry in `news/catalogue` with News's
User-Agent, parses it, and writes each one's items, kind, pictures and the
date. It runs by hand
before a release, never in the gate (it needs the internet), and an entry
that fails twice is marked in the catalogue so Add Channel stops offering
it until it is looked at.
