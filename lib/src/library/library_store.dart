import 'dart:async';

import 'package:comic_formats/comic_formats.dart';
import 'package:comic_sync/comic_sync.dart' show Manifest;
import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import '../data/app_database.dart';
import '../data/book_paths.dart';
import '../data/meta_edits.dart';
import '../data/panel_store.dart' show newId;

/// One book as the library shows it: what it is, where it is, and how far
/// through it you are.
class LibraryBook {
  const LibraryBook({
    required this.key,
    required this.series,
    required this.pageCount,
    required this.format,
    required this.path,
    required this.addedAt,
    this.number,
    this.volume,
    this.year,
    this.issueTitle,
    this.writers = const [],
    this.artists = const [],
    this.summary,
    this.page,
    this.percent,
    this.finished = false,
    this.peek = false,
    this.startedMark,
    this.completedMark,
    this.readAt,
    this.collections = const [],
    this.fromFile = const {},
    this.s3,
    this.size,
    this.modified,
    this.copies = const [],
  });

  final String key;

  /// The name of the folder the book is in (`Batman` for
  /// `Batman/Batman 181.cbz`); a book directly in a library root goes by
  /// its file name. Folders give the library its structure: there is no
  /// grouping by this name, it only names the book in the title
  /// ([name], `Batman #181`) and on the S3 shelf's manifest.
  final String series;
  final String? number;
  final int? volume;
  final int? year;
  final String? issueTitle;
  final List<String> writers;
  final List<String> artists;
  final String? summary;
  final int pageCount;
  final String format;

  /// Where the book is on disk: the first of its files.
  final String path;
  final DateTime addedAt;

  /// That file's size in bytes and when it last changed, as the scan saw
  /// them; a folder book's are its pages' total and the newest of them. For
  /// a comic on S3 only, the upload's size and time.
  final int? size;
  final DateTime? modified;

  /// The book's other files: the same comic, byte for byte, found at more
  /// places than [path], each with when it last changed. They share the
  /// book's place, bookmarks and the rest, but each is in its own folder.
  final List<({String path, DateTime? modified})> copies;

  /// The book once for each of its files, itself first: what the Folders
  /// tab shows, so a comic is in every folder that holds a copy of it.
  Iterable<LibraryBook> get everyFile sync* {
    yield this;
    for (final c in copies) {
      yield LibraryBook(
        key: key,
        series: series,
        pageCount: pageCount,
        format: format,
        path: c.path,
        addedAt: addedAt,
        number: number,
        volume: volume,
        year: year,
        issueTitle: issueTitle,
        writers: writers,
        artists: artists,
        summary: summary,
        page: page,
        percent: percent,
        finished: finished,
        peek: peek,
        startedMark: startedMark,
        completedMark: completedMark,
        readAt: readAt,
        collections: collections,
        fromFile: fromFile,
        s3: s3,
        size: size,
        modified: c.modified,
      );
    }
  }

  /// The saved page, null for a book never opened.
  final int? page;
  final double? percent;

  /// The saved page is the last one. A fact of this device's position: it
  /// is gone again when the comic is read from the start once more.
  final bool finished;

  /// The saved position is from a look of under five minutes
  /// ([ReadingPosition.peek]): the comic does not count as started yet.
  final bool peek;

  /// Explicit started status, including a qualifying sitting after a manual
  /// removal. Null keeps older saved positions working as before.
  final bool? startedMark;

  /// Marked completed by hand (`y`, or by reaching the last page in the
  /// reader), or marked not completed; null when nobody said.
  final bool? completedMark;

  /// Read to the end: as marked, and where nobody said, whether the saved
  /// page is the last one (comics finished before there was a mark).
  bool get completed => completedMark ?? finished;
  final DateTime? readAt;

  /// The hand-made collections the book is in, by name.
  final List<String> collections;

  /// In the [favouritesCollection].
  bool get favourite => collections.contains(favouritesCollection);

  /// The facts edited by hand, each with what the file itself says (null
  /// where it says nothing). The edited values are the ones above.
  final Map<MetaField, String?> fromFile;

  /// On the S3 shelf (design plan section 13); null when it is not.
  final S3Shelf? s3;

  /// On S3 only, not downloaded to this device: [path] is where a download
  /// would put it, and there is nothing there to open.
  bool get remoteOnly => s3?.mark == S3Mark.remote;

  /// The book's value of [f] as the edit dialog shows it.
  String? fact(MetaField f) => switch (f) {
    MetaField.number => number,
    MetaField.title => issueTitle,
    MetaField.volume => volume?.toString(),
    MetaField.year => year?.toString(),
    MetaField.writers => writers.isEmpty ? null : writers.join(', '),
    MetaField.artists => artists.isEmpty ? null : artists.join(', '),
    MetaField.summary => summary,
  };

  /// `Daredevil #181`, or the series alone for a book without a number:
  /// the folder the book is in, and the issue number from its file name
  /// or ComicInfo.xml.
  String get name => number == null ? series : '$series #$number';

  /// A folder of page images rather than a comic file: its sidecar goes
  /// inside it.
  bool get isFolder => format == 'folder';

  /// A second line for the cover: the issue's own title, or its year.
  String? get subtitle => issueTitle ?? year?.toString();

  /// Read for a while: a reading position is saved from the first open, but
  /// counts only once the comic was open for five minutes in one go ([peek]).
  bool get started => startedMark ?? (page != null && !peek);

  /// Begun and neither on its last page nor marked completed: what the
  /// cover's progress line and Continue are for.
  bool get inProgress => started && !finished && !completed;

