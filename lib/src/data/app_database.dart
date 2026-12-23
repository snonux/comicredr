import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/common.dart' show CommonDatabase;

import 'data_dirs.dart';

part 'app_database.g.dart';

/// The app's index (design plan section 6). It is a cache: what a comic
/// knows about itself lives in its sidecar (section 7, M8), and deleting
/// this database loses nothing that a rescan cannot rebuild.
///
/// Books are keyed by content key (SHA-1 of the first 64 KiB plus the file
/// size), so progress follows a file that is renamed or copied.
class Books extends Table {
  TextColumn get contentKey => text()();
  TextColumn get title => text()();

  /// The folder the book is in names it (`Batman` for
  /// `Batman/Batman 181.cbz`), so the title reads `Batman #181`; a book
  /// directly in a library root goes by its file name. Folders give the
  /// library its structure, so this is a display fact, not a grouping one.
  TextColumn get series => text()();
  TextColumn get number => text().nullable()();
  IntColumn get pageCount => integer()();
  TextColumn get format => text()(); // zip, pdf, folder
  DateTimeColumn get addedAt => dateTime().withDefault(currentDateAndTime)();

  // Metadata from ComicInfo.xml or the file name (M7).
  TextColumn get issueTitle => text().nullable()();
  IntColumn get volume => integer().nullable()();
  IntColumn get year => integer().nullable()();
  TextColumn get writers => text().nullable()(); // comma-separated
  TextColumn get artists => text().nullable()();
  TextColumn get summary => text().nullable()();

  @override
  Set<Column> get primaryKey => {contentKey};
}

/// A folder the library watches (design plan section 4). Books under it are
/// found by scanning; a real path on both Linux and Android.
@DataClassName('LibraryRoot')
class Roots extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get path => text().unique()();
  DateTimeColumn get addedAt => dateTime().withDefault(currentDateAndTime)();

  /// When a scan of the folder first went through to the end. Until then
  /// what a scan finds there was there already, not new (Unread).
  DateTimeColumn get scannedAt => dateTime().nullable()();
}

