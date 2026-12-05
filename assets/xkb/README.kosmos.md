# Keyboard layouts, vendored

The files Kosmos's keyboard layouts are made from (`docs/keys.md`, K1). Each
is byte for byte what its project released. Nothing reads them at run time:
`tools/xkb2keys.py` resolves a layout's `include`s, names every keysym by
its code point and writes one `.keys` file a layout - `build/keys/latam.keys`
and the rest - which the Keymap Kit (`user/kits/keymap/`) parses.

**xkeyboard-config 2.48**, the layouts X and Wayland read, fetched on 5
December 2026 from
`https://www.x.org/releases/individual/data/xkeyboard-config/`. The
tarball's signature checked good against Sergey Udaltsov's key
(`FFB4CCD275AAA422F5F9808E0661D98FC933A145`); the tarball's SHA-256 is
`b77041324f0109f77161ee43743fe04baa485866af8460d31e476ad3f7648fd5`. Under the
terms in `COPYING`, MIT-style.

- `symbols/latam`, `symbols/es`, `symbols/us`: the layouts Kosmos makes -
  `latam(basic)`, `es(basic)`, `us(basic)` and `us(intl)`.
- `symbols/latin`, `symbols/level3`: what those include - the common Latin
  keys, and Right Alt as AltGr.
- `symbols/pc`: what xkb's rules put under every layout (`pc+latam`). Of
  its `pc105` only the keys that type a character are read - Escape, Tab,
  Backspace, Return, Delete, Space and LSGT - and not its includes.
- `keycodes/evdev`: which key each of xkb's names is, by Linux's number plus
  8. The Keymap Kit's own table of names is held to it by `test_keymap`.

**libX11 1.8.14**, fetched the same day from
`https://www.x.org/releases/individual/lib/`, signature good against Alan
Coopersmith's key (`3AB285232C46AE43D8E192F4DAB0F78EA6E7E2D2`); SHA-256
`bbc78c46217174655c2b32b138ad119f3ac15f50808b4d0b3a2677a4b1afc950`.

- `compose/Compose.pre`: the source of `en_US.UTF-8/Compose`, every
  sequence of keys that makes a character. Kosmos reads the pairs that
  start with a dead key. Under `compose/COPYING`.

**xorgproto 2026.1**, fetched the same day from
`https://www.x.org/releases/individual/proto/`, signature good against Alan
Coopersmith's key; SHA-256
`f9bfe4a9ed8c8ab9d2a3b0d49797f046052dadd06b7a8b45dbffaffb137e8290`.

- `keysyms/keysymdef.h`: every keysym's name, number and code point. Under
  `keysyms/COPYING`, which is the package's `COPYING-x11proto`.

| file | SHA-256 |
| --- | --- |
| `COPYING` | `fc03f6535d16b3fe9beece45b84214a37e6ca4b6550c03cadaed7e1b951fb294` |
| `symbols/latam` | `5040c4684ae4a5e0d45acdd58a8c96ce4aa3ebf5888feb7f60d0314934c9a6a9` |
| `symbols/es` | `5f56c53ce9d35c5ec9457f6f6850e459f11c55071555cd5dd8507561aa14dfbd` |
| `symbols/us` | `d70b84ee6b8bc7aa796690d5e93d6a7382d919ddca03f3b05338efc3a4aa2739` |
| `symbols/latin` | `442253255e7aade71aab3caf325041cd2242d248ce856252e7eb364fef30b91b` |
| `symbols/pc` | `e2e1c1501d8eedf2ba41ca153e244edf29ff8d7d83f9fa1a20d07d4729421794` |
| `symbols/level3` | `cdeddada22f8593f89cb8693d728dc02a24abef92d62cf0ce61c4f947b6d47d0` |
| `keycodes/evdev` | `5f48b3c4c5f6d7db41699bc1e7c714743508ee22fe2948640d3660b2c438d4f9` |
| `compose/Compose.pre` | `cba1921a6b927218a9d4c2888454ec4970ce976842ba7a6a1dc018220bf55ac0` |
| `compose/COPYING` | `eda0c2ed1cae0280c7fe79762eaad8ad31c044afc64e71e92ef2c6f3cd7bc395` |
| `keysyms/keysymdef.h` | `292e94a8493c78d32d32f9c56c2db803a214189313093e57aebd7506ebf0cc47` |
| `keysyms/COPYING` | `da835951edc6e3b8d168d6afe7447c65d0b9a99937293cf3f288bba8244a9f86` |