  /// Every word of [query] appears in the name, title, creators, year or
  /// file name, ignoring case.
  bool matches(String query) {
    if (query != _query) {
      _query = query;
      _words = query.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    }
    if (_words.isEmpty) return true;
    final hay = _searched[this] ??= [
      name,
      issueTitle,
      year,
      ...writers,
      ...artists,
      p.basename(path),
    ].whereType<Object>().join(' ').toLowerCase();
    return _words.every(hay.contains);
  }

  /// The words of the query [matches] was last asked, which it is asked of
  /// every comic in the library, and what each comic was searched in: a
  /// search asks again at every letter typed.
  static String _query = '';
  static List<String> _words = const [];
  static final _searched = Expando<String>();

  /// Book order: volume, then issue number, then anything else by name.
  static int bookOrder(LibraryBook a, LibraryBook b) {
    final v = (a.volume ?? 0).compareTo(b.volume ?? 0);
    if (v != 0) return v;
    final na = issueOrder(a.number), nb = issueOrder(b.number);
    if (na != null && nb != null && na != nb) return na.compareTo(nb);
    if ((na == null) != (nb == null)) return na == null ? 1 : -1;
    return naturalCompare(p.basename(a.path), p.basename(b.path));
  }
}

/// How a comic stands with the S3 shelf, for its badge.
enum S3Mark {
  /// Here and on S3, in step.
  synced,

  /// Here and on S3, with an upload or sidecar change still to go up.
  waiting,

  /// On S3 only.
  remote,
}

/// A comic's place on the S3 shelf.
class S3Shelf {
  const S3Shelf(this.mark, {this.uploadedBy, this.uploadedAt, this.size});

  final S3Mark mark;
  final String? uploadedBy;
  final DateTime? uploadedAt;

  /// The bytes a download fetches.
  final int? size;
}

/// A collection as the library shows it: its books in the order they are
/// listed in, which on the Collections tab is the tab's sort order
/// (`LibraryScreenState._itemsFor`). (There were series once; collections
/// are the only groups now.)
class LibraryGroup {
  const LibraryGroup(this.id, this.name, this.books);

  final int id;
  final String name;
  final List<LibraryBook> books;

  int get read => books.where((b) => b.completed).length;

  /// The book to go on with: the first one not completed in [books]' order,
  /// else the first.
  LibraryBook get next => books.firstWhere((b) => !b.completed, orElse: () => books.first);

  bool matches(String query) => books.any((b) => b.matches(query));
}

/// The collection `*` and the star put a book in: an ordinary collection,
/// shown with the others. Renamed or emptied, the next favourite makes it
/// again.
const favouritesCollection = 'Favourites';

/// The collection a scan puts each comic never seen before in, and opening
/// the comic takes it out of (`LibraryStore.markSeen`, `putInUnread`,
/// `leaveUnread`). An ordinary collection otherwise.
const unreadCollection = 'Unread';

/// The hand-made collections among [books], as groups the library shows:
/// collections in name order, books by the folder each is in, then issue.
/// The Collections tab puts each group's books in its own sort order before
/// it shows them. Ids are negative, so they never meet a folder's.
List<LibraryGroup> collectionGroups(List<LibraryBook> books) {
  final by = <String, List<LibraryBook>>{};
  for (final b in books) {
    for (final c in b.collections) {
      by.putIfAbsent(c, () => []).add(b);
    }
  }
  final names = by.keys.toList()..sort(naturalCompare);
  // Worked out once a folder name, not twice a comparison: a collection of
  // thousands took a fifth of a second to sort.
  final keys = <String, String>{};
  String key(LibraryBook b) => keys[b.series] ??= seriesKey(b.series);
  int byFolder(LibraryBook a, LibraryBook b) {
    final s = naturalCompare(key(a), key(b));
    return s != 0 ? s : LibraryBook.bookOrder(a, b);
  }

  return [for (final (i, n) in names.indexed) LibraryGroup(-1 - i, n, by[n]!..sort(byFolder))];
}

/// A folder in the Folders tab: a library folder or one somewhere under it,
/// with every book beneath it at any depth. A folder of page images is a
/// book, never a folder here.
class LibraryFolder {
  const LibraryFolder(this.path, this.books, {this.root});

  final String path;

  /// Every book under the folder, in file order.
  final List<LibraryBook> books;

  /// The library folder itself, for one added with `A`.
  final RootInfo? root;

  String get name => p.basename(path);

  bool matches(String query) => name.toLowerCase().contains(query.toLowerCase()) || books.any((b) => b.matches(query));

  /// What is directly in [dir]: its sub-folders that hold books, in name
  /// order, then its books, in file-name order.
  static ({List<LibraryFolder> folders, List<LibraryBook> books}) children(String dir, List<LibraryBook> all) {
    final sub = <String, List<LibraryBook>>{};
    final here = <LibraryBook>[];
    for (final b in all) {
      if (!p.isWithin(dir, b.path)) continue;
      final parts = p.split(p.relative(b.path, from: dir));
      if (parts.length == 1) {
        here.add(b);
      } else {
        sub.putIfAbsent(p.join(dir, parts.first), () => []).add(b);
      }
    }
    final names = sub.keys.toList()..sort((a, b) => naturalCompare(p.basename(a), p.basename(b)));
    return (folders: [for (final d in names) LibraryFolder(d, sub[d]!..sort(fileOrder))], books: here..sort(fileOrder));
  }

  /// The library folders, each with its books.
  static List<LibraryFolder> roots(List<RootInfo> roots, List<LibraryBook> all) => [
    for (final r in roots)
      LibraryFolder(r.path, all.where((b) => p.isWithin(r.path, b.path)).toList()..sort(fileOrder), root: r),
  ];

  /// File order: by path, numbers compared as numbers.
  static int fileOrder(LibraryBook a, LibraryBook b) => naturalCompare(a.path, b.path);
}

/// A watched folder, with how many books were found in it.
class RootInfo {
  const RootInfo(this.id, this.path, this.books);

