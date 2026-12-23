#!/usr/bin/env bash
# Screenshots and animated GIFs for the usage guide (docs/guide/), taken
# from the release build under Xvfb and driven by real keys, the way the
# e2e scripts do it. The library is made of free comics only: the
# public-domain books of test/manifests/corpus.manifest.toml and Pepper&Carrot
# episode 6 by David Revoy (CC BY 4.0), fetched from peppercarrot.com.
#
#   python3 detector/fetch_corpus.py --skip-model   # once, for test/corpus/
#   tool/guide_shots.sh [section...]             # all sections by default
#
# Sections: library sidebar filter marks unread reader guided guided-more parts keys touch
# bookmarks details dialogs reading-clear history s3 empty. They run in that order and later ones
# lean on what earlier ones did (a started book, a bookmark), so run a
# single section only after a full run. E2E_SKIP_BUILD=1 reuses the build.
#
# The android-*.webp pictures are not made here: they were taken by hand
# on the Android 14 emulator (APK_ABI=android-arm64,android-x64 make apk)
# with adb exec-out screencap, from the same comics with their sidecars
# pushed to /sdcard/Comics, and scaled to 540 px wide.
# android-guided.gif is adb shell screenrecord --size 540x1200 of taps on
# the right edge in guided view, made into a GIF like the ones here at 300 px.
#
# Needs: Xvfb, xdotool, ImageMagick, ffmpeg, gifsicle, sqlite3, and cwebp
# or an ImageMagick that writes WebP.
# Output: docs/guide/images/*.webp and *.gif; raw captures in build/guide/.
#
# The app's HOME for the pictures is /tmp/comicredr-guide/home (GUIDE_HOME
# for another), never a folder of the checkout: the ? help and Settings
# show the data and library folders in full, and a path under the checkout
# puts the name of whoever took the pictures into them. Keep GUIDE_HOME
# free of names too. Nothing else that is drawn knows where the checkout
# is: the comics are copied into that HOME and opened from there.
set -euo pipefail
cd "$(dirname "$0")/.."

