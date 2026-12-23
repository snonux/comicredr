#!/usr/bin/env bash
# End-to-end check of the library on the Linux build, over real comics from
# the test corpus (detector/fetch_corpus.py fetches them into test/corpus/).
# Builds a comics folder from the corpus plus a two-issue folder series
# (files named by issue, ComicInfo.xml giving the numbers) and a genuine RAR,
# starts the release build on it with --add-root, and drives it with real
# keys, mouse clicks and injected touches. Screenshots after each step;
# the index is checked with sqlite3 along the way.
#
#   tool/e2e/e2e_library.sh [corpus-dir]   # default test/corpus
#
# E2E_SKIP_BUILD=1 reuses the release build already in build/.
# Needs: Xvfb, xdotool, ImageMagick, python3, a C compiler, GTK 3 headers.
# Output: build/e2e-library/shot_*.png and build/e2e-library/contact.png.
set -euo pipefail
cd "$(dirname "$0")/../.."

corpus="${1:-test/corpus}"
out=build/e2e-library
rm -rf "$out" && mkdir -p "$out/Comics/Golden Age" "$out/Comics/Pepper&Carrot" "$out/home"
comics="$PWD/$out/Comics"
db="$PWD/$out/home/.local/share/org.snonux.comicredr/comicredr.sqlite"