  final int id;
  final String path;
  final int books;
}

/// A bookmark or a vi mark, for the reader's bookmark list, the book's
/// detail page and the library's Bookmarks tab.
class BookmarkInfo {
  const BookmarkInfo({
    required this.id,
    this.contentKey = '',
    required this.page,
    this.panel,
    this.mark,
    this.note,
    required this.createdAt,
  });

  factory BookmarkInfo.of(Bookmark r) => BookmarkInfo(
    id: r.id,
    contentKey: r.contentKey,
    page: r.page,
    panel: r.panel,
    mark: r.mark,
    note: r.note,
    createdAt: r.createdAt,
  );

  final String id;
  final String contentKey;
  final int page;

  /// The panel in reading order; null for the page as a whole.
  final int? panel;

  /// The vi register a–z, null for a bookmark.
  final String? mark;

  /// A short note of the reader's own, null when there is none.
  final String? note;
  final DateTime createdAt;

  /// Reading order in the book: by page, a whole-page bookmark first.
  static int order(BookmarkInfo a, BookmarkInfo b) =>
      a.page != b.page ? a.page.compareTo(b.page) : (a.panel ?? -1).compareTo(b.panel ?? -1);

  @override
  bool operator ==(Object other) =>
      other is BookmarkInfo &&
      other.id == id &&
      other.page == page &&
      other.panel == panel &&
      other.mark == mark &&
      other.note == note;

  @override
  int get hashCode => Object.hash(id, page, panel, mark, note);
}

/// The library's side of the app index: roots, books, collections, and the
/// queries the library screens watch. The index is a cache; everything here
/// can be rebuilt by a rescan. Folders give the library its structure
/// (there is no grouping by series name; the folder a book is in names it).
class LibraryStore {
  LibraryStore(this.db);

  final AppDatabase db;

  Future<int> addRoot(String path) async {
    path = p.normalize(p.absolute(path));
    final existing = await (db.select(db.roots)..where((r) => r.path.equals(path))).getSingleOrNull();
    if (existing != null) return existing.id;
    return db.into(db.roots).insert(RootsCompanion.insert(path: path));
  }

  /// Forgets [id] and the books found only under it. Reading positions and
  /// bookmarks stay, keyed on content, for when the books come back.
  Future<void> removeRoot(int id) => db.transaction(() async {
    await (db.delete(db.files)..where((f) => f.rootId.equals(id))).go();
    await (db.delete(db.roots)..where((r) => r.id.equals(id))).go();
    await removeOrphans();
  });

  Future<List<LibraryRoot>> roots() => db.select(db.roots).get();

  /// Notes that a scan of the folders [rootIds] went through to the end,
  /// for the first time for those not scanned before.
  Future<void> markScanned(List<int> rootIds) => (db.update(
    db.roots,
  )..where((r) => r.id.isIn(rootIds) & r.scannedAt.isNull())).write(RootsCompanion(scannedAt: Value(DateTime.now())));

  Stream<List<RootInfo>> watchRoots() => _live(
    {db.roots, db.files},
    () => db
        .customSelect(
          'SELECT r.id, r.path, (SELECT COUNT(DISTINCT content_key) FROM files f WHERE f.root_id = r.id) AS n '
          'FROM roots r ORDER BY r.path',
        )
        .get()
        .then((rows) => [for (final r in rows) RootInfo(r.read<int>('id'), r.read<String>('path'), r.read<int>('n'))]),
  );

  /// [query] now and again whenever one of [tables] changes. Drift's own
  /// watch() does the same, but leaves a timer behind when it is cancelled,
  /// which widget tests refuse.
  ///
  /// Changes that come while the query runs are answered by one more run,
  /// not one each: a scan writes several tables a comic, and every answer
  /// is the whole library, read and sorted on the UI isolate, so queueing a
  /// run per change kept the app busy long after the writes ended. And a
  /// run that took a while ([_worthPacing]) is, while a scan writes
  /// ([whileScanning]), not followed by the next one at once: the more
  /// comics the library has, the more the reading would slow the scan of
  /// the rest down, when an answer a second shows the covers coming in as
  /// well.
  Stream<T> _live<T>(Set<TableInfo<Table, Object?>> tables, Future<T> Function() query) async* {
    final took = Stopwatch()..start();
    yield await query();
    took.stop();
    Duration rest() => _scans == 0 || took.elapsed < _worthPacing
        ? Duration.zero
        : took.elapsed * 4 < _longestRest
        ? took.elapsed * 4
        : _longestRest;
    await for (final _ in _folded(db.tableUpdates(TableUpdateQuery.onAllTables(tables)), rest)) {
      took
        ..reset()
        ..start();
      final answer = await query();
      took.stop();
      yield answer;
    }
  }

  static const _worthPacing = Duration(milliseconds: 40);
  static const _longestRest = Duration(seconds: 1);

  int _scans = 0;
  final _endRests = <void Function()>{};

  /// Runs [scan], whose many writes the library is not read again for
  /// one by one, only now and again; once more at the end.
  Future<T> whileScanning<T>(Future<T> Function() scan) async {
    _scans++;
    try {
      return await scan();
    } finally {
      if (--_scans == 0) {
        for (final end in _endRests.toList()) {
          end();
        }
      }
    }
  }