out=build/guide
img=docs/guide/images
corpus=test/corpus
home=${GUIDE_HOME:-/tmp/comicredr-guide/home}
comics="$home/Comics"
db="$comics/.comicredr/comicredr.sqlite"
app=build/linux/x64/release/bundle/comicredr
sections=("$@")
[[ ${#sections[@]} -gt 0 ]] ||
  sections=(library sidebar filter marks unread reader guided guided-more parts keys touch bookmarks details dialogs reading-clear history s3 empty)
mkdir -p "$out/raw" "$img"

[[ -n "${E2E_SKIP_BUILD:-}" ]] || flutter build linux --release

# The library: renamed copies, so titles read well in the reader. The
# folder a comic is directly in names it (folderSeries), so each comic sits
# in a folder of its series inside an age folder: "Golden age/All Top
# Comics/All Top Comics 6 (1959).cbz" reads "All Top Comics #6", where a
# comic directly in "Golden age" read "Golden age #6". The age folders stay,
# so the Folders tab still has a level of folders to show and walk into.
# shelf AGE SERIES SRC NAME: copies corpus file SRC to AGE/SERIES/NAME.
shelf() {
  mkdir -p "$comics/$1/$2"
  cp "$corpus/$3" "$comics/$1/$2/$4"
}
if [[ ! -d "$comics" ]]; then
  shelf "Golden age" "All Top Comics" golden-age/all-top-comics-6.cbz "All Top Comics 6 (1959).cbz"
  shelf "Golden age" "International Comics" golden-age/international-comics-004.cbz "International Comics 4 (1947).cbz"
  shelf "Golden age" "Mercy for Millions" golden-age/mercy-for-millions.cbz "Mercy for Millions (1945).cbz"
  shelf "Golden age" "Weird Comics" golden-age/weird-comics-004.cbz "Weird Comics 4 (1940).cbz"
  shelf "Golden age" "First Love Illustrated" golden-age-pdf/first-love-illustrated-078.pdf "First Love Illustrated 78 (1957).pdf"
  shelf "Strange tales" "This Magazine Is Haunted" pre-code/this-magazine-is-haunted-008.cbz "This Magazine Is Haunted 8 (1952).cbz"
  shelf "Strange tales" "Strange Suspense Stories" pre-code/strange-suspense-stories-005.cbz "Strange Suspense Stories 5 (1953).cbz"
  ep="$comics/Pepper&Carrot/Episode 6 - The Potion Contest"
  mkdir -p "$ep"
  for i in 01 02 03 04 05 06 07 08 09; do
    curl -sfL -o "$ep/page-$i.jpg" \
      "https://www.peppercarrot.com/0_sources/ep06_The-Potion-Contest/low-res/en_Pepper-and-Carrot_by-David-Revoy_E06P$i.jpg"
  done
fi

export DISPLAY=:95
Xvfb "$DISPLAY" -screen 0 1280x900x24 >/dev/null 2>&1 &
xvfb=$!
pid=
trap 'kill $pid $xvfb 2>/dev/null || true' EXIT
# Xvfb takes a moment to listen, and with GDK_BACKEND=x11 the app dies on
# a display that is not there yet ("cannot open display").
for _ in $(seq 1 100); do xdotool getdisplaygeometry >/dev/null 2>&1 && break; sleep 0.1; done
xdotool getdisplaygeometry >/dev/null 2>&1 || { echo "Xvfb did not come up on $DISPLAY" >&2; exit 1; }

key() { xdotool key --delay 90 "$@" 2>/dev/null; sleep "${KS:-1.2}"; }
typ() { xdotool type --delay 70 "$1"; sleep 0.6; }
click() { xdotool mousemove "$1" "$2" click 1; sleep "${3:-1.2}"; }
park() { xdotool mousemove 1279 300; sleep 0.3; }
q() { sqlite3 -batch -noheader -cmd ".timeout 10000" "$db" "$1"; }
# still NAME [WxH]: the window as it is, as WebP.
grab() { import -window root -crop "${2:-1280x720}+0+0" "$out/raw/$1.png"; }
# webp IN OUT: cwebp, or without it ImageMagick's WebP writer (the same
# libwebp) at the same quality.
webp() {
  if command -v cwebp >/dev/null; then
    cwebp -quiet -q 82 "$1" -o "$2"
  else
    "$(command -v magick || echo convert)" "$1" -quality 82 "$2"
  fi
}
still() {
  grab "$@"
  webp "$out/raw/$1.png" "$img/$1.webp"
}
# rec NAME SECONDS [WxH]: records the screen in the background; then drive
# the app and call gif NAME to turn it into a small looping GIF.
rec() {
  ffmpeg -loglevel error -y -f x11grab -framerate 15 -video_size "${3:-1280x720}" -i "$DISPLAY" -t "$2" "$out/raw/$1.mkv" &
  recpid=$!
  sleep 0.8
}
gif() {
  wait "$recpid" || true
  ffmpeg -loglevel error -y -i "$out/raw/$1.mkv" -vf \
    "fps=${3:-8},scale=${2:-640}:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=96:stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle" \
    -loop 0 "$img/$1.gif"
  gifsicle -O3 --lossy=80 --batch "$img/$1.gif" 2>/dev/null || gifsicle -O3 --batch "$img/$1.gif"
}
# launch HOME [ARG...]: the app in the background with that home and
# nothing of whoever takes the pictures in reach. Without a session bus it
# cannot ask their keyring, which made the S3 picture say "A secret key
# is saved in the keyring" and would let a Return in that dialog save over
# their real secret key. The bus address is set to a socket that is not
# there, not unset: with the variable unset D-Bus looks for the bus at
# $XDG_RUNTIME_DIR/bus, where a desktop session has it, and finds the
# keyring all the same. Without their XDG folders the app reads and
# writes under the home given; and GDK_BACKEND=x11 opens the window in
# Xvfb, not on a Wayland desktop.
launch() {
  local h=$1
  shift
  env -u XDG_DATA_HOME -u XDG_CONFIG_HOME -u XDG_CACHE_HOME \
    DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent/comicredr-no-session-bus \
    HOME="$h" GDK_BACKEND=x11 "$app" "$@" >>"$out/app.log" 2>&1 &
  pid=$!
}
start() {
  launch "$home" "$@"
  sleep 8
  win=$(xdotool search --name '^ComicRedr$' | tail -1)
  xdotool windowmove "$win" 0 0 windowsize "$win" 1280 720 2>/dev/null || true
  xdotool windowfocus "$win"
  sleep 1
  park
}
stop() { kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; sleep 1; }
# detected TITLE: waits until the open book's panels are all found (the
# reader works through the open book only), so guided view never waits.
detected() {
  local t="replace(lower(b.title), ' ', '') like '%' || replace(lower('$1'), ' ', '') || '%'"
  for _ in $(seq 1 120); do
    [[ "$(q "select count(*) from analysed_pages a join books b using (content_key) where $t")" -ge \
      "$(q "select max(page_count) from books b where $t")" ]] && return 0
    sleep 2
  done
}
# tab NAME: clicks a library tab in the rail of the 1280 px wide window.
tab() {
  local y
  case $1 in Reading) y=35 ;; Books) y=100 ;; Collections) y=163 ;;
    History) y=228 ;; Folders) y=292 ;; Bookmarks) y=356 ;; esac
  click 43 "$y"; park
}
clear_search() { key slash; xdotool key ctrl+a BackSpace; key Return; park; }
# open TITLE: finds a book with the library search and opens it.
open() {
  key Escape; key Escape; tab Books
  key slash; xdotool key ctrl+a; typ "$1"; key Return; key Return; sleep 2.5; park
  detected "$1"
}
# page N: jumps to page N (1-based) of the open book.
page() { key $(echo "$1" | sed 's/./& /g') shift+g; sleep 1; }