# Hard links where possible: the scan does not follow symlinks.
add() { cp -l "$1" "$2" 2>/dev/null || cp -r "$1" "$2"; }
for f in "$corpus"/golden-age/*.cbz; do add "$f" "$comics/Golden Age/"; done
add "$corpus/pre-code/strange-suspense-stories-005.cbz" "$comics/"
for f in "$corpus"/golden-age-pdf/*.pdf "$corpus"/bw-indie/*.pdf "$corpus"/modern-indie/*.pdf; do add "$f" "$comics/"; done
for d in "$corpus"/modern/pepper-carrot-*; do cp -r "$d" "$comics/Pepper&Carrot/"; done
python3 - "$comics" <<'EOF'
import os, sys, zipfile, glob
from PIL import Image, ImageDraw, ImageFont
out = sys.argv[1]
font = ImageFont.load_default(size=150)
# The folder names the series; the files are named by issue, and ComicInfo
# repeats the number with a title of its own.
os.mkdir(f"{out}/The Spirit")
for name, number in (("spirit-1.cbz", "1"), ("spirit-2.cbz", "2")):
    with zipfile.ZipFile(f"{out}/The Spirit/{name}", "w", zipfile.ZIP_STORED) as z:
        for i in range(1, 5):
            im = Image.new("RGB", (1000, 1500), "#f4e9d0")
            d = ImageDraw.Draw(im)
            d.rectangle([60, 60, 940, 1440], outline="black", width=10)
            d.text((180, 500), f"#{number} p{i}", fill="black", font=font)
            im.save(f"{out}/.p.jpg", quality=85)
            z.write(f"{out}/.p.jpg", f"page{i}.jpg")
        z.writestr("ComicInfo.xml", f"<ComicInfo><Series>The Spirit</Series><Number>{number}</Number>"
                   f"<Title>Test issue {number}</Title><Year>1946</Year><Writer>Will Eisner</Writer></ComicInfo>")
os.remove(f"{out}/.p.jpg")
open(f"{out}/real.cbr", "wb").write(b"Rar!\x1a\x07\x00" + b"\0" * 64)
open(f"{out}/README.txt", "w").write("not a comic")
EOF
echo "Comics folder:"; (cd "$comics" && find . -maxdepth 2 | sort | sed 's/^/  /')

[[ -n "${E2E_SKIP_BUILD:-}" ]] || flutter build linux --release
cc -shared -fPIC -o "$out/touch_inject.so" tool/e2e/touch_inject.c $(pkg-config --cflags --libs gtk+-3.0)
export DISPLAY=:96
Xvfb "$DISPLAY" -screen 0 1280x900x24 >/dev/null 2>&1 &
xvfb=$!
app=
trap 'kill $app $xvfb 2>/dev/null || true' EXIT
# Xvfb takes a moment to listen, and with GDK_BACKEND=x11 the app dies on
# a display that is not there yet.
for _ in $(seq 1 100); do xdotool getdisplaygeometry >/dev/null 2>&1 && break; sleep 0.1; done
xdotool getdisplaygeometry >/dev/null 2>&1 || { echo "FAIL  Xvfb did not come up on $DISPLAY"; exit 1; }

touches="$out/touches"
: >"$touches"
start() {
  TOUCH_INJECT_FILE="$touches" LD_PRELOAD="$PWD/$out/touch_inject.so" \
    HOME="$PWD/$out/home" build/linux/x64/release/bundle/comicredr "$@" >>"$out/app.log" 2>&1 &
  app=$!
  sleep 4
  win=$(xdotool search --name ComicRedr | tail -1)
  # No window manager under Xvfb: a click on the tab title gives the new
  # window the keyboard.
  xdotool windowactivate --sync "$win" mousemove 60 24 click 1 2>/dev/null || true
  sleep 0.5
}
shot() { import -window root "$out/shot_$1.png"; }
key() { xdotool key "$@" 2>/dev/null; sleep 0.8; }
type() { xdotool type --delay 60 "$1" 2>/dev/null; sleep 0.8; }
sql() { python3 -c 'import sqlite3,sys; print(sqlite3.connect(sys.argv[1]).execute(sys.argv[2]).fetchone()[0])' "$db" "$1"; }
failed=0
check() { # check "what" actual expected
  if [[ "$2" == "$3" ]]; then echo "ok    $1: $2"; else echo "FAIL  $1: $2, expected $3"; failed=1; fi
}
touch_() { echo "$@" >>"$touches"; sleep 0.016; }
tap() { touch_ down 0 "$1" "$2"; touch_ up 0 "$1" "$2"; sleep 0.8; }

# 4 golden age CBZ + Strange Suspense + 4 PDFs + 3 Pepper&Carrot folders + 2 Spirit.
expected=14
t0=$(date +%s.%N)
start --add-root "$comics"
for _ in $(seq 1 120); do
  [[ -f "$db" ]] && [[ "$(sql 'select count(*) from books' 2>/dev/null)" == "$expected" ]] && break
  sleep 0.5
done
t1=$(date +%s.%N)
sleep 1.5 # The last cover lands on screen.
echo "first scan: $(python3 -c "print(round($t1 - $t0, 1))") s from launch to $expected books indexed"
shot 01_library
check "books indexed" "$(sql 'select count(*) from books')" $expected
check "folder names the book" "$(sql "select series from books where title = 'Golden Age #4'")" "Golden Age"
check "Spirit #1 is spirit-1.cbz" "$(sql "select f.rel_path from books b join files f using (content_key) where b.title = 'The Spirit #1'")" "The Spirit/spirit-1.cbz"
check "series table gone" "$(sql "select count(*) from sqlite_master where type = 'table' and name = 'series'")" 0
check "covers" "$(ls "$out"/home/.cache/org.snonux.comicredr/covers/*.jpg 2>/dev/null | wc -l)" $expected

# Keys: move through the covers; the detail pane follows the selection.
key l;                   shot 02_select_first
key l l;                 shot 03_select_third
key j;                   shot 04_down_a_row
# The Books tab, a search, and reading a result.
key Tab; key b; key Return;        shot 05_books_tab
key slash; type weird;   shot 06_search_typed
key Return;              shot 07_search_results
key Return; sleep 2;     shot 08_reading_weird_comics
key l l;                 shot 09_page_3
key m m;                 shot 10_bookmarked
key Escape; sleep 1;     shot 11_back_in_library
check "bookmark saved" "$(sql 'select count(*) from bookmarks where mark is null')" 1
check "progress saved" "$(sql "select p.page from progress p join books b using (content_key) where b.title = 'Golden Age #4'")" 2
key Escape;              shot 12_search_cleared
# Pepper&Carrot on the Folders tab: into the folder, open an episode, ] to
# the one beside it on the disk.
key Tab; key f; key Return
key slash; type pepper; key Return; key Return;   shot 13_in_pepper_carrot
key Return; sleep 2;                                 shot 14_reading_e06
key bracketright; sleep 2; shot 15_bracket_next_e22
key Escape; sleep 1;     shot 16_back_in_pepper_carrot
# The Spirit: search it, open #1, ] to #2 (the file beside it).
key Escape; key Escape
key slash; type spirit; key Return; key Return; key Return; sleep 2; shot 17_spirit_1
key bracketright; sleep 2; shot 18_spirit_2
key bracketright;        shot 19_spirit_last_in_folder
key Escape; key Escape; key Escape
# The Reading tab shows what was opened, the last one first. Six tabs:
# Reading, Books, Collections, History, Folders, Bookmarks.
key Tab; key r; key Return;        shot 20_reading_tab
# Folders chosen twice: once where it was left, again its top, which is
# inside the comics folder, the only library folder.
key Tab; key f; key Return; key Tab; key f; key Return; shot 21_folders_tab
# Folders: up to the list of library folders, then walk into the comics
# folder and its sub-folders and back out.
key BackSpace;           shot 22a_folders_root_selected
key Return;              shot 22b_in_comics
key Return;              shot 22c_in_golden_age
key Escape;              shot 22d_back_in_comics
key l Return;            shot 22e_in_pepper_carrot
key Return; sleep 2;     shot 22f_reading_from_folder
key Escape; sleep 1;     shot 22g_back_in_pepper_carrot
key BackSpace BackSpace; shot 22h_folders_top
# Mouse, on the Books tab: click a cover to select it, click again to read.
key Tab; key b; key Return; sleep 0.5
xdotool mousemove 190 200 click 1; sleep 1; shot 22_click_selects
xdotool click 1; sleep 2;                  shot 23_click_again_reads
key Escape; sleep 1

# A book copied into the folder while the app runs shows up by itself.
add "$corpus/pre-code/this-magazine-is-haunted-008.cbz" "$comics/Golden Age/"
for _ in $(seq 1 40); do [[ "$(sql 'select count(*) from books')" == "$((expected + 1))" ]] && break; sleep 0.5; done
sleep 1.5;                                 shot 25_new_book_appeared
check "book added while running" "$(sql 'select count(*) from books')" $((expected + 1))
rm "$comics/Pepper&Carrot/pepper-carrot-e35/"*
rmdir "$comics/Pepper&Carrot/pepper-carrot-e35"
for _ in $(seq 1 40); do [[ "$(sql 'select count(*) from books')" == "$expected" ]] && break; sleep 0.5; done
sleep 1.5;                                 shot 26_deleted_book_gone
check "book deleted while running" "$(sql 'select count(*) from books')" $expected

# Restart: the library is there at once, nothing is read again.
kill "$app"; wait "$app" 2>/dev/null || true
start
shot 27_restarted
grep -q 'Library scan failed' "$out/app.log" && { echo "FAIL  scan error in the log"; failed=1; }

# A phone-sized window: bottom tabs, and touch. A tap on a cover shows the
# book's page, a tap on Read opens it, taps turn pages, Esc comes back.
xdotool windowsize "$win" 420 860; sleep 1.5; shot 28_phone_layout
tap 108 230;                               shot 29_touch_detail
tap 210 514; sleep 1.5;                    shot 30_touch_read # Read, under the cover and title
tap 400 400;                               shot 31_touch_next_page
# Without a window manager keys go to the window under the pointer.
xdotool mousemove 200 300; key Escape; sleep 1; shot 32_back_to_phone_library

montage -label '%t' "$out"/shot_*.png -tile 4x -geometry 480x338+4+14 "$out/contact.png"
if grep -v XGetInputFocus "$out/app.log" | grep -q 'Unhandled Exception\|\[ERROR'; then
  echo "Errors in $out/app.log:" && grep -v XGetInputFocus "$out/app.log" | grep 'Unhandled Exception\|\[ERROR'
  failed=1
fi
echo "Screenshots in $out/, overview in $out/contact.png"
exit $failed