  /// [changes], with those that come while the listener is paused (busy
  /// with the last one) folded into one, given when it resumes, or once
  /// [rest] has gone by since, or the scan it rests for is over. A change
  /// after a longer quiet, such as the one a key makes, is given at once.
  Stream<void> _folded(Stream<void> changes, Duration Function() rest) {
    late final StreamController<void> out;
    StreamSubscription<void>? source;
    Timer? resting;
    var missed = false;
    void give() {
      missed = false;
      out.add(null);
    }

    void endRest() {
      resting?.cancel();
      resting = null;
      _endRests.remove(endRest);
      if (missed && !out.isPaused) give();
    }

    out = StreamController<void>(
      onListen: () => source = changes.listen((_) {
        if (out.isPaused || resting != null) {
          missed = true;
        } else {
          give();
        }
      }),
      onResume: () {
        final wait = rest();
        if (wait == Duration.zero) {
          if (missed) give();
          return;
        }
        resting = Timer(wait, endRest);
        _endRests.add(endRest);
      },
      onCancel: () {
        resting?.cancel();
        _endRests.remove(endRest);
        return source?.cancel();
      },
    );
    return out.stream;
  }

  /// What the index knows about each file under [rootId]: size and mtime,
  /// keyed on the path relative to the root.
  Future<Map<String, BookFile>> filesUnder(int rootId) async {
    final rows = await (db.select(db.files)..where((f) => f.rootId.equals(rootId))).get();
    return {for (final r in rows) r.relPath: r};
  }

  Future<void> forgetFiles(int rootId, Iterable<String> relPaths) async {
    // In parts: SQLite takes no more than 32766 values in one statement.
    const most = 5000;
    final list = relPaths.toList();
    for (var i = 0; i < list.length; i += most) {
      final part = list.skip(i).take(most);
      await (db.delete(db.files)..where((f) => f.rootId.equals(rootId) & f.relPath.isIn(part))).go();
    }
  }

  /// The book at [path] was deleted from disk: forgets that file, and when
  /// no other copy of [contentKey] is left, everything kept about the book
  /// (position, bookmarks, panels, edits, collections, reading history).
  /// True when that was the last copy.
  Future<bool> forgetDeleted(String path, String contentKey) => db.transaction(() async {
    final rows = await db
        .customSelect(
          'SELECT f.root_id, f.rel_path, r.path AS root FROM files f JOIN roots r ON r.id = f.root_id '
          'WHERE f.content_key = ?',
          variables: [Variable(contentKey)],
        )
        .get();
    var left = 0;
    for (final r in rows) {
      final rel = r.read<String>('rel_path');
      final at = bookPath(r.read<String>('root'), rel);
      if (p.equals(at, path)) {
        await forgetFiles(r.read<int>('root_id'), [rel]);
      } else {
        left++;
      }
    }
    if (left > 0) return false;
    await db.deleteBookRows(contentKey, db.bookTables);
    await removeOrphans();
    return true;
  });

  /// The book at [from] was moved on disk to [to]: its file row follows it,
  /// so everything kept by content key (position, panels, bookmarks,
  /// collections) stays with it without a rescan. When [to] is in no
  /// library folder the row is dropped and a scan finds the book wherever
  /// it is. Returns whether the row was moved.
  Future<bool> moveFile(String from, String to) => db.transaction(() async {
    final roots = await this.roots();
    LibraryRoot? rootOf(String path) {
      LibraryRoot? best;
      for (final r in roots) {
        if (!(p.equals(r.path, path) || p.isWithin(r.path, path))) continue;
        if (best == null || r.path.length > best.path.length) best = r;
      }
      return best;
    }

    final src = rootOf(from);
    if (src == null) return false;
    final rel = p.equals(src.path, from) ? '' : p.relative(from, from: src.path);
    final dst = rootOf(to);
    if (dst == null) {
      await forgetFiles(src.id, [rel]);
      return false;
    }
    final newRel = p.equals(dst.path, to) ? '' : p.relative(to, from: dst.path);
    final there = await (db.select(
      db.files,
    )..where((f) => f.rootId.equals(src.id) & f.relPath.equals(rel))).getSingleOrNull();
    // A scan saw the move first and has the book at its new place already.
    if (there == null) return false;
    // Whatever the index still had at the new place was replaced on disk.
    await forgetFiles(dst.id, [newRel]);
    final n = await (db.update(db.files)..where((f) => f.rootId.equals(src.id) & f.relPath.equals(rel))).write(
      FilesCompanion(rootId: Value(dst.id), relPath: Value(newRel)),
    );
    await removeOrphans();
    return n > 0;
  });

  /// Books no file points at any more.
  Future<void> removeOrphans() =>
      db.customStatement('DELETE FROM books WHERE content_key NOT IN (SELECT content_key FROM files)');

  /// Records [info] as the book at [relPath] under [rootId].
  Future<void> putBook(int rootId, String relPath, int size, DateTime mtime, BookInfo info) => db.transaction(() async {
    final meta = info.meta;
    // The folder the book is in names it; a book directly in a library
    // root goes by its file name (ComicInfo.xml's series, else the name).
    final seriesName = p.split(relPath).length > 1
        ? p.basename(p.dirname(relPath))
        : (meta.series ?? p.basenameWithoutExtension(relPath));
    await db
        .into(db.books)
        .insertOnConflictUpdate(
          BooksCompanion.insert(
            contentKey: info.contentKey,
            title: meta.number == null ? seriesName : '$seriesName #${meta.number}',
            series: seriesName,
            number: Value(meta.number),
            pageCount: info.pageCount,
            format: info.kind.name,
            issueTitle: Value(meta.title),
            volume: Value(meta.volume),
            year: Value(meta.year),
            writers: Value(meta.writers.isEmpty ? null : meta.writers.join(', ')),
            artists: Value(meta.artists.isEmpty ? null : meta.artists.join(', ')),
            summary: Value(meta.summary),
          ),
        );
    await db
        .into(db.files)
        .insertOnConflictUpdate(
          FilesCompanion.insert(
            contentKey: info.contentKey,
            rootId: rootId,
            relPath: relPath,
            size: size,
            mtime: mtime,
          ),
        );
  });