start

for s in "${sections[@]}"; do case $s in

library)
  tab Books; key Right; still library
  still books
  rec search 8; key slash; sleep 0.5; xdotool type --delay 200 "top 1959"; sleep 2; key Return; sleep 2; gif search
  key Escape
  # The tab starts inside Comics, the only library folder: Backspace goes
  # up to the list of library folders, with Comics selected.
  tab Folders; key BackSpace; key Right; still folders
  key Return; sleep 1.5; still folders-inside
  # Shuffle on the Books tab, where every cover is a comic: inside an age
  # folder there are only the series folders.
  tab Books; key shift+s; sleep 10; park; still shuffle
  key shift+s
  ;;

sidebar)
  key Escape; key Escape; key Escape
  tab Books; key Tab; still sidebar-keys
  key Return
  ;;

filter)
  # A section of its own, with stills only, so it can be retaken where
  # the GIFs of the library section cannot be made. The Golden age folder
  # on the Folders tab, filtered to PDFs (the chips are CBZ, Image
  # folder, PDF): only the First Love Illustrated folder, which holds the
  # PDF, stays. Then its sort window.
  # Folders clicked twice: once shows the tab where it was left, again its
  # top, which is inside Comics, the only library folder.
  key Escape; key Escape; tab Folders; tab Folders; key Home; key Return; sleep 1.5
  key shift+f; sleep 1; key Tab; key Tab; key space; sleep 1.5; park; still filter-dialog
  key Escape; sleep 1; park; still filter
  key shift+f; sleep 1; key Tab; key Tab; key space; key Escape
  # The sort window over the same folder, sorted by pages; then back to
  # name order for the sections after this one.
  key g shift+s; sleep 1; key alt+p; sleep 1.5; park; still sort-dialog
  key alt+n; key Escape
  key BackSpace; key BackSpace
  ;;

reader)
  open "all top"
  rec turning 9; for _ in 1 2 3 4; do key l; done; for _ in 1 2; do key h; done; gif turning
  page 4; still page
  page 5
  xdotool mousemove 780 666; sleep 2.5; still scrubber; park
  key p; sleep 4; still pages
  key plus; key plus; sleep 2; still pages-bigger; key equal; key Escape
  open "episode"
  key d; sleep 2; key l; sleep 2; still spread; key d
  key i; still night; key i
  open "international"
  # Fit width, so the paper and the ink show; the same half of the page
  # before and after, side by side.
  page 7; key z w; sleep 2; grab cleanup-before
  key c; sleep 4; grab cleanup-after; key c; key z z
  convert \( "$out/raw/cleanup-before.png" -crop 640x660+320+0 \) \( "$out/raw/cleanup-after.png" -crop 640x660+320+0 \) \
    +append +repage "$out/raw/cleanup.png"
  webp "$out/raw/cleanup.png" "$img/cleanup.webp"
  open "episode"
  page 2
  rec rotate 13; key greater; sleep 1.5; key greater; sleep 1.5; key less; sleep 1.5; key g r; sleep 2; gif rotate
  key T; sleep 0.5; still clock
  sleep 3
  ;;