/// The same book can live at many paths, across roots. `relPath` is relative
/// to its root; size and mtime let a rescan skip unchanged files.
@DataClassName('BookFile')
@TableIndex(name: 'files_content_key', columns: {#contentKey})
class Files extends Table {
  TextColumn get contentKey => text().references(Books, #contentKey)();
  IntColumn get rootId => integer()();
  TextColumn get relPath => text()();
  IntColumn get size => integer()();
  DateTimeColumn get mtime => dateTime()();

  @override
  Set<Column> get primaryKey => {rootId, relPath};
}

class Progress extends Table {
  TextColumn get contentKey => text()();
  IntColumn get page => integer()();
  IntColumn get panel => integer().nullable()();
  RealColumn get percent => real()();
  BoolColumn get finished => boolean().withDefault(const Constant(false))();
  DateTimeColumn get updatedAt => dateTime()();

  /// The rest of the spot as JSON: guided and balloon mode, the balloon,
  /// spread and direction, zoom and scroll. See ReadingPosition.
  TextColumn get viewJson => text().nullable()();

  @override
  Set<Column> get primaryKey => {contentKey};
}

/// UUID ids, so two devices that never talk cannot collide.
class Bookmarks extends Table {
  TextColumn get id => text()();
  TextColumn get contentKey => text()();
  IntColumn get page => integer()();
  IntColumn get panel => integer().nullable()();
  TextColumn get mark => text().nullable()(); // vi register a-z, null for anonymous
  TextColumn get note => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();

  /// Set when the bookmark is removed. The row stays, so a sidecar copied
  /// from another device that still has it cannot bring it back (M8).
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Detected regions, normalised to the page. `source` and `modelVer` let a
/// better detector replace only its own rows. `idx` is the reading order,
/// left to right; right-to-left books reorder when they load.
@DataClassName('PanelRow')
class Panels extends Table {
  TextColumn get contentKey => text()();
  IntColumn get page => integer()();
  IntColumn get idx => integer()();
  RealColumn get x => real()();
  RealColumn get y => real()();
  RealColumn get w => real()();
  RealColumn get h => real()();
  TextColumn get kind => text()(); // frame, balloon, caption
  TextColumn get source => text()(); // classicCv, model, manual
  IntColumn get modelVer => integer()();
  RealColumn get confidence => real()();

  /// A frame's outline when it is not its box (Panel.shape), as
  /// "x,y,x,y,..." in page coordinates; null for a rectangle.
  TextColumn get shape => text().nullable()();

  /// The model that drew an imported panel; unknown for older imports.
  TextColumn get modelName => text().nullable()();
  TextColumn get modelEffort => text().nullable()();

  @override
  Set<Column> get primaryKey => {contentKey, page, kind, idx, source};
}

/// Which pages a detector has looked at, and at which version, so a page
/// where it found nothing is not analysed again on every visit.
class AnalysedPages extends Table {
  TextColumn get contentKey => text()();
  IntColumn get page => integer()();
  TextColumn get source => text()(); // classicCv, model, manual
  IntColumn get modelVer => integer()();
  IntColumn get millis => integer()(); // detection time, for tuning
  DateTimeColumn get analysedAt => dateTime()();

  /// The part of the page the detector looked at once the scanned margins
  /// were cut off, as "left,top,right,bottom" (encodeTrim); null for the
  /// whole page. The confidence gate judges the frames against it.
  TextColumn get trim => text().nullable()();

  /// Attribution for an LLM drawing, including pages with no panels.
  /// Effort stays null when the harness cannot determine it.
  TextColumn get modelName => text().nullable()();
  TextColumn get modelEffort => text().nullable()();

  @override
  Set<Column> get primaryKey => {contentKey, page, source};
}

/// Hand edits to metadata, kept apart so a rescan never clobbers them.
class Overrides extends Table {
  TextColumn get contentKey => text()();
  TextColumn get field => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {contentKey, field};
}

/// Hand-made collections (design plan section 4): a book is in the
/// collection [name] from [addedAt] until [removedAt]. A collection is its
/// members, so it exists while it has one. Removal keeps the row, like a
/// removed bookmark, so an older sidecar cannot put the book back (M8).
@DataClassName('CollectionBook')
@TableIndex(name: 'collection_books_content_key', columns: {#contentKey})
class CollectionBooks extends Table {
  TextColumn get name => text()();
  TextColumn get contentKey => text()();
  DateTimeColumn get addedAt => dateTime()();
  DateTimeColumn get removedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {name, contentKey};
}

/// Every comic this install has found in a library folder, by content key,
/// and when it was first found. Never cleared, not even when the comic is
/// deleted, so a comic that comes back, moves or is copied is not new: only
/// one never seen before goes in the Unread collection
/// (`LibraryStore.unreadCollection`). Kept on this device only.
@DataClassName('SeenBook')
class SeenBooks extends Table {
  TextColumn get contentKey => text()();
  DateTimeColumn get firstSeen => dateTime()();

  @override
  Set<Column> get primaryKey => {contentKey};
}

/// One sitting with a book: when it began and ended, and how many pages
/// were shown. Kept on this device only (M8 reading history).
class ReadLog extends Table {
  TextColumn get contentKey => text()();
  DateTimeColumn get startedAt => dateTime()();
  DateTimeColumn get endedAt => dateTime()();
  IntColumn get pages => integer()();
}

/// App-wide settings as key and JSON value, for what the reader changes
/// from a key or, later, a settings screen. See SettingsStore.
@DataClassName('SettingRow')
class Settings extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

/// Comics on the S3 shelf, as this device last saw the bucket (design plan
/// section 13). A row whose book has no file here is a comic on S3 only,
/// shown with its cover until downloaded.
@DataClassName('S3Book')
class S3Books extends Table {
  @override
  String get tableName => 's3_books';

  TextColumn get contentKey => text()();

  /// The comic's manifest.json, as uploaded.
  TextColumn get manifest => text()();

  /// What still has to reach the bucket: upload, sidecar or remove; null
  /// when it is in step.
  TextColumn get pending => text().nullable()();

  /// When a change first started waiting, to send the oldest first.
  DateTimeColumn get pendingSince => dateTime().nullable()();

  /// The written_at of the bucket's sidecar as last sent or fetched.
  IntColumn get sidecarAt => integer().nullable()();

  /// Where the comic is on this device, relative to its library folder
  /// with `/`, when last looked: a change is a move made here, which the
  /// bucket's manifest then follows. Null until first looked.
  TextColumn get place => text().nullable()();

  /// The ETag of the bucket's manifest.json that [manifest] is, so a
  /// listing shows when another device changed it (a move made there).
  TextColumn get manifestEtag => text().nullable()();

  @override
  Set<Column> get primaryKey => {contentKey};
}

@DriftDatabase(
  tables: [
    Books,
    Roots,
    Files,
    Progress,
    Bookmarks,
    Panels,
    AnalysedPages,
    Overrides,
    SeenBooks,
    ReadLog,
    Settings,
    CollectionBooks,
    S3Books,
  ],
)
class AppDatabase extends _$AppDatabase {
  /// Lives in the app's data folder ([appDirs]: `~/Comics/.comicredr` or
  /// `~/.local/share/org.snonux.comicredr` on Linux), not in Documents,
  /// which may not exist.
  AppDatabase([QueryExecutor? executor])
    : super(
        executor ??
            driftDatabase(
              name: 'comicredr',
              native: const DriftNativeOptions(databaseDirectory: appDataDirectory, setup: _waitForLocks),
            ),
      );

  /// Another process reading the index (a second ComicRedr started by
  /// Open With, `sqlite3` in a terminal, an e2e script) holds a lock for
  /// a moment; without a busy timeout a write then failed at once with
  /// "database is locked", and the scan lost the comic it was writing.
  static void _waitForLocks(CommonDatabase db) => db.execute('PRAGMA busy_timeout = 5000');

  @override
  int get schemaVersion => 16;

  /// What the detector found about a book: redone by a reset of its panels.
  List<TableInfo<Table, Object?>> get detectionTables => [analysedPages, panels];

  /// What the reader made of a book: a full reset clears it, with the
  /// detection. Collections keep the book either way.
  List<TableInfo<Table, Object?>> get personalTables => [bookmarks, progress, readLog, overrides];

  /// The rows a sidecar merge replaces with the merged sidecar's.
  List<TableInfo<Table, Object?>> get sidecarMergedTables => [analysedPages, panels, bookmarks, collectionBooks];

  /// Everything kept about a book, for when its last copy is deleted.
  List<TableInfo<Table, Object?>> get bookTables => [...detectionTables, ...personalTables, collectionBooks];

  /// Deletes [contentKey]'s rows from each of [tables], every one of which
  /// has a `content_key` column, telling their watchers.
  Future<void> deleteBookRows(String contentKey, Iterable<TableInfo<Table, Object?>> tables) async {
    for (final t in tables) {
      await customUpdate(
        'DELETE FROM ${t.actualTableName} WHERE content_key = ?',
        variables: [Variable(contentKey)],
        updates: {t},
        updateKind: UpdateKind.delete,
      );
    }
  }

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onUpgrade: (m, from, to) async {
      if (from < 2) await m.createTable(analysedPages); // M4: guided view
      if (from < 3) await m.addColumn(progress, progress.viewJson); // Exact resume
      if (from < 4) {
        // M7: the library. Nothing wrote books before, so they start over.
        await m.createTable(roots);
        await m.deleteTable('books');
        await m.createTable(books);
      }
      if (from < 5) await m.createTable(settings); // Whole-page steps in guided view
      if (from < 6) await m.addColumn(bookmarks, bookmarks.deletedAt); // M8: sidecars
      if (from < 7) await m.createTable(collectionBooks); // M8: collections
      if (from < 8) await m.addColumn(panels, panels.shape); // Non-rectangular frames
      // Detection on trimmed pages; an index from before M4 got the column with the table.
      if (from >= 2 && from < 9) await m.addColumn(analysedPages, analysedPages.trim);
      // Every book's path and copies are looked up by content key.
      if (from < 10) await customStatement('CREATE INDEX IF NOT EXISTS files_content_key ON files (content_key)');
      if (from < 11) await m.createTable(s3Books); // S3 sync
      if (from < 12) {
        // Unread: the comics and folders the library has already are not new.
        await m.createTable(seenBooks);
        // An index from before M7 got the column with the table.
        final columns = await customSelect('PRAGMA table_info(roots)').get();
        if (!columns.any((c) => c.read<String>('name') == 'scanned_at')) await m.addColumn(roots, roots.scannedAt);
        await customStatement('UPDATE roots SET scanned_at = added_at');
        await customStatement(
          'INSERT OR IGNORE INTO seen_books (content_key, first_seen) SELECT content_key, added_at FROM books',
        );
      }
      if (from < 13) {
        for (final table in ['panels', 'analysed_pages']) {
          final columns = await customSelect('PRAGMA table_info($table)').get();
          final names = columns.map((c) => c.read<String>('name')).toSet();
          for (final name in ['model_name', 'model_effort']) {
            if (!names.contains(name)) {
              await customStatement('ALTER TABLE $table ADD COLUMN $name TEXT');
            }
          }
        }
      }
      if (from >= 11 && from < 14) {
        // S3 sync follows moves.
        final columns = await customSelect('PRAGMA table_info(s3_books)').get();
        final names = columns.map((c) => c.read<String>('name')).toSet();
        if (!names.contains('place')) await m.addColumn(s3Books, s3Books.place);
        if (!names.contains('manifest_etag')) await m.addColumn(s3Books, s3Books.manifestEtag);
      }
      if (from >= 4 && from < 15) {
        // Series are gone: folders name the books, so `series` becomes the
        // name of the folder the book is in (see [Books.series]). A book
        // directly in a library root keeps the name its file parsed to,
        // which the folder rule would give it anyway. A scan never reads
        // an unchanged book again, so the names are written here, not left
        // to the next scan. The column is added by hand rather than
        // m.addColumn, so it starts out empty and is filled before the
        // table is rebuilt with it NOT NULL. (A database whose books table
        // has the column already — an index a later version made — skips
        // straight to the rebuild.)
        final columns = await customSelect('PRAGMA table_info(books)').get();
        if (!columns.any((c) => c.read<String>('name') == 'series')) {
          // Only for an index whose series table never was; a real one has it.
          await customStatement(
            'CREATE TABLE IF NOT EXISTS series ('
            'id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, sort_name TEXT NOT NULL, '
            'rtl INTEGER NOT NULL DEFAULT 0)',
          );
          await customStatement('ALTER TABLE books ADD COLUMN series TEXT');
          final oldSeries = {
            for (final r in await customSelect('SELECT id, name FROM series').get())
              r.read<int>('id'): r.read<String>('name'),
          };
          final bookFiles = await customSelect(
            'SELECT b.content_key, b.series_id, f.rel_path FROM books b '
            'JOIN (SELECT content_key, rel_path, row_number() OVER '
            '(PARTITION BY content_key ORDER BY root_id, rel_path) AS n FROM files) f '
            'ON f.content_key = b.content_key AND f.n = 1',
          ).get();
          for (final r in bookFiles) {
            final rel = r.read<String>('rel_path');
            final folderName = p.split(rel).length > 1 ? p.basename(p.dirname(rel)) : null;
            final name = folderName ?? oldSeries[r.readNullable<int>('series_id')] ?? p.basenameWithoutExtension(rel);
            await customUpdate(
              'UPDATE books SET series = ? WHERE content_key = ?',
              variables: [Variable(name), Variable(r.read<String>('content_key'))],
            );
          }
          // Books whose file is gone from the index (a scan removes them
          // soon) still need the column: the name they had, or their file.
          await customStatement(
            "UPDATE books SET series = COALESCE((SELECT s.name FROM series s WHERE s.id = books.series_id), title) "
            'WHERE series IS NULL',
          );
        }
        await m.alterTable(TableMigration(books));
        await customStatement('DROP TABLE IF EXISTS series');
      }
      if (from < 16) {
        // Reading the library asks for each book's collections: without the
        // index every book read the whole table, a second at 5,000 comics.
        await customStatement(
          'CREATE INDEX IF NOT EXISTS collection_books_content_key ON collection_books (content_key)',
        );
      }
    },
  );
}