  static const _booksSql = '''
SELECT b.content_key, b.number, b.page_count, b.format, b.added_at, b.issue_title, b.volume, b.year,
       b.writers, b.artists, b.summary, b.series AS series_name,
       fp.path, fp.size AS f_size, fp.mtime AS f_mtime,
       pr.page AS p_page, pr.percent AS p_percent, pr.finished AS p_finished, pr.updated_at AS p_updated,
       instr(pr.view_json, '"peek":true') > 0 AS p_peek,
       (SELECT group_concat(c.name, char(31)) FROM collection_books c
         WHERE c.content_key = b.content_key AND c.removed_at IS NULL) AS collections
FROM books b
LEFT JOIN progress pr ON pr.content_key = b.content_key
JOIN (SELECT f.content_key, r.path || '/' || f.rel_path AS path, f.size, f.mtime,
             row_number() OVER (PARTITION BY f.content_key ORDER BY r.id, f.rel_path) AS n
        FROM files f JOIN roots r ON r.id = f.root_id) fp ON fp.content_key = b.content_key AND fp.n = 1
''';

  /// Every file of the books found at more than one place.
  static const _copiesSql = '''
SELECT f.content_key, r.path || '/' || f.rel_path AS path, f.mtime
FROM files f JOIN roots r ON r.id = f.root_id
WHERE f.content_key IN (SELECT content_key FROM files GROUP BY content_key HAVING COUNT(*) > 1)
ORDER BY r.id, f.rel_path
''';

  /// Every book in the library, live: a scan adding a book or a page turn
  /// saving progress updates whoever watches.
  Stream<List<LibraryBook>> watchBooks() =>
      _live({db.books, db.files, db.roots, db.progress, db.collectionBooks, db.overrides, db.s3Books}, books);

  /// What the overrides rows say, by content key: the hand edits in
  /// effect, and the completed marks.
  Future<(Map<String, Map<MetaField, String?>>, Map<String, bool?>, Map<String, bool?>)> _overrides() async {
    final edits = <String, Map<MetaField, String?>>{};
    final marks = <String, bool?>{};
    final starts = <String, bool?>{};
    for (final o in await db.select(db.overrides).get()) {
      if (o.field == completedField) marks[o.contentKey] = completedMark(o.value);
      if (o.field == readingStartedField) starts[o.contentKey] = readingStartedMark(o.value);
      final active = activeEdits({o.field: o.value});
      if (active.isNotEmpty) edits.putIfAbsent(o.contentKey, () => {}).addAll(active);
    }
    return (edits, marks, starts);
  }

  Future<List<LibraryBook>> books() async {
    final rows = await db.customSelect(_booksSql).get();
    final (edits, marks, starts) = await _overrides();
    final shelf = {
      for (final r in await (db.select(
        db.s3Books,
      )..where((t) => t.pending.isNull() | t.pending.equals('remove').not())).get())
        r.contentKey: r,
    };
    final files = <String, List<({String path, DateTime? modified})>>{};
    for (final r in await db.customSelect(_copiesSql).get()) {
      final mtime = r.readNullable<int>('mtime');
      files.putIfAbsent(r.read<String>('content_key'), () => []).add((
        path: p.normalize(r.read<String>('path')),
        modified: mtime == null ? null : DateTime.fromMillisecondsSinceEpoch(mtime * 1000),
      ));
    }
    final local = [
      for (final r in rows)
        _book(
          r,
          edits[r.read<String>('content_key')] ?? const {},
          shelf,
          files[r.read<String>('content_key')],
          marks[r.read<String>('content_key')],
          starts[r.read<String>('content_key')],
        ),
    ];
    return [
      ...local,
      ...await _remoteOnly(shelf, {for (final b in local) b.key}, marks, starts),
    ];
  }

  /// The comics on S3 that are not on this device: shown where a download
  /// would put them, under the first library folder.
  Future<List<LibraryBook>> _remoteOnly(
    Map<String, S3Book> shelf,
    Set<String> here,
    Map<String, bool?> marks,
    Map<String, bool?> starts,
  ) async {
    final missing = shelf.values.where((r) => !here.contains(r.contentKey)).toList();
    if (missing.isEmpty) return const [];
    final root =
        await (db.select(db.roots)
              ..orderBy([(r) => OrderingTerm(expression: r.id)])
              ..limit(1))
            .getSingleOrNull();
    if (root == null) return const [];
    final progress = {
      for (final r in await (db.select(db.progress)..where((t) => t.contentKey.isIn(shelf.keys))).get())
        r.contentKey: r,
    };
    return [
      for (final r in missing)
        if (Manifest.decode(r.manifest) case final m?)
          await _remoteBook(
            m,
            p.joinAll([root.path, ...m.relPath.split('/')]),
            progress[m.contentKey],
            marks[m.contentKey],
            starts[m.contentKey],
          ),
    ];
  }

  Future<LibraryBook> _remoteBook(
    Manifest m,
    String path,
    ProgressData? pr,
    bool? completedMark,
    bool? startedMark,
  ) async {
    final series = m.series ?? m.title;
    return LibraryBook(
      key: m.contentKey,
      series: series,
      number: m.number,
      year: m.year,
      pageCount: m.pageCount ?? 0,
      format: m.format,
      path: path,
      addedAt: m.uploadedAt,
      size: m.size,
      modified: m.uploadedAt,
      page: pr?.page,
      percent: pr?.percent,
      finished: pr?.finished ?? false,
      peek: pr?.viewJson?.contains('"peek":true') ?? false,
      completedMark: completedMark,
      startedMark: startedMark,
      readAt: pr?.updatedAt,
      s3: S3Shelf(S3Mark.remote, uploadedBy: m.uploadedBy, uploadedAt: m.uploadedAt, size: m.size),
    );
  }