guided)
  open "all top"
  page 5
  rec guided 16; key v; sleep 2; for _ in 1 2 3 4 5 6 7 8; do KS=1.5 key l; done; gif guided
  key shift+g 5 Return; sleep 1; key v; sleep 1; key v; sleep 2; key l; key l; sleep 1; still guided
  key v; page 5; key v; sleep 1
  rec balloons 16; key b; sleep 2; for _ in 1 2 3 4 5 6 7 8; do KS=1.5 key l; done; gif balloons
  key l; sleep 1.5; still balloon
  key b; key v
  open "suspense"
  page 2; key v; sleep 2
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do
    KS=0.8 key l
    [[ "$(q "select page from progress order by updated_at desc limit 1")" == 2 ]] && break
  done
  sleep 1.5; still held-whole
  # Back a page and on again, so the GIF starts on arrival: a quick press
  # (within guided view's 2 s) holds and zooms, the next one turns.
  key h
  rec held 8; key l; key l; sleep 3; key l; sleep 2; gif held
  key v
  ;;

guided-more)
  # Painted art without gutters, and w off: panel to panel across pages.
  open "episode"
  page 3
  rec guided-painted 12; key v; sleep 2; for _ in 1 2 3 4 5; do KS=1.6 key l; done; gif guided-painted
  key v
  open "all top"
  page 6; key v; sleep 1; key w; sleep 1.5
  rec guided-straight 16; for _ in 1 2 3 4 5 6 7 8 9; do KS=1.5 key l; done; gif guided-straight
  key w; key v
  ;;

parts)
  open "mercy"
  page 4
  rec parts 14; key B 1; sleep 1.5; key l; sleep 1.5; key l; sleep 1.5; key Q 1; sleep 1.5; key l; sleep 1.5; key Escape; sleep 1.5; gif parts
  key H 1; sleep 1.5; still part-half; key Escape
  key g p; key 2 2; key g p; sleep 1.5; still parts-picker; key Escape; key Escape
  ;;

keys)
  # Over an open comic, which shows through the help a little.
  open "mercy"
  key question; sleep 2; still keymap
  key slash; typ "bookmark"; sleep 1; still keymap-search
  key Escape; key Escape
  ;;

touch)
  open "all top"
  key g t; sleep 0.8; still touch-zones; sleep 4
  # The menu over the comic, and the touch tutorial's page on the taps,
  # its finger at rest (it moves three times, about five seconds).
  key F10; sleep 1.5; park; still menu; key Escape
  key g shift+t; sleep 1; key Return; sleep 6; park; still touch-guide; key Escape
  key Escape; key Escape; key Escape
  tab History; key g comma; sleep 2; still settings
  xdotool mousemove 640 400; for _ in $(seq 1 15); do xdotool click 5; done; sleep 1; still settings-touch
  key Escape
  ;;

bookmarks)
  open "all top"
  page 9; key m m; sleep 1.5; still bookmark-ribbon
  page 14; key v; sleep 2; key l; key l; key m m; key v
  key shift+g 2 0 Return; key m m
  key shift+m; sleep 2; key j; key e; typ "The chase starts"; key Return; sleep 1; still bookmark-list
  key Escape; key Escape; clear_search
  key shift+m; sleep 2; still bookmarks-tab
  ;;

details)
  open "all top"
  key shift+i; sleep 3; still details
  for _ in $(seq 1 3); do xdotool key Page_Down; sleep 0.3; done; sleep 1; still details-panels
  key Escape
  ;;

