# The Kosmos website

Static pages: HTML, one `style.css`, one `site.js`, and no build step.

| Page | What it says |
|---|---|
| `index.html` | What Kosmos is, with a short part on each subject |
| `security.html` | The small kernel, apps and your files, other protection, what is missing |
| `attacks.html` | The attacks the project makes on Kosmos, and what they found. Security links to it |
| `speed.html` | Kosmos and Linux on one PC, how the test worked, the desktop |
| `applications.html` | The apps, by what you do with them |
| `hardware.html` | What works today, processors and graphics included |
| `install.html` | The launchers, the USB stick, Terminal, the source |
| `limits.html` | What Kosmos doesn't do yet |
| `author.html` | Diego Cibils, in the first person |
| `philosophy.html`, `book.html` | Short pages that send old links to the book |

- `tools/site_publish.sh` adds `book/` and `phone/`, so links to the book don't open from this folder alone.
- With each release, change the version and the download links in every page.
- After a change to `style.css` or `site.js`, change the `?v=` in each page.
- The script also adds the IDE's and Cafesa3D's tutorials, which the book links to.
- No fixed-width fonts, no passive voice.
