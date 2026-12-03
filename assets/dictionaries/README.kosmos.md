# Spelling dictionaries, vendored

LibreOffice's Hunspell dictionaries for US English and Spanish, used by the
Spelling Kit (`user/kits/spell/`, `docs/office.md` O3). Each file is byte for
byte what LibreOffice ships. The build does not read them at run time:
`tools/dic2kd.py` expands every form the `.aff` rules make of the `.dic`
stems and packs them into a word graph, `dictionaries/<tag>.kd` in the image,
which the kit reads where it lies.

Fetched on 3 December 2026 from LibreOffice's `dictionaries` repository at
commit `79195b017e6d70151337856c59e7d13d311d6630` (24 November 2026), from
`https://raw.githubusercontent.com/LibreOffice/dictionaries/<commit>/en/` and
`.../es/`. Each file's git blob hash was checked against the repository's
own listing at that commit before the SHA-256 below was taken.

**English** is `en_US`, SCOWL size 60, version 2020.12.07 (Kevin Atkinson's
word lists, `README_en_US.txt`). Its terms are in `README_en_US.txt` under
*COPYRIGHT, SOURCES, and CREDITS*: a permissive licence for the word lists
and the affix file. `license.txt` is the GPL v2 that LibreOffice's English
folder carries for its other parts (the thesaurus, Lightproof), kept beside
it because it is what that folder ships.

**Spanish** is `es_ES`, version 2.9 of the RLA-ES project's dictionaries
(Santiago Bosio and others, `README_hunspell_es.txt`), the Spanish of Spain
and the generic one of the set, chosen over a country's variant (`es_UY`,
`es_AR`, ...) because the tag it is shipped under in Kosmos is plain `es`.
A variant is another pair of files here and one more line in the Makefile.
It is under GPL 3, LGPL 3 or MPL 1.1, at the user's choice (`LICENSE.md`),
whose texts are `GPLv3.txt`, `LGPLv3.txt` and `MPL-1.1.txt`.

| file | what | SHA-256 |
| --- | --- | --- |
| `en_US.aff` | US English, the affix rules | `e746c882dd6f303c2c46e7452804b9201115a6942cfeb15f18f8edf774d2e24e` |
| `en_US.dic` | US English, 49,568 stems | `f0b1a234bd178bdd01875b2a392a9647f888b8fe879f79c52aae62c2759b3647` |
| `README_en_US.txt` | its readme and terms | `168b4c01cb841f766a72f310b065c04d09cff46376c37a81d799593ce751c371` |
| `license.txt` | the English folder's GPL v2 | `df84246204e3c54cd24aebbc23714235f5fc41d754d53b65444a2afbf070130f` |
| `es_ES.aff` | Spanish, the affix rules | `e73a9bf8e1383f4986a5dc9e2fbed49371c0c61f511c626d15586bd433c1cad9` |
| `es_ES.dic` | Spanish, 58,221 stems | `6975dddec3d5d2c676069537bc67b4b5f786c65c5d4cf6703a82acf779ac9ec1` |
| `README_hunspell_es.txt` | its readme | `0b5c39a863ecb61f5c5631ec1cd977667ef9bda6da6f90e80e9fc0edcbfadd97` |
| `LICENSE.md` | its terms | `2b70fd5cb8d3b34cc6ae322c969557a2270b99017594addb2531ef5ffd9e1b17` |
| `GPLv3.txt` | GNU GPL 3 | `8ceb4b9ee5adedde47b31e975c1d90c73ad27b6b165a1dcd80c7c545eb65b903` |
| `LGPLv3.txt` | GNU LGPL 3 | `a853c2ffec17057872340eee242ae4d96cbf2b520ae27d903e1b2fef1a5f9d1c` |
| `MPL-1.1.txt` | Mozilla Public Licence 1.1 | `53692a2ed6c6a2c6ec9b32dd0b820dfae91e0a1fcdf625ca9ed0bdf8705fcc4f` |

Expanded, English makes 123,699 forms and a graph of 350,328 bytes, and
Spanish 660,574 forms and 468,876 bytes (`dic2kd.py`, 3 December 2026).

A language more is its `.aff` and `.dic` here with their terms, a row in
this table, and a line in the Makefile naming its tag.