  /// Saves hand edits to the book [contentKey]'s facts. They stay in the
  /// index and the book's sidecar, never in the comic file, and win over
  /// what the file says until undone (MetaEdit.undo).
  Future<void> editBook(String contentKey, Map<MetaField, MetaEdit> edits) => db.transaction(() async {
    for (final MapEntry(key: f, value: e) in edits.entries) {
      await db
          .into(db.overrides)
          .insertOnConflictUpdate(OverridesCompanion.insert(contentKey: contentKey, field: f.name, value: e.encode()));
    }
  });

  /// The completed mark of the book [contentKey] as set by hand: true,
  /// false, or null when nobody said (see [LibraryBook.completed]).
  Future<bool?> completedMarkOf(String contentKey) async {
    final row = await (db.select(
      db.overrides,
    )..where((o) => o.contentKey.equals(contentKey) & o.field.equals(completedField))).getSingleOrNull();
    return completedMark(row?.value);
  }

  Future<bool?> startedMarkOf(String contentKey) async {
    final row = await (db.select(
      db.overrides,
    )..where((o) => o.contentKey.equals(contentKey) & o.field.equals(readingStartedField))).getSingleOrNull();
    return readingStartedMark(row?.value);
  }

  /// Changes membership of Reading without changing the saved place.
  Future<void> setStarted(String contentKey, bool? on, {DateTime? at}) => db
      .into(db.overrides)
      .insertOnConflictUpdate(
        OverridesCompanion.insert(
          contentKey: contentKey,
          field: readingStartedField,
          value: readingStartedEdit(on, at: at ?? DateTime.now()).encode(),
        ),
      );

  /// Who drew the book [contentKey]'s imported panels, oldest run first
  /// ([panelImportField]); none when the detector found them all.
  Future<List<PanelImportRun>> panelImportsOf(String contentKey) async {
    final row = await (db.select(
      db.overrides,
    )..where((o) => o.contentKey.equals(contentKey) & o.field.equals(panelImportField))).getSingleOrNull();
    return PanelImportRun.decodeAll(row?.value);
  }

  /// Marks the book [contentKey] completed or not completed, or with null
  /// takes the mark's say away again (an undo). A dated overrides row, so
  /// the later change wins when sidecars meet, taking the mark off
  /// included; [at] is for tests.
  Future<void> setCompleted(String contentKey, bool? on, {DateTime? at}) => db
      .into(db.overrides)
      .insertOnConflictUpdate(
        OverridesCompanion.insert(
          contentKey: contentKey,
          field: completedField,
          value: completedEdit(on, at: at ?? DateTime.now()).encode(),
        ),
      );

  /// The comics with a reading status: a position saved on this device
  /// (on the Reading tab, or a look of under five minutes) or a completed mark
  /// either way. What Clear the Reading list (`E`) clears.
  Future<Set<String>> withReadingStatus() async => {
    for (final r in await db.select(db.progress).get()) r.contentKey,
    for (final o in await (db.select(db.overrides)..where((o) => o.field.equals(completedField))).get())
      if (completedMark(o.value) != null) o.contentKey,
    for (final o in await (db.select(db.overrides)..where((o) => o.field.equals(readingStartedField))).get())
      if (readingStartedMark(o.value) != null) o.contentKey,
  };

  /// Clears every comic's reading status ([withReadingStatus]): this
  /// device's positions go, completed marks lose their say, and each comic
  /// gets a dated [readingClearedField] row, so the positions other devices
  /// saved before now stop counting once its sidecar reaches them.
  /// Bookmarks, history and collections stay. Returns the comics cleared;
  /// [at] is for tests.
  Future<Set<String>> clearReading({DateTime? at}) => db.transaction(() async {
    final now = at ?? DateTime.now();
    final keys = await withReadingStatus();
    if (keys.isEmpty) return keys;
    final marked = {
      for (final o in await (db.select(db.overrides)..where((o) => o.field.equals(completedField))).get())
        if (completedMark(o.value) != null) o.contentKey,
    };
    await db.delete(db.progress).go();
    await db.batch((b) {
      b.insertAllOnConflictUpdate(db.overrides, [
        for (final k in keys)
          OverridesCompanion.insert(
            contentKey: k,
            field: readingClearedField,
            value: MetaEdit('1', at: now).encode(),
          ),
        for (final k in keys)
          OverridesCompanion.insert(
            contentKey: k,
            field: readingStartedField,
            value: readingStartedEdit(null, at: now).encode(),
          ),
        for (final k in marked)
          OverridesCompanion.insert(
            contentKey: k,
            field: completedField,
            value: completedEdit(null, at: now).encode(),
          ),
      ]);
    });
    return keys;
  });

  /// The hand edits in effect for [contentKey], for the reader's title.
  Future<Map<MetaField, String?>> edits(String contentKey) async => activeEdits({
    for (final o in await (db.select(db.overrides)..where((o) => o.contentKey.equals(contentKey))).get())
      o.field: o.value,
  });

