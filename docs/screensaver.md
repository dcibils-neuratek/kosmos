# The screensaver: the solar system as it is right now

Diego, 1 December 2026: "can we do a live screensaver with the design of the
wallpaper with the planets in which the planets are positioned exactly as
they are currently in space?", "we can use the code from the planets app
perhaps?", and then "i want the screensaver to be as real as possible with
textures from real planets", "so you look at the screensaver and it looks
as if you are looking at space!" - and, after the first mockup showed one
planet at a time: "the mockup is nice for the screensaver but i want the
full solar system", and then "the screensaver needs to do closeups of
every planet and the sun every x amounts of seconds to be interesting",
"it needs to move and to showcase the amazing solar system in a nice way".

This is the feature set, the architecture and the decisions, written before
any code, as every new application is (`CLAUDE.md`, *How to work here*). The
mockup is `screensaver.html`. It renders the real textures with the planets,
the Sun, the Moon and the Milky Way where they are at the moment the page is
opened. The diagram is `screensaver-architecture.png`, rendered from
`screensaver-architecture.html`.

**Status: agreed on 1 December 2026** - Diego, on the mockup with the whole
system and the round of close-ups: "i love the screensaver mockup!" - with
the remaining decisions as recommended (real time; 13 seconds a body).
Nothing is built.

---

## What a person can do

1. **Leave the machine alone and look at the whole solar system.** After a
   few idle minutes the screen fades to black and opens on the Sun with all
   eight planets round it, each on a faint line of its orbit and named
   beside it, and the Milky Way behind. Then the camera flies in to the
   Sun, circles it, and flies on to Mercury, Venus, Earth and the Moon,
   Mars, Jupiter, Saturn, Uranus and Neptune in turn - 13 seconds at each,
   7 seconds flying between - and pulls back out to the whole system. A
   round is about three and a half minutes, and it never cuts: one camera,
   always moving.
2. **See it as it is now, not as a picture.** Everything on screen is true
   for this minute:
   - each planet's position round the Sun, from JPL's orbital elements;
   - the side of each planet the Sun lights, so Earth's day and night line
     is the one on the planet at that moment, with the night side's city
     lights showing;
   - the face each planet turns to us, from its real rotation;
   - the Moon at its real place and phase beside Earth;
   - the Milky Way behind, in its true direction in the sky;
   - Saturn's rings tilted as they really are, and every planet's phase -
     full, half, crescent - as it really looks from where the camera is.
3. **Real pictures of the real planets.** Every surface is a map made from
   spacecraft images: Earth's land, oceans, clouds and lights at night;
   the Moon's craters; Mars; Jupiter's bands; Saturn and its rings, which
   cast their shadow. Uranus and Neptune look almost featureless, because
   they are.
4. **Distances shortened and planets enlarged, the same for all of them.**
   At true scale Neptune is 30 times as far out as Earth and Earth would be
   less than a pixel. So the distance from the Sun is the real one to the
   power 0.4 and each planet's size the real one to the power 0.45, which
   keeps the order of both. Directions, places on the orbit, tilts and
   lighting stay true.
5. **Know what you are looking at.** One quiet line in a corner: the
   date and time, and that distances are shortened and the planets enlarged. The credit
   for the pictures is shown there too, for the first few seconds.
6. **Wake the machine with any key or a move of the pointer.** The
   screensaver fades out, and that first key or click goes nowhere, so
   nothing is typed into the window underneath.
7. **Choose when it starts, or turn it off.** Preferences, Appearance,
   *Screensaver*: Start After (Never, 1, 2, 5, 10, 15 or 30 minutes; 5
   unless changed), and a Preview button.
8. **Lock as before.** The lock's *Lock after* is unchanged. When the lock's
   time comes while the screensaver is showing, the lock takes the screen,
   and waking shows the lock.
9. **Keep it off while something plays.** A window that holds the idle lock
   off today (`hold_idle`: a film, a game) holds the screensaver off too.

## What it is made of

| Piece | Supplied by | New? |
|---|---|---|
| Where the planets are | `solar/sim.lua`, Solar's simulator: JPL's J2000 elements | No. Solar is its first user |
| Where the Moon is, and how each body is turned | a small library, `sky.lua`: the Moon's position (Meeus's short series) and each body's pole and rotation (the IAU's elements) | **New**, beside `sim.lua`, which stays untouched |
| Drawing spheres with pictures on them, lit by the Sun | the **3D Kit** on Vulkan, which already draws Flight's terrain with satellite photographs on it; `lavapipe` draws the same without a GPU | **Grows**: see below |
| The pictures | Solar System Scope's maps, CC BY 4.0, made from NASA's spacecraft data | **New**, a package |
| Idle time | the window manager, which already counts it for the lock (`lock.lua`, `last_touch`) | No |
| Starting a screensaver, covering the screen, waking | the window manager: a *saver* layer, beside the lock's | **New**, in `wm` |
| The screensavers there are | files in `/Kosmos/Screensavers`, as looks are in `/Kosmos/Themes` | **New folder**, `user/screensavers/` |
| The screensaver itself | `user/screensavers/space.lua`, in Lua: the round of shots, the camera, the corner line | **New** |
| The setting | `settings.lua`'s Appearance page, a *Screensaver* group; `preferences.lua` tells `wm` | Two rows |

