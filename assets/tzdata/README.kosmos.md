# The tz database, vendored

IANA's time zone database, release 2026f, as its two tarballs ship it, for
the zones Kosmos keeps time by (`docs/timesync.md` T5). Every file here is
byte for byte what the release carries; nothing is changed.

- The data: the region files `africa` to `southamerica`, `etcetera`,
  `backward` (the old names, as links), `zone1970.tab` (the zones people
  choose from), `iso3166.tab`, `version` and `NEWS`.
- The code, for the build: `zic.c`, `private.h` and `tzfile.h`. The build
  compiles `zic` on the host from them, writing the two headers tzcode's
  own Makefile writes (`version.h`, `tzdir.h`), runs it with `-b slim`,
  and packs what it writes into `zoneinfo/zones` (`tools/tzpack.py`).

All of it is in the public domain (`LICENSE`).

Fetched on 14 December 2026 from `https://data.iana.org/time-zones/releases/`:

| file | SHA-256 |
| --- | --- |
| `tzdata2026f.tar.gz` | `01b4a91cec5167ed48c11e8ab78f2048cead78ce94b0cafcad0ae8c5a3044d3d` |
| `tzcode2026f.tar.gz` | `5a18da01393679ef2559214dc687563f7f3d05691f6f58b7fbc0166f3e796cd6` |

A new release is its files copied here over these, the table above, and
`make test`.