  LibraryBook _book(
    QueryRow r,
    Map<MetaField, String?> edits, [
    Map<String, S3Book> shelf = const {},
    List<({String path, DateTime? modified})>? files,
    bool? completedMark,
    bool? startedMark,
  ]) {
    List<String> list(String col) => r.readNullable<String>(col)?.split(', ') ?? const [];
    DateTime? time(String col) {
      final v = r.readNullable<int>(col);
      return v == null ? null : DateTime.fromMillisecondsSinceEpoch(v * 1000);
    }

    final file = _fileFacts(r);
    String? get(MetaField f) {
      if (!edits.containsKey(f)) return file[f];
      final v = edits[f]?.trim();
      return v == null || v.isEmpty ? null : v;
    }

    // The folder the book is in; a fact of the file, not editable.
    final series = r.read<String>('series_name');
    final collections = r.readNullable<String>('collections')?.split('\x1f') ?? const <String>[];
    final path = p.normalize(r.read<String>('path'));
    return LibraryBook(
      key: r.read<String>('content_key'),
      series: series,
      number: get(MetaField.number),
      volume: int.tryParse(get(MetaField.volume) ?? ''),
      year: int.tryParse(get(MetaField.year) ?? ''),
      issueTitle: get(MetaField.title),
      writers: edits.containsKey(MetaField.writers) ? splitPeople(get(MetaField.writers)) : list('writers'),
      artists: edits.containsKey(MetaField.artists) ? splitPeople(get(MetaField.artists)) : list('artists'),
      summary: get(MetaField.summary),
      fromFile: {for (final f in edits.keys) f: file[f]},
      pageCount: r.read<int>('page_count'),
      format: r.read<String>('format'),
      path: path,
      addedAt: time('added_at') ?? DateTime(2000),
      size: r.readNullable<int>('f_size'),
      modified: time('f_mtime'),
      copies: [...?files?.where((f) => f.path != path)],
      page: r.readNullable<int>('p_page'),
      percent: r.readNullable<double>('p_percent'),
      finished: (r.readNullable<int>('p_finished') ?? 0) != 0,
      peek: (r.readNullable<int>('p_peek') ?? 0) != 0,
      completedMark: completedMark,
      startedMark: startedMark,
      readAt: time('p_updated'),
      collections: [...collections]..sort(naturalCompare),
      s3: switch (shelf[r.read<String>('content_key')]) {
        null => null,
        final row => _shelf(row, row.pending == null ? S3Mark.synced : S3Mark.waiting),
      },
    );
  }

  /// What the comic's file says of itself in the row [r] of [_booksSql],
  /// as the edit form's fields: what a hand edit is laid over.
  static Map<MetaField, String?> _fileFacts(QueryRow r) => {
    MetaField.number: r.readNullable<String>('number'),
    MetaField.title: r.readNullable<String>('issue_title'),
    MetaField.volume: r.readNullable<int>('volume')?.toString(),
    MetaField.year: r.readNullable<int>('year')?.toString(),
    MetaField.writers: r.readNullable<String>('writers'),
    MetaField.artists: r.readNullable<String>('artists'),
    MetaField.summary: r.readNullable<String>('summary'),
  };

  static S3Shelf _shelf(S3Book row, S3Mark mark) {
    final m = Manifest.decode(row.manifest);
    return S3Shelf(mark, uploadedBy: m?.uploadedBy, uploadedAt: m?.uploadedAt, size: m?.size);
  }

  Stream<List<BookmarkInfo>> watchBookmarks(String contentKey) =>
      _live({db.bookmarks}, () => _bookmarks((b) => b.contentKey.equals(contentKey)));

  /// Every book's bookmarks and marks, for the library's Bookmarks tab.
  Stream<List<BookmarkInfo>> watchAllBookmarks() => _live({db.bookmarks}, () => _bookmarks(null));

  Future<List<BookmarkInfo>> _bookmarks(Expression<bool> Function($BookmarksTable)? where) async {
    final rows = await (db.select(
      db.bookmarks,
    )..where((b) => b.deletedAt.isNull() & (where?.call(b) ?? const Constant(true)))).get();
    return [for (final r in rows) BookmarkInfo.of(r)]..sort(BookmarkInfo.order);
  }

  /// Removes a bookmark. The row stays with a removal time, so the sidecar
  /// can tell other copies it is gone.
  Future<void> deleteBookmark(String id) => deleteBookmarks([id]);

  Future<void> deleteBookmarks(Iterable<String> ids) => (db.update(
    db.bookmarks,
  )..where((b) => b.id.isIn(ids) & b.deletedAt.isNull())).write(BookmarksCompanion(deletedAt: Value(DateTime.now())));

  /// Gives bookmark [id] the note [note]; empty takes the note off. The
  /// bookmark is replaced by a new one with the same place and time, and
  /// the old one removed, so the sidecar merge, a union by id where a
  /// removal wins, carries the change to every copy with no edit times.
  /// Returns the new id.
  Future<String?> setNote(String id, String note) => db.transaction(() async {
    final old = await (db.select(db.bookmarks)..where((b) => b.id.equals(id))).getSingleOrNull();
    if (old == null || old.deletedAt != null) return null;
    final text = note.trim();
    final fresh = old.copyWith(id: newId(), note: Value(text.isEmpty ? null : text));
    await deleteBookmark(id);
    await db.into(db.bookmarks).insert(fresh);
    return fresh.id;
  });

  /// Puts the book [contentKey] in the collection [name], making the
  /// collection if it is new, and says whether it did. A book that is in
  /// it already is left as it is and the answer is false: its row keeps
  /// the time it was added, so there is nothing new for a sidecar to carry
  /// and nothing to tell the reader but that. A row of a book taken out
  /// earlier is written again, with the time now. This is the one place
  /// that rule lives: the reader's `gc`, the library's (a cover, the marks,
  /// the details' button) and the favourites all add through here.
  ///
  /// [name] is trimmed before the look-up as before the write, so
  /// `' Miller '` is the collection `Miller` and finds the book in it.
  ///
  /// What leaving the time alone means for sync (t563; before it, every add
  /// wrote the row again with the time now): `mergeSidecars` lets the later
  /// of `removedAt ?? addedAt` win per collection. A book taken out on
  /// another device after it was first added here, whose sidecar has not
  /// arrived yet, is therefore taken out here too when it arrives, even if
  /// `gc` put it in that collection here again in between: that changed
  /// nothing, so it does not count as a newer add. To keep it against such
  /// a removal it has to be taken out and added again here, which is a new
  /// row time. (`*` never adds a favourite twice: on one it takes it out.)
  /// `test/collections_history_test.dart` holds both outcomes.
  Future<bool> addToCollection(String contentKey, String name) => db.transaction(() async {
    final trimmed = name.trim();
    final inIt = db.select(db.collectionBooks)
      ..where((c) => c.contentKey.equals(contentKey) & c.name.equals(trimmed) & c.removedAt.isNull());
    if (await inIt.getSingleOrNull() != null) return false;
    await db
        .into(db.collectionBooks)
        .insertOnConflictUpdate(
          CollectionBooksCompanion.insert(
            name: trimmed,
            contentKey: contentKey,
            addedAt: DateTime.now(),
            removedAt: const Value(null),
          ),
        );
    return true;
  });