### What the 3D Kit has to learn

Flight already samples photographs on the GPU (`k3d_terrain.c`,
`k3d_vk.c`), and glTF models bring their own pictures (`k3d_glb.c`). What a
planet needs that nothing draws yet:

- **A sphere with an equirectangular map on it**: longitude across,
  latitude down, the shape every planet map comes in. A sphere mesh is a
  few lines; the pole's seam and the texture's filtering near it are the
  care.
- **Earth's night side**: a second picture, the lights, shown where the
  Sun is not. Its brightness follows the angle to the Sun, so the lights
  come on along the day and night line.
- **A cloud shell** a little above the ground, its picture as transparency,
  turning a little faster than the ground under it.
- **An atmosphere's rim**: a thin blue glow at Earth's edge, brighter
  towards the Sun. Venus gets a yellow one.
- **Saturn's rings**: a flat ring whose picture runs from inside to outside,
  with transparency. The planet's shadow falls on the rings and the rings'
  shadow falls on the planet. Both are a ray against a sphere or a plane in
  the shader.
- **The sky**: a sphere drawn behind everything, the Milky Way on its
  inside, turned from galactic coordinates into the ecliptic's so it is
  where it is in the real sky.
- **The Sun**: its disc where it really is, and the glare round it that a
  camera sees.

**Does another application want these?** Solar does, all of them: today it
draws its planets with procedural shading, and with these it would show the
real ones. Cafesa3D wants a textured sphere and a sky picture. Flight wants
a sky that is a photograph. So they go into the 3D Kit, with one door,
and the screensaver is their first user.

**Does something already supply them?** The positions of the planets:
`sim.lua`. Image textures on the GPU: the 3D Kit, for Flight. Decoding a
JPEG and a PNG: `gfx`. Idle time: the lock. Only the Moon's position and the
bodies' rotations are new, and they go in `sky.lua` so that Solar and Maps'
night sky can ask the same door later.

### The pictures

Solar System Scope's set (`https://www.solarsystemscope.com/textures/`),
"Distributed under Attribution 4.0 International license", which allows any
use with credit. Fourteen files, 8.3 MB:

| Body | Maps |
|---|---|
| Sun | surface |
| Mercury, Mars, Jupiter, Uranus, Neptune, Moon | surface |
| Venus | its clouds (the surface is never seen) |
| Earth | day, night lights, clouds |
| Saturn | surface, rings with transparency |
| The sky | the Milky Way and the stars, 8192 by 4096 |

2048 by 1024 for each body. That is sharp while a planet fills about a
third of a 1440-line screen, which is where the close-ups keep them. A closer
Earth on a 4K screen would want the 8K maps (decision 3).

**They are a package** installed on the disk, as WebKit is, rather than in
the system's image: 8.3 MB that the lean image and a machine without the
screensaver do not need. Solar would read the same files from the same
place. Their licence goes into `LICENSE` and About's Licences, and the
corner line credits them.

### Where everything is

`sky.lua` answers one question: for a time, where is each body and which
way is it turned.

- **The planets**: `sim.lua`'s positions, created with no stars and no
  belts, so it costs nothing worth measuring. JPL's approximate elements
  place them to within a fraction of a degree between 1800 and 2050.
- **The Moon**: Meeus's short series, a dozen terms, to about a tenth of a
  degree, which is far less than a pixel at any distance the camera goes to.
- **The Sun's direction from each planet**: the planet's position, reversed.
  So the phase - full, half, crescent - is the real one from where the
  camera is.
- **Rotation**: each body's north pole and its prime meridian's angle from
  the IAU's report (WGCCRE). Earth's turns with the sidereal time, so the
  longitude under the Sun is the real one: when it is noon in Montevideo,
  the screensaver shows the Sun over Montevideo.

### The view

The Sun in the middle, as a sphere with its own picture and a glare round
it, and the eight planets round it at their places for this minute. Each
orbit is the planet's own elements walked once round, drawn as a faint
line. The Moon sits beside Earth in its real direction, at its distance
enlarged with Earth. Each planet is lit from the Sun at the middle of the
scene, so the ones on the far side show their day and the near ones a
crescent.

### The round

One camera in one scene, never cut:

