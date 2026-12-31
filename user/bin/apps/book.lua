-- Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
-- kosmos: application
-- kosmos: copies nothing
-- kosmos: icon book
-- kosmos: name The Kosmos Book
-- kosmos: section System
-- kosmos: about The Kosmos Book: how the system works, from the kernel up
-- kosmos: folders none
-- The Kosmos Book, opened in JetSki.
--
--   book                 the contents
--   book using/files     a page, by its path inside the book
--
-- The book is in the image (`BOOK_FILES` in the Makefile), shown by binfs
-- as /Kosmos/Documentation/book beside the tutorials it links to. This
-- only asks the window manager to open JetSki on it and ends, so it never
-- draws a window: the Deskbar's "starting" button goes when this process
-- does. JetSki is on the disk, so a machine without it says so.

local BOOK = "/Kosmos/Documentation/book"

local page = tostring(args or ""):match("^%s*(.-)%s*$")
page = (page == "") and "index.html" or page
if not page:match("%.html$") then page = page .. ".html" end

-- A page name is a path inside the book: no climbing out of it.
if page:find("%.%.") or page:sub(1, 1) == "/" then
  print("book: not a page of the book: " .. page)
  return
end

if not fs.read(BOOK .. "/index.html") then
  print("book: this build does not include the book")
  return
end

local ok, why = fs.send("/Running/wm", { type = "launch", program = "JetSki",
                                         args = "file://" .. BOOK .. "/" .. page })

if not ok then
  print("book: " .. tostring(why))
end