  /// Takes the book out of [name]. The row stays with the time, for the
  /// sidecar; a collection with no books left is gone from the library.
  Future<void> removeFromCollection(String contentKey, String name) =>
      (db.update(db.collectionBooks)..where((c) => c.contentKey.equals(contentKey) & c.name.equals(name))).write(
        CollectionBooksCompanion(removedAt: Value(DateTime.now())),
      );

  /// The collections the book [contentKey] is in, in name order. Read from
  /// the rows rather than [books], so it also answers for a comic opened
  /// from outside the library folders.
  Future<List<String>> collectionsOf(String contentKey) async {
    final rows = await (db.select(
      db.collectionBooks,
    )..where((c) => c.contentKey.equals(contentKey) & c.removedAt.isNull())).get();
    return [for (final r in rows) r.name]..sort(naturalCompare);
  }

  /// The collections every one of the books [contentKeys] is in, so the
  /// ones there is nothing to add to. All live rows are read and counted
  /// here: there are few, and thousands of marked comics would not fit a
  /// query's `IN`.
  Future<Set<String>> collectionsOfAll(Set<String> contentKeys) async {
    final rows = await (db.select(db.collectionBooks)..where((c) => c.removedAt.isNull())).get();
    final held = <String, int>{};
    for (final r in rows) {
      if (contentKeys.contains(r.contentKey)) held[r.name] = (held[r.name] ?? 0) + 1;
    }
    return {
      for (final e in held.entries)
        if (e.value == contentKeys.length) e.key,
    };
  }

  /// Every collection with a book in it, in name order: also one that only
  /// holds comics from outside the library folders, which [books] and so
  /// the library's Collections tab never see.
  Future<List<String>> collectionNames() async {
    final name = db.collectionBooks.name;
    final query = db.selectOnly(db.collectionBooks, distinct: true)
      ..addColumns([name])
      ..where(db.collectionBooks.removedAt.isNull());
    return [for (final r in await query.get()) r.read(name)!]..sort(naturalCompare);
  }

  /// Whether the book [contentKey] is a favourite.
  Future<bool> isFavourite(String contentKey) async =>
      await (db.select(
            db.collectionBooks,
          )..where((c) => c.contentKey.equals(contentKey) & c.name.equals(favouritesCollection) & c.removedAt.isNull()))
          .getSingleOrNull() !=
      null;

  /// Makes the book [contentKey] a favourite, or takes it out of the
  /// favourites. Favourites is a collection, so it travels in the sidecar
  /// the same way: the later of adding and taking out wins.
  Future<void> setFavourite(String contentKey, bool on) =>
      on ? addToCollection(contentKey, favouritesCollection) : removeFromCollection(contentKey, favouritesCollection);

  /// Notes that this install has found [contentKey] in a library folder.
  /// Returns whether it had never seen it before.
  Future<bool> markSeen(String contentKey) async =>
      await db.customUpdate(
        'INSERT OR IGNORE INTO seen_books (content_key, first_seen) VALUES (?, ?)',
        variables: [Variable(contentKey), Variable(DateTime.now())],
        updates: {db.seenBooks},
        updateKind: UpdateKind.insert,
      ) >
      0;

  /// Puts a comic just found for the first time in [unreadCollection],
  /// unless it was read already: a position or a sitting for it, which a
  /// sidecar from another device brings along. Returns whether it went in.
  Future<bool> putInUnread(String contentKey) => db.transaction(() async {
    final read =
        await (db.select(db.progress)..where((p) => p.contentKey.equals(contentKey))).getSingleOrNull() != null ||
        await (db.select(db.readLog)
                  ..where((r) => r.contentKey.equals(contentKey))
                  ..limit(1))
                .getSingleOrNull() !=
            null;
    return !read && await addToCollection(contentKey, unreadCollection);
  });

  /// Takes a comic being opened out of [unreadCollection]. Returns whether
  /// it was in it, so its sidecar needs writing.
  Future<bool> leaveUnread(String contentKey) async =>
      await (db.update(db.collectionBooks)
            ..where((c) => c.contentKey.equals(contentKey) & c.name.equals(unreadCollection) & c.removedAt.isNull()))
          .write(CollectionBooksCompanion(removedAt: Value(DateTime.now()))) >
      0;

  /// Sittings with books, newest first, for the History tab.
  Stream<List<HistoryEntry>> watchHistory({int limit = 300}) => _live(
    {db.readLog},
    () =>
        (db.select(db.readLog)
              ..orderBy([(r) => OrderingTerm(expression: r.startedAt, mode: OrderingMode.desc)])
              ..limit(limit))
            .get()
            .then(
              (rows) => [
                for (final r in rows)
                  HistoryEntry(key: r.contentKey, startedAt: r.startedAt, endedAt: r.endedAt, pages: r.pages),
              ],
            ),
  );
}

/// One sitting with a book, for the History tab.
class HistoryEntry {
  const HistoryEntry({required this.key, required this.startedAt, required this.endedAt, required this.pages});

  final String key;
  final DateTime startedAt;
  final DateTime endedAt;

  /// Pages shown, each counted once.
  final int pages;

  Duration get duration => endedAt.difference(startedAt);
}