| Shot | How long | Where the camera is |
|---|---|---|
| The whole system | 26 s | 170 units out, 24 degrees above the plane, circling |
| The Sun | 13 s | 3.4 of its radii out, 10 degrees up, circling slowly |
| Each planet, outwards | 13 s each | between the planet and the Sun and 58 degrees off that line, so most of what shows is day; 4.4 radii out, 5.4 for Earth so the Moon is in the picture, 7.2 for Saturn and its rings; turning 1.6 degrees a second round it |
| Between shots | 7 s | eased from one shot to the next, lifted over the plane in an arc as high as a quarter of the way, so a long flight goes over the orbits |

The names on the planets show only on the whole system; in a close-up the
corner line names what is in front. The Sun's glare dims as the camera
nears it, or it would fill the screen.

### What travels where

Nothing streams between processes. The screensaver draws into its own
window, a Vulkan image the window manager composes, as Flight's is. The
pictures are read from the disk once, decoded by `gfx` and uploaded to the
GPU. The messages are one-shot: `wm` starting the screensaver, the window
covering the screen, and `wm` closing it on a key.

### C and Lua

`space.lua` is Lua. It decides where the camera is and which planet is
next, and asks `sky.lua` where everything is - a few hundred floating-point
operations a frame. All drawing is the 3D Kit's, in C and in shaders. The
JPEGs are decoded by `gfx` in C.

### The busiest path

A frame, at 30 a second, on the GPU: ten spheres of about 9,000 triangles
each (the Sun, eight planets, the Moon), Earth's cloud shell and the
atmospheres' rims, Saturn's ring, eight orbit lines of 360 points, the sky
and the Sun's glare. A planet covers a few hundred pixels, so the textures'
cost is small; the sky is most of the pixels. On the M700's HD 530
that is far inside what Flight draws for its terrain. The sky's 8K picture
is 128 MB uncompressed, so it is halved to 4096 by 2048 (32 MB) when it is
uploaded. That is still more than one texel per pixel on a 3440-wide
screen at the camera's field of view.

Without a GPU (QEMU's `lavapipe`) the same scene is drawn on the
processors. It will be slower, and a screensaver may drop frames there. It
is measured at S3 rather than guessed.

## The decisions, each with what is recommended

1. **What you see: the whole solar system (Diego's choice, 1 December).**
   Distances shortened and planets enlarged by one rule for all of them;
   everything else true.
2. **How fast time runs: real time (recommended), or a day a second.**
   In real time nothing moves but the camera and the planets' turning;
   at a day a second Mercury goes round in a minute and a half and Earth in
   six. The mockup has both.
3. **The pictures: 2K for each body and 8K for the sky, 8.3 MB
   (recommended), or 8K for Earth and the Moon as well, about 25 MB more.**
   2K holds up at the distances the close-ups use on a 1440-line screen.
4. **Where they live: a package on the disk (recommended), or in the
   image.** The package keeps the lean image lean and lets Solar share
   them.
5. **The credit: in the corner line for the first seconds of each run,
   and always in About's Licences (recommended).**
6. **The corner line: the date and time and a word on the scale,
   quiet (recommended), or nothing.**
7. **Thirty frames a second (recommended).** The motion is slow; sixty
   would double the work for nothing anyone sees.
8. **Solar with the same pictures: later, as its own change.** It is the
   obvious second user and the reason the kit pieces are shared. It is
   not part of this.
9. **The round: the whole system, then the Sun and every planet (Diego's
   ask, 1 December), 13 seconds each (recommended) or longer.** At 13
   seconds a round is three and a half minutes; 20 makes it five.

## How it is built, in steps

- **S1. The saver layer in `wm`.** Idle minutes reach a *saver* setting.
  `wm` starts the screensaver named in Appearance, its window covering the
  screen above everything but the lock. A key or a move closes it and is
  swallowed, and `hold_idle` holds it off. A test: a minute's idle and a
  probe program as the screensaver.
- **S2. `sky.lua`.** Positions and rotations, held by a host test against
  values worked out independently: JPL Horizons' positions for a handful
  of dates, the Moon's from the same, and the subsolar point on Earth at
  a known moment.
- **S3. The 3D Kit's planet.** A textured sphere, the night lights, the
  clouds, the rim, the rings and their shadows, the sky and the Sun, each
  with a picture a suite compares, on `lavapipe` in QEMU, and measured on
  the M700.
- **S4. `space.lua`.** The whole system, the orbits and names, the round
  of close-ups with its flights, and the corner line.
- **S5. Preferences and the package.** The *Screensaver* group, the
  pictures as a package, `LICENSE` and Licences.
- **S6. The lock after the screensaver.**

The screensaver joins the screenshot series when it lands (`CLAUDE.md`,
*A new application joins the picture*).