dialogs)
  key Escape; key Escape; tab Books
  key slash; xdotool key ctrl+a; typ "all top"; key Return
  key e; sleep 1.5; still edit; key Escape
  key asterisk; sleep 1; key g f; sleep 1.5; still favourites
  key Escape; key Escape; tab Books
  key slash; xdotool key ctrl+a; typ "haunted"; key Return
  key asterisk; key Escape; clear_search
  key slash; xdotool key ctrl+a; typ "all top"; key Return
  key g d; sleep 1; still delete; key Escape
  key shift+x; sleep 1; still reset; key Escape
  ;;

reading-clear)
  # Mark a comic started by hand so it is on Reading for the next section.
  # Then E's question, left with Esc: nothing is cleared.
  open "weird comics"; key g b; sleep 1
  # Running this section again may have taken an existing mark off.
  if [[ $(q "select json_extract(value, '\$.value') from overrides
               where field = 'readingStarted' and content_key =
                 (select content_key from files where rel_path like '%Weird Comics%' limit 1)") == 0 ]]; then
    key g b
  fi
  key Escape; key Escape; clear_search; tab Reading
  key shift+e; sleep 1.5; still clear-reading; key Escape
  ;;

history)
  key Escape; key Escape; clear_search
  tab Reading; still reading-tab
  tab History; still history
  ;;

empty)
  stop
  mkdir -p "$home-empty"
  launch "$home-empty"
  sleep 8; park
  still empty
  stop
  start
  ;;

marks)
  # Three comics marked with Shift+Right on the Books tab: the bar of
  # actions over the covers. Not on the Folders tab: there each comic is
  # alone in its series folder, and folders are never marked.
  key Escape; key Escape; tab Books; key Home
  key shift+Right; key shift+Right; park; still marks
  # gm: the folder picker, narrowed by typing.
  key g m; sleep 1; typ "strange"; park; still move
  key Escape; key Escape; key Escape; key Escape
  ;;

unread)
  # A comic that turns up while the app runs goes in Unread: Pepper&Carrot
  # episode 22, fetched aside and moved into the library in one go. Taken
  # out again after the picture, so the sections after this one see the
  # library as before. Its Unread row stays, so a second run shows it too
  # (its content is seen by then, and would not go in again).
  ep22="$out/raw/Episode 22 - The Voting System"
  mkdir -p "$ep22"
  for i in 01 02 03 04 05 06 07 08; do
    [[ -s "$ep22/page-$i.jpg" ]] || curl -sfL -o "$ep22/page-$i.jpg" \
      "https://www.peppercarrot.com/0_sources/ep22_The-Voting-System/low-res/en_Pepper-and-Carrot_by-David-Revoy_E22P$i.jpg" ||
      rm -f "$ep22/page-$i.jpg"
  done
  key Escape; key Escape; tab Collections
  # Not while the first scan of the library runs: what that finds is not new.
  for _ in $(seq 1 120); do [[ "$(q "select count(*) from roots where scanned_at is null")" == 0 ]] && break; sleep 1; done
  cp -r "$ep22" "$comics/Pepper&Carrot/"
  for _ in $(seq 1 60); do
    [[ "$(q "select count(*) from collection_books where name = 'Unread' and removed_at is null")" -ge 1 ]] && break
    sleep 1
  done
  sleep 3; tab Collections; still unread
  rm -rf "$comics/Pepper&Carrot/Episode 22 - The Voting System"
  sleep 5
  ;;

s3)
  # Settings → S3 sync, filled in with a made-up home Garage: no server
  # needed, and no real keys in a picture. It is a first set-up: the
  # secret key's hint must read "Kept in the keyring, never in settings
  # files" (launch keeps the real keyring out of reach). Nothing here
  # presses Save or Enter in a field: Esc leaves without saving.
  # By keys: g, opens Settings and Alt+S its S3 button, wherever the
  # dialog is scrolled to (a click at a fixed place missed the button once
  # Settings had grown).
  key Escape; key Escape; tab History; key g comma; sleep 2
  key alt+s; sleep 1.5
  typ "http://garage.lan:3900"; key Tab; key Tab
  typ "comics"; key Tab; key Tab
  typ "GK31c2f218a2e44f485b94239e"; key Tab
  typ "not-a-real-secret"; key Tab
  park; still s3-settings
  key Escape; key Escape
  ;;

*) echo "unknown section $s"; exit 1 ;;
esac; done

stop
ls -la "$img"
