# 3. The library

[Contents](README.md) · Previous: [Getting started](02-getting-started.md) · Next: [Reading a comic](04-reading.md)

The library is every comic in the folders you gave ComicRedr, as covers.
It is where the app opens, and `Esc` from a comic brings you back to it.

![The library, with the selected book's details on the right](images/library.webp)

## Moving around

- The arrow keys (or `h` `j` `k` `l`) move from cover to cover; `PageUp`
  and `PageDown` move a screenful, `Home` and `End` go to the first and
  last cover.
- `Enter` opens the selected book or folder. With the mouse, one
  click opens a folder; on a book it selects the cover, and a
  second click opens it.
- In a narrower window (a phone, a tablet held upright, a small laptop
  window) there is no room for details beside the covers, so one click or
  tap on a book shows its details on a page of their own, with a **Read**
  button.
- `Tab` or `Shift+Tab` moves between the left sidebar and the covers.
  In a phone-wide window, with tabs along the bottom, they go to the
  next and previous tab.
- `Esc` backs out one step: out of an open collection, a folder or a search.

On a wide window the selected book's details sit beside the covers: its
cover, how far you are, a **Read** (or **Continue reading**, or **Read
again**) button, a star for [Favourites](#favourites), a tick for
[completed](#completed-comics), a pencil to [fix its facts](07-managing-comics.md#fix-a-comics-facts), its
[collections](#collections), its [bookmarks](06-bookmarks.md), the
file's path, and buttons to [see its details, reset it or delete
it](07-managing-comics.md) and to [mark it](#several-comics-at-once).
A selected collection shows a button to read its next book: the first
one not completed in the [order](#sort-the-library) the Collections tab is sorted
by, the order its books are listed in.

On the phone the tabs sit along the bottom, and a tap on a cover opens a
page with the same details:

| | |
|---|---|
| <img src="images/android-library.webp" width="260" alt="The library on an Android phone"> | <img src="images/android-details.webp" width="260" alt="A book's details on an Android phone"> |
| The library on the phone | A tap on a cover shows its details |

Small marks on the covers tell you where you are:

- a **thin bar** along the bottom: you are part way through it;
- a **green check**: it is [completed](#completed-comics), read to the end;
- an **amber star**: it is one of your favourites;
- a **number** on a collection or folder: how many comics are in it;
- a **tick**: it is [marked](#several-comics-at-once);
- a **cloud**: it is [on S3](13-s3-sync.md#the-cloud-on-a-cover).

## Keyboard shortcuts in the sidebar

Press `Tab` to give the left sidebar the keyboard focus. Each destination
underlines its letter: `R` for Reading, `B` for Books,
`C` for Collections, `H` for History, `F` for Folders and `M` for
Bookmarks (the **m** in Bookmarks, since Books already has `B`). Press
the letter, with or without Shift, to show that destination. The letters
work only while the sidebar has the focus and the underlines show.

![The focused sidebar underlines each destination's shortcut](images/sidebar-keys.webp)

For example, from the covers press `Tab`, `c`, `Enter` to go to
Collections and return the keys to its covers. `Tab` itself changes
focus without changing the destination. `↑` and `↓` (or `k` and `j`)
move through destinations while the sidebar has the focus; `Home` and
`End` select Reading and Bookmarks. `Enter`, `Esc`, `→`, or another
`Tab` returns to the covers. Clicking a cover, the search box or a
sidebar destination also leaves the sidebar's keyboard focus.

These sidebar letters are local shortcuts. In the covers, the reader,
the search box and dialogs, the usual keys and typing work as before.
On a narrow window with the tabs at the bottom, `Tab` and `Shift+Tab`
still cycle tabs; there is no sidebar to focus.

## Go to a tab from anywhere

`g` followed by the tab's capital letter goes straight to that tab, from
the covers, the sidebar or a comic you are reading, with no `Tab` first.
They are the sidebar's letters, typed with Shift after `g`:

| Keys | Tab |
|---|---|
| `gR` | Reading |
| `gB` | Books |
| `gC` | Collections |
| `gH` | History |
| `gF` | Folders |
| `gM` | Bookmarks |

For example, while reading press `gH` to close the comic and see your
History, then `gF` to get back to your folders. A comic open when you
press one closes first, as `Esc` would, and stays where you left it.
Holding the pointer over a tab shows its keys too.

## Bigger and smaller covers

`+` makes the covers bigger and `-` makes them smaller, a column fewer
or more with each press; `=` puts them back to the usual size. `Ctrl`
and the mouse wheel do the same, and so does a pinch on a touchpad or a
touchscreen: spread two fingers for bigger covers, pinch them together
for smaller ones.

Without a keyboard, and when a pinch is not for you, [Settings](12-settings.md)
has the same steps as buttons: open it with the gear while the covers
show, and under **Library → Cover size** tap the magnifier with the
plus or the minus. The covers behind the dialog change with each tap,
the line says how many there are in a row, and **Usual size** puts them
back.

Say a folder holds two hundred comics and you want to see more of them
at once: press `-` a few times until the covers are small. To look at
the covers properly, press `+` until they are big. The smallest covers
are just wide enough for the start of a title; the biggest are up to
three times the usual width (one cover a row on a phone).

Big covers are not always sharp. ComicRedr keeps each cover as a
picture 512 pixels wide. On a laptop screen that stays sharp all the
way up. A phone or a high-resolution screen packs two or three pixels
into each point, so a big cover there needs more pixels than the
picture has: it is the same picture stretched, and looks a little soft
at the biggest sizes. The pages [shuffle](#shuffle) shows are at most
512 pixels wide too, so the same holds for them. Open the comic to see
the page as it is.

Covers at the usual size look as they always did and take the same
memory. Small covers each take less, since many more of them fit on a
screen. You get back to the usual size with `=`, and also by stepping
back to it: after `+`, a `-` is the usual size again, exactly as if you
had never changed it.

The cover you selected stays in view while the size changes. The size
is the same on every tab of covers (Reading, Books, Collections
and Folders) and is remembered across restarts. The History and
Bookmarks tabs are lists and have no size to change, and neither `+`
nor `-` does anything while a cover's details fill the screen on a
phone. While the cursor is in the search box, `+` and `-` are typed
into it like any other character.

## The tabs

| Tab | What it shows |
|---|---|
| **Reading** | The books you have started, unfinished ones first, most recent first (or [sorted](#sort-the-library) your way, completed ones still last). See [Reading](#reading). |
| **Books** | Every book, in file order unless you [sort it](#sort-the-library). |
| **Collections** | Your own groups of books, including [Favourites](#favourites). |
| **History** | What you read, day by day. |
| **Folders** | Your comics as they are on disk, folder by folder. ComicRedr opens the library on this tab. See [Folders](#folders). |
| **Bookmarks** | Every bookmark in every book. See [Bookmarks and marks](06-bookmarks.md#the-bookmarks-tab). |

![The Reading tab: the books you have started](images/reading-tab.webp)

![The Books tab: every book, in file order](images/books.webp)

### Reading

A comic counts as started once it has been open for at least five minutes
in one go. Short looks do not add up, and time away from the app does not
count. ComicRedr still remembers the page you were on, so the next open
returns there. Comics already started stay on Reading.

#### Mark a comic as started

To add a comic straight away, select its cover and type `gb`. Type `gb`
again to mark it **not started** and take it out of Reading; its saved
page, bookmarks and completed mark stay. For example, you can take a
comic you only browsed out of Reading, then open it later at the same page.
A fresh five-minute sitting adds it back automatically.

You can also use **Reading started: mark or take the mark off** in the
library's ⋮ menu with a comic selected, or the open comic's ⋮ menu.
The open-book button in a cover's details does the same, including on
Android. With several covers selected, **Started** marks them all;
when they are all started, **Not started** takes them all out.
In the library the notice offers **Undo** (`u`). These marks travel in
the comic's sidecar, so another device sees the same choice.

#### Clear the Reading list

To start over with an empty Reading tab, type `E` (for erase), or open the menu
(⋮ in the header) and pick **Clear the Reading list…**. ComicRedr asks
first, saying how many comics it will clear; **Cancel** has the focus,
so `Enter` clears nothing by accident, and `Alt+L` (or the **Clear**
button) goes ahead. Every comic then starts unread again:

- where you were in it is forgotten, so it opens on its first page;
- its started mark and [completed mark](#completed-comics) go, either way;
- its bookmarks, its reading history and its collections stay.

![The question before the Reading list is cleared, with Cancel focused](images/clear-reading.webp)

The clearing goes into each comic's sidecar, so another device that
reads the sidecar (a shared folder, or [S3 sync](13-s3-sync.md)) drops
its own place in those comics too. A place saved after the clearing,
on any device, counts again as usual. There is no undo.

### How comics are named

There are no series in ComicRedr: your folders are the structure, and
the folder a comic is directly in names it. A comic at
`Comics/Batman/Batman 181.cbz` is called *Batman #181* — the folder
gives the name, and the issue number comes from the file name or the
comic's own `ComicInfo.xml`. A file name that is only a number is the
issue: `Comics/Batman/181.cbz` is *Batman #181* too.

The rest of what a name is made of — the issue's own title, the year,
the writers and artists — is read from `ComicInfo.xml` when the comic
has one, and from the file name otherwise: `All Top Comics 6 (1959).cbz`
becomes issue 6 of *All Top Comics*, from 1959.

A comic directly in a library folder (`Comics/All Top Comics 6.cbz`),
or one opened from outside the library, goes by its file name or
`ComicInfo.xml`, as just described. To change what a comic is called,
rename its folder (or its file) on disk; to fix the facts inside it,
[fix them in the app](07-managing-comics.md#fix-a-comics-facts).

### Folders

The Folders tab shows your library folders, and inside them their
subfolders and comics, as they are on disk. The library opens on it.

With a single library folder (`~/Comics` for most) the tab starts inside
that folder, with its subfolders and comics: a list of one folder would
only be a step in the way. `Backspace`, or **Folders** in the path at the
top, goes up to the list of library folders, where the folder's details
can [take it out of the
library](#adding-rescanning-and-taking-out-folders); the tab stays there
until you go into a folder or choose the tab again. With several library
folders the tab starts on that list.

![The list of library folders, here the one: Comics](images/folders.webp)

- `Enter` goes into a folder; `Backspace` goes up one level.
- The path at the top shows where you are; click any part of it to go
  there.
- Choosing the Folders tab again takes you back to the top: inside your
  library folder when you have just the one.
- Add, move or delete comics in your file manager and the tab follows
  along while it is open.
- The same comic in two folders (say `xman/Nancy.cbr` and a copy in
  `Unread/xman/`) shows in both. It is one comic to the library, so your
  place and bookmarks are shared, and the other tabs show it once; open,
  move or delete it from a folder and that folder's copy is the one used.

Moving or renaming a comic also keeps its cached cover. For example, move
`Unread/Saga 01.cbz` to `Read/Saga 01.cbz`, or rename it: the next scan
reuses the cover. Copies share it too. ComicRedr recognises the comic by
its contents, so two different comics both called `Issue 01.cbz` keep
their own covers. A missing cached cover is made again on the next scan
(`R`).

![Inside a folder: its subfolders](images/folders-inside.webp)

#### Filter the library

Press `F`, or tap the funnel at the search box's right end, to show only
some of your comics. The filter works on every tab that lists comics:
the Folders tab, Books, Reading, Collections, History and
Bookmarks alike.

- **Type**: CBZ, CBT, PDF, EPUB, image folder or single image. Only the
  types your library has are offered. Pick one or several; none picked
  means every type.
- **Size**: under 10 MB, 10 to under 50 MB, 50 to under 200 MB, or
  200 MB or more. A folder of page images counts all its pages together.
- **Modified**: the file's own date, as your file manager shows it: the
  last 24 hours, 7 days, 30 days or 12 months, or over a year ago.
- **Completed**: **Completed or not** shows them all, **Completed only**
  the comics you have [read to the end](#completed-comics), and **Not
  completed** hides those, which leaves what is still to read.
- **Length**: how many pages a comic has: under 24 pages (a single
  issue or a short story), 24 to 63, 64 to 199, or 200 pages or more (a
  thick collection or a whole volume).

The covers behind the window update as you pick. From the keyboard,
`Tab` moves between the choices and `Space` picks one; `c` is
**Clear all**, and `Esc`, `d` or **Done** closes the window (the window
has nothing to type into, so the letters work without `Alt` too). The
five combine, and they combine with the search too: PDFs from the last
week with "love" in the title is `F`, PDF, Last 7 days, then `/` and
`love`. To see only what you have not read yet, `Y` is the whole
detour in one key: it turns the Completed part to **Not completed**,
press it again for **Completed only** and a third time for every comic,
with a notice saying where it is. (`F`, `Tab` to **Not completed**,
`Space`, `Esc` does the same.) A comic you then mark completed leaves
the tab at once and the cover next to it is selected, so `y`, `y`,
`y` ticks off one after the other, and `Enter` opens what comes next.
(After **Undo** the comic is back and the selection stays where it
is.) For the thick volumes only, tap **200 pages or more** under
**Length**, or press `Tab` until it is ringed and `Space`.

On the Folders tab a subfolder with nothing that passes is hidden, and
a folder's count is of the comics that pass. An open collection
stays open when the filter hides every comic in it: clear the filter to
see them again, or press `Esc` to go back to the groups. While a filter
is on, the line under the search box says what it lets through: tap a
part to change it, its x to take it off, or **Clear filter** for all of it.
An empty tab says when nothing matches the filter, including History
and Bookmarks; clearing it brings the hidden rows back.
**Clear all** in the window does the same. The funnel in the search box
is filled while a filter is on. The filter stays until you clear it,
across restarts — and it holds on every tab: a comic marked completed
leaves the Reading tab too, for instance, not just the Folders tab.

![The filter over the Golden age folder, PDFs only](images/filter-dialog.webp)

![The Golden age folder filtered to PDFs: only the folder holding its PDF stays](images/filter.webp)

#### Sort the library

Every tab that lists comics can be sorted: Reading, Books, Collections,
Folders and Bookmarks. Each keeps an order of its own, so the Books tab
by size and the Folders tab by name is fine. Press `gS` on the tab, or
click the **Sort:** button at the right end of the line under the search
box (**Sort: Name, A to Z** until you pick another), and pick an order:

| Order | Comes first | Letter |
|---|---|---|
| **Name** | A to Z, by file name (numbers counted as numbers, so 2 before 10) | `N` |
| **Added** | the comic added to the library last | `A` |
| **Last read** | the comic you read last | `L` |
| **Modified** | the newest file, by its date as your file manager shows it | `M` |
| **Size** | the biggest file | `S` |
| **Pages** | the comic with the most pages | `P` |
| **Issue** | volume, then issue number (issue 10 after issue 9; specials like *Annual*, with no number, last) | `I` |
| **Year** | the newest comic, by the year it came out | `Y` |

Each letter picks its order pressed on its own (the window has nothing
to type into) or with `Alt` held. **Reverse** (`r`, or `Alt+R`) turns the
order round: oldest first, smallest
first, Z to A. The covers behind the window move as you pick; `Esc`,
`d` or **Done** closes it.

Without the window:

- `go` sorts by the next order in the list (after **Year** comes
  **Name** again), and
- `gO` turns the order round.

A notice along the bottom says what the tab is sorted by now.

Each tab starts in the order it always had: file name, except Reading,
which starts with **Last read**. What the order does on each tab:

- **Folders**: subfolders stay before the comics and follow the same
  order, each judged by its own first comic: sorted by **Last read**, the
  folder holding the comic you read last comes first.
- **Reading**: completed comics stay after the others, each part in the
  order.
- **Collections**: the collections go by their first comic in the order
  (by **Name** they are A to Z), and the comics in an open collection, the
  Favourites among them, follow it too. So does everything that goes on
  with a collection: **Read** (or **Continue**) in its details and its
  cover are its first comic not completed in this order, the list of its
  comics in the details is in this order, and opening it selects that
  comic.
- **Books**: every book in the order.
- **Bookmarks**: comic by comic in the order, each comic's bookmarks
  from its first page on.

History stays in the order you read. A comic that has no value for the
order (one you never opened, sorted by **Last read**, or one without a
year) goes after all the others, whichever way round. The orders stay
across restarts, work together with the filter and the search, and
travel in a [settings file](12-settings.md).

For example, to see what you read lately on the Folders tab: `gS`, `l`,
`Esc`. To find the thick volumes among all your books: the Books tab,
then `gS`, `p`, `Esc`.

![The sort window over the Golden age folder, sorted by pages](images/sort-dialog.webp)

### History

The History tab lists every time you sat down with a comic, grouped by
day: when you started, how long you read and how many pages you saw.
Coming back to the same book within two minutes, even after a brief
interruption, continues the sitting and its page count. A lone quick
glance (one page for a few seconds) is not listed. Click a row to open
the book where you left off.

![The History tab](images/history.webp)

Settings → **Clear reading history** empties it. Your positions,
bookmarks and collections stay.

## Search

Press `/` (or click the search box) and type. The covers narrow down as
you type. Every word has to match somewhere in the title, issue,
year, writers, artists or file name, ignoring case, so `top 1959`
finds *All Top Comics 6*. A collection or folder stays when its name or
any book in it matches. On the Bookmarks tab the search looks in your notes too.

`Enter` jumps to the first match; `Esc` clears the search.

![Searching the library](images/search.gif)

## Shuffle

Press `S` on any tab of covers (or the shuffle button at the top) and
each comic shows a random page from inside it instead of its cover, and
each collection or folder a random page of a random comic in it. It is a
nice way to rediscover what you have. `gs` (or the dice button beside
it) picks other pages, and `S` again brings the covers back. On a phone,
where there is no room for the dice, press shuffle twice. Opening a book
still starts where you left off, and shuffle stays on until you turn it
off, across restarts and on every tab.

![Shuffle: each comic shows a random page](images/shuffle.webp)

## A random unread comic

Can't decide what to read next? Press `ga` ("go to any") and a comic you
have not read yet opens at random. Unread here means not
[completed](#completed-comics) and not being read: a comic you only
looked into for a moment still counts, one on the Reading tab does not.
Press `ga` again, also while reading, for another one. The comic open
at that moment is never picked twice in a row.

The [filter](#filter-the-library) decides what can come up: with only
PDFs and under 30 pages picked in `F`, `ga` opens a short unread PDF.
Comics only on S3 are left out until they are downloaded. When nothing
unread is left, a notice says so. By touch it is **A random unread
comic** in the library's menu (⋮).

## Favourites

Press `*` on a cover (or in a comic you are reading) to add it to your
Favourites; press it again to take it out. The star in a book's details
does the same. In a comic `*` is always about the comic you have open,
also while its [page grid](04-reading.md#see-every-page-at-once) (`p`) or
[bookmark list](06-bookmarks.md#jump-between-bookmarks) (`M`) is up, and
the line at the bottom says which way it went.

`gf`, or the star at the top of the library, shows your Favourites (from
inside a comic, `gf` closes it first). There
`x` takes the selected comic out again, with an **Undo** in case it was a
slip: click it, or press `u` while the notice shows. The notice goes by
itself after about ten seconds, or as soon as another notice comes; from
then on `*` on the comic is the way back. (A notice that something went
wrong is the one kind that is never cut short: it stays its few seconds
and the next notice shows after it; when many go wrong at once, the
first two show and a third says how many more there were. `u` undoes what the notice on screen
offers, so it waits for the Undo to show.)

![The Favourites](images/favourites.webp)

## Completed comics

A comic you have read to the end is *completed*: its cover gets a green
check, its details say **Completed**, a collection and a folder count it
as read, and the [library filter](#filter-the-library) can show only the
completed ones or hide them.

- **Reading does it.** Read on to the last page of a comic (a key, a tap
  or a swipe that turns onto it; in two-page mode onto the last pair) and
  it is marked completed; the line at the bottom says so, unless it has
  something else to tell you just then. It stays completed when you read
  it again from the start. Several steps at once count as reading on too
  (`3l`, or `3` and `PageDown`, landing on the last page). Only reading
  on does it: jumping to the end to have a look (`G`, `G` and a page
  number, the page grid, the bar along the bottom, a bookmark, or taking
  up the place another device left the comic at) marks nothing.
- **`y` does it by hand.** On a cover, or in a comic you are reading,
  `y` marks the comic completed, and pressed again marks it not
  completed. Use it for a comic you read somewhere else, or to take the
  mark off one you only leafed through to the end. The tick in a book's
  details does the same. In a comic `y` is about the comic you have
  open, also over its page grid (`p`) or bookmark list (`M`).
- In the library the notice has an **Undo** (`u`), both ways.
- With comics [marked](#several-comics-at-once), `y` or **Completed** in
  the bar marks them all completed; when they all are, it marks them all
  not completed.
- A comic that is [only on S3](13-s3-sync.md) is left out, and the
  notice says so ("…; 2 are only on S3", or "Only on S3: download it
  first"): download it, then mark it.

For example, to tick off a run of issues you read on paper: on the
Folders tab go into their folder, press `Shift+End` to mark them all,
then `y`.

Opening a comic that is already on its last page does not mark it, so a
mark you took off stays off until you read on to the last page again;
then it is completed again.

**Without a mark, the page decides.** A comic nobody marked either way
counts as completed while it is left on its last page: that is how the
comics you had finished before ComicRedr knew of this got their check,
and how a comic you jumped to the end of and left there gets one. Go
back a page and it no longer counts. **A comic of a single page** is on
its last page from the moment it is opened, so it counts as completed
once you have opened it; `y` on it marks it not completed, and that
stays.

**Completed part-way.** A comic you mark completed in the middle is done
with: its cover loses the progress line, **Continue reading** in its
details becomes **Read again**, the Reading tab puts it after the comics
still being read, and it is not what a collection goes on with. It still
opens on the page you left it at.

The mark is kept [with the comic](11-your-data.md), so it follows it to
your other devices; when two devices disagree, the later change wins,
taking the mark off included.
[Reset everything](07-managing-comics.md#reset-a-comic) forgets it.

## Collections

A collection is a named group of books you make yourself: *To read
next*, *Lent to Sam*, *Space stories*. A book can be in any number of
them.

- In a book's details, click **Add to a collection**, then type a new
  name and click **Add** (or press `Enter`), or click one you already
  have.
- `gc` on a selected cover does the same without opening its details,
  and with [comics marked](#several-comics-at-once) it puts all of them
  in.
- `gc` in a comic you are reading asks the same question about that
  comic, so there is no need to go back to the library: halfway through
  an issue, press `gc`, type `To read next` and press `Enter`, and the
  line at the bottom says *Added to To read next*. `Tab` reaches the
  collections you already have, `Esc` leaves the comic where it was. It
  works the same with the [page grid](04-reading.md#see-every-page-at-once)
  (`p`) or the bookmark list (`M`) up, which stay open, and for a comic
  opened with `o` that is in none of your library folders.
- Wherever you ask, on a cover or in a comic, there is no need to wait
  for the question to show before typing the name: `gc`, `Lent to Sam`,
  `Enter` in one go works, and none of those letters does anything else.
  Only an accent made of two key presses (a dead key such as `´` then
  `e`) needs the question on screen first; typed sooner it comes out
  plain.
- Every collection you have is offered, also one that so far only holds
  comics from outside your library folders, except those the comic (or
  every marked comic) is in already.
- A collection the comic is in already is left as it is, and you are
  told *Already in To read next*. With several comics marked, the ones
  not yet in it are added and the line says how many: *2 comics added to
  Space stories; 1 was already in it*.
- Because that changes nothing, it also does not count as adding the
  comic anew when the comic's
  [sidecar](11-your-data.md#the-sidecar-beside-each-comic) travels: if you
  took it out of the collection on another device in the meantime, it
  goes out here too once that device's sidecar arrives. To keep it in,
  take it out here and add it again.
- Should the library be unable to save it, the line says so, and with
  several comics marked how many were added before it went wrong and how
  many were not (*1 comic added to Space stories; 2 not added: the
  library could not be updated*); the marks stay, so you can try again.
- If you close the comic, or open another, while the question is up, the
  name is not given to the wrong comic: nothing is added, and a line says
  so.
- The **x** on a collection's chip in the book's details takes the book
  out. So does `x` on the comic inside the open collection on the
  Collections tab, with an **Undo** (`u`) as in the Favourites; with
  comics marked there, `x` takes all of them out, and says so when none
  of the marked ones is in that collection.
- The Collections tab shows each collection as a cover; open one to see
  its books, listed in the tab's [order](#sort-the-library), with the
  first one not completed selected: the one **Read** opens.

### Unread: the comics that are new

Comics that turn up in your library folders and that ComicRedr has never
seen before go into a collection called *Unread* by themselves, so what
you just bought or downloaded is easy to find. Copy `Saga 61.cbz` into
`~/Comics` while the app runs (or before you start it), and a moment
later the Collections tab has *Unread* with Saga 61 in it.

- Opening the comic takes it out of *Unread*, also on your other
  devices once its sidecar gets there.
- Only what is new counts. A comic you move to another folder, rename,
  copy, or delete and put back is not new: its content was seen before.
  Nor is a comic you replace with a fixed-up file of the same name, or
  one that comes with a sidecar saying it was read on another device.
- The first time ComicRedr looks through a folder (on a fresh install,
  or a folder you have just added) it takes what is there as your
  library so far, so it doesn't fill *Unread* with every comic you own.
  New comics count from then on. The comics you had before this version
  count as seen too.
- Otherwise it is an ordinary collection: take a comic out with `x`
  inside it, or put one in with `gc`.

![Unread on the Collections tab](images/unread.webp)

Favourites is simply a collection called *Favourites*. Collections are
kept in each comic's [sidecar file](11-your-data.md) (a small hidden file
beside the comic that also holds your place and bookmarks), so they
follow the comic to your phone.

## Several comics at once

Hold `Shift` and move with the arrow keys to mark a run of comics, the way
a file manager does: every comic from where you started to the cover you
are on is marked, and going back the other way unmarks again.
`Shift+Home` and `Shift+End` mark to the first and the last cover. It
works on every tab of covers, and it is made for the Folders tab: walk
into a folder, press `Shift+End`, and every comic in it is marked.

- `Ctrl+A` marks every comic shown, so with a search or a
  [filter](#filter-the-library) only those that match; press it
  again to unmark them all.
- `V` marks or unmarks the selected cover and moves on, so you can pick
  comics that are not next to each other. A plain arrow key moves
  without touching the marks; a new `Shift` run adds to them.
- With the mouse, `Ctrl`+click marks or unmarks one cover and
  `Shift`+click marks everything from the selected cover to the one you
  click.
- On a phone, the button with a ticked list at the top turns taps into
  marking until you press it again. On any screen, **Mark to act on
  several** in a comic's details marks it and does the same, so a
  touchscreen needs no keyboard.

Only comics get marked; folders and collections in between are skipped.
Marked covers show a tick, and a bar over the covers says how many are
marked, with what you can do to all of them at once:

![Three comics marked with Shift and the arrow keys](images/marks.webp)

| Button | Key | Does |
|---|---|---|
| **All** | `Ctrl+A` | Mark every comic shown, or unmark them |
| **Favourite** | `*` | Put them all in your [Favourites](#favourites); **Unfavourite** when they all are |
| **Completed** | `y` | Mark them all [completed](#completed-comics); **Not completed** when they all are |
| **Move** | `gm` | [Move them to another folder](#move-comics-to-another-folder) |
| **Collection** | `gc` | Put them all in a [collection](#collections), new or one you have |
| **Reset** | `X` | [Reset](07-managing-comics.md#reset-a-comic) them all: redo panels, or everything |
| **Delete** | `gd` `Shift+Delete` | [Delete](07-managing-comics.md#delete-a-comic) them all, after asking once |
| **Upload to S3** | `gu` | [Upload](13-s3-sync.md#uploading-comics) the ones not on S3 yet |
| **Download** | | Download the ones only on S3 |
| **Remove from S3** | `gU` | [Take them off S3](13-s3-sync.md), keeping them here |
| **Clear** | `Esc` | Unmark them all |

The S3 buttons only show once [S3 sync](13-s3-sync.md) is set up.
Each action asks once for the whole lot, not once per comic.
The marks go once it is done; if you cancel, they stay.

For example, to clear out a folder of comics you have finished: open it
on the Folders tab, press `Shift+End`, then `gd`. The dialog lists them,
with how much space they take together, and **Cancel** is selected, so
check the list and click **Delete 7 for good**.

`gm` and `gc` also work with nothing marked: they act on the selected
cover.

### Move comics to another folder

`gm`, or **Move** in the bar, moves the marked comics (or the selected
one) to another folder of your library. A list of every folder in the
library opens, empty ones too, with the folder you are in picked:

- Type part of a folder's name to shorten the list, `↑` `↓` to pick
  one, and `Enter` moves them there. Words can come in any order:
  `marvel 80` finds *Comics/Marvel/1980s*. You can also click a folder,
  then **Move to …**.
- **New folder** (`Ctrl+N`) makes a folder inside the picked one, asks
  for its name, and moves the comics into it.
- `Esc` or **Cancel** moves nothing, and the comics stay marked.

![Moving three comics: the folder list, narrowed by typing](images/move.webp)

Each comic takes its sidecar with it, so your place, bookmarks, panels,
collections and S3 sync stay as they were. A comic that is a folder of
pages moves as one folder. If a comic of the same name is in the folder
already, ComicRedr asks once for all of them, with **Cancel** selected:
**Skip those** leaves them where they are and moves the rest,
**Replace** deletes the ones in the folder for good and moves yours in.
Two marked comics that share a name never replace each other: the first
moves, the second stays where it was, and the notice says so.

For example, to file the comics you have read: walk into the folder on
the Folders tab, mark them with `Shift` and the arrows, press `gm`, type
`read`, and press `Enter`.

## Adding, rescanning and taking out folders

- `A`, or the folder button at the top, adds another folder.
- `R`, or the rescan button at the top of the Folders tab (on a phone
  inside a folder, **Rescan the library folders** in the menu ⋮), rescans
  the library folders. You rarely need it: ComicRedr notices new, changed and
  deleted comics by itself.
- To take a folder out of the library, select it in the list of library
  folders (the top of the Folders tab, or one `Backspace` up from it
  when you have a single library folder; on a phone, hold your finger on
  it) and press `gA`, or
  click **Take out of the library (the files stay)** in its details.
  Your comics are not touched, and the notice that says so has an
  **Undo** (`u`): the folder is in the library again and its comics are
  found as before, with their positions, bookmarks and collections.
- When a library folder cannot be read, because its drive is not plugged
  in or the NAS is off, its comics stay in the library with their
  places, and the count at the bottom (`g!`) names the folder. They open
  again once it is back.
- Comics kept elsewhere, on a NAS or another disk, can be linked in: a
  link (a symlink, made in your file manager or with `ln -s`) to a comic
  or to a folder of comics inside a library folder is listed like the
  real thing.

The first scan reads each comic once, about a tenth of a second a book on
a laptop.
After that, starting the app only checks what changed. The line at the
bottom shows the scan's progress. When a file can't be read (a broken
download, a text-only ebook), it says how many; click that, or press
`g!`, to see each file and why. Panels are only looked for in the
comic you have open, never across the whole library (see
[how panels are found](05-guided-view.md#how-panels-are-found)).

[Contents](README.md) · Previous: [Getting started](02-getting-started.md) · Next: [Reading a comic](04-reading.md)
