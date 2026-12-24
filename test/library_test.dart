import 'dart:async';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:comicredr/src/app.dart';
import 'package:comicredr/src/data/app_database.dart';
import 'package:comicredr/src/data/settings_store.dart';
import 'package:comicredr/src/library/library_screen.dart';
import 'package:comicredr/src/library/library_store.dart';
import 'package:comicredr/src/library/providers.dart';
import 'package:comicredr/src/library/scanner.dart';
import 'package:comicredr/src/providers.dart';
import 'package:comicredr/src/reader/reader_notifier.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:reader_input/reader_input.dart';

import 'support/fixtures.dart';
import 'support/waits.dart';

/// A CBZ with a ComicInfo.xml naming its series and number.
String writeInfoBook(Directory dir, String name, int pages, {required String series, required String number}) {
  final a = Archive();
  for (var i = 1; i <= pages; i++) {
    a.addFile(ArchiveFile.bytes('page$i.png', [...png, i, number.hashCode & 0xff]));
  }
  a.addFile(
    ArchiveFile.string(
      'ComicInfo.xml',
      '<ComicInfo><Series>$series</Series><Number>$number</Number><Writer>Will Eisner</Writer></ComicInfo>',
    ),
  );
  final path = '${dir.path}/$name';
  File(path).writeAsBytesSync(ZipEncoder().encodeBytes(a));
  return path;
}

/// A shelf with a folder series of two (files named by issue only, one
/// with ComicInfo.xml), a comic in a folder of its own, a folder book, a
/// README and a RAR. The folders name the books: the folder a book is in
/// is its "series" name (docs/architecture.md).
void writeShelf(Directory root) {
  final spirit = Directory('${root.path}/The Spirit')..createSync();
  writeInfoBook(spirit, '2.cbz', 3, series: 'The Spirit', number: '2');
  writeBook(spirit, '1.cbz', 4);
  final indie = Directory('${root.path}/Indie')..createSync();
  writeBook(indie, 'Barefoot Bride.cbz', 5);
  final folder = Directory('${root.path}/Pepper Carrot e06')..createSync();
  for (var i = 1; i <= 2; i++) {
    File('${folder.path}/p$i.png').writeAsBytesSync([...png, i]);
  }
  File('${root.path}/README.txt').writeAsStringSync('not a comic');
  File('${root.path}/real.cbr').writeAsBytesSync([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00, 0, 0, 0]);
}

void main() {
  test("the phone's bottom tabs have labels short enough not to break", () {
    // Seven tabs share a 411 dp phone: "Collections" wrapped as "Collectio ns".
    for (final t in LibraryTab.values) {
      expect(t.short.length, lessThanOrEqualTo(7), reason: t.label);
    }
  });

  late Directory tmp;
  late Directory root;
  late String covers;
  late AppDatabase db;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('library_test');
    root = Directory('${tmp.path}/Comics')..createSync();
    covers = '${tmp.path}/covers';
    db = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  group('scanner', () {
    test('finds books, names them by their folders, writes covers and skips what it cannot read', () async {
      writeShelf(root);
      final store = LibraryStore(db);
      final scanner = LibraryScanner(store, coverDir: covers, workers: 2);
      await store.addRoot(root.path);
      await scanner.scan();

      final books = await store.books();
      // The folder each book is in names it; the digits-only file name is
      // the issue number; a folder book directly in the root goes by its
      // own parsed name.
      expect(books.map((b) => b.name).toSet(), {'The Spirit #1', 'The Spirit #2', 'Indie', 'Pepper Carrot #6'});
      final spirit = books.where((b) => b.series == 'The Spirit').toList();
      expect(spirit.map((b) => b.number), unorderedEquals(['1', '2']));
      expect(spirit.firstWhere((b) => b.number == '2').writers, ['Will Eisner'], reason: 'from ComicInfo.xml');
      expect(books.firstWhere((b) => b.name == 'Pepper Carrot #6').format, 'folder');
      for (final b in books) {
        expect(File('$covers/${b.key}.jpg').existsSync(), isTrue, reason: 'cover for ${b.name}');
      }
      expect(scanner.last.failed.map((f) => f.$1.split('/').last), ['real.cbr']);
      expect(scanner.last.failed.single.$2, contains('RAR'));

      // Phase one finds nothing new: no book is opened again.
      await scanner.scan();
      expect(scanner.last.total, 1, reason: 'only the RAR, which is retried');
      await scanner.dispose();
    });

    test('a renamed book keeps its key and progress; a deleted one leaves the library', () async {
      final store = LibraryStore(db);
      final scanner = LibraryScanner(store, coverDir: covers, workers: 1);
      final path = writeBook(root, 'Daredevil 181.cbz', 4);
      writeBook(root, 'Swamp Thing 21.cbz', 3);
      await store.addRoot(root.path);
      await scanner.scan();
      final key = (await store.books()).firstWhere((b) => b.series == 'Daredevil').key;
      await db
          .into(db.progress)
          .insert(ProgressCompanion.insert(contentKey: key, page: 2, percent: 0.6, updatedAt: DateTime.now()));

      File(path).renameSync('${root.path}/Daredevil 181 (1982).cbz');
      await scanner.scan();
      final moved = (await store.books()).firstWhere((b) => b.series == 'Daredevil');
      expect((moved.key, moved.path.endsWith('(1982).cbz'), moved.page, moved.inProgress), (key, true, 2, true));

      File('${root.path}/Swamp Thing 21.cbz').deleteSync();
      await scanner.scan();
      expect((await store.books()).map((b) => b.series), ['Daredevil']);
      await scanner.dispose();
    });

    test('a loose image beside comics is a one-page comic; a folder of only images stays one book', () async {
      final store = LibraryStore(db);
      final scanner = LibraryScanner(store, coverDir: covers, workers: 1);
      writeBook(root, 'Daredevil 181.cbz', 4);
      File('${root.path}/Sunday Strip 7.png').writeAsBytesSync([...png, 7]);
      File('${root.path}/cat.gif').writeAsBytesSync([0x47, 0x49, 0x46, 0x38, 0x39, 0x61]); // Not a comic.
      final folder = Directory('${root.path}/Pepper Carrot e06')..createSync();
      for (var i = 1; i <= 3; i++) {
        File('${folder.path}/p$i.png').writeAsBytesSync([...png, i]);
      }
      await store.addRoot(root.path);
      await scanner.scan();

      final books = {for (final b in await store.books()) b.name: b};
      expect(books.keys.toSet(), {'Daredevil #181', 'Sunday Strip #7', 'Pepper Carrot #6'});
      expect((books['Sunday Strip #7']!.format, books['Sunday Strip #7']!.pageCount), ('image', 1));
      expect((books['Pepper Carrot #6']!.format, books['Pepper Carrot #6']!.pageCount), ('folder', 3));
      expect(File('$covers/${books['Sunday Strip #7']!.key}.jpg').existsSync(), isTrue);
      expect(scanner.last.failed, isEmpty);
      await scanner.dispose();
    });

    test('a library folder that cannot be read keeps its comics, and says so', () async {
      final store = LibraryStore(db);
      final scanner = LibraryScanner(store, coverDir: covers, workers: 1);
      writeBook(root, 'Solo.cbz', 2);
      await store.addRoot(root.path);
      await scanner.scan();
      root.renameSync('${root.path} unplugged');
      ScanStatus? last;
      final sub = scanner.status.listen((s) => last = s);
      await scanner.scan();
      await pumpEventQueue();
      expect(await store.books(), hasLength(1), reason: 'an unplugged drive is not an empty one');
      expect(last!.running, isFalse);
      expect(last!.failed.single.$1, root.path);
      expect(last!.failed.single.$2, contains('cannot be read'));

      Directory('${root.path} unplugged').renameSync(root.path);
      await scanner.scan();
      await pumpEventQueue();
      expect(last!.failed, isEmpty);
      expect(await store.books(), hasLength(1));
      await sub.cancel();
      await scanner.dispose();
    });

    test('thousands of comics gone from a folder leave the library', () async {
      final store = LibraryStore(db);
      final id = await store.addRoot(root.path);
      await db.batch((b) {
        b.insertAll(db.books, [
          for (var i = 0; i < 40000; i++)
            BooksCompanion.insert(
              contentKey: 'k$i',
              title: 't',
              series: 's',
              pageCount: 1,
              format: 'cbz',
              addedAt: Value(DateTime(2026)),
            ),
        ]);
        b.insertAll(db.files, [
          for (var i = 0; i < 40000; i++)
            FilesCompanion.insert(contentKey: 'k$i', rootId: id, relPath: '$i.cbz', size: 1, mtime: DateTime(2026)),
        ]);
      });
      await store.forgetFiles(id, [for (var i = 1; i < 40000; i++) '$i.cbz']);
      expect((await store.filesUnder(id)).keys, ['0.cbz'], reason: 'more than SQLite takes in one statement');
    });

    test('the library is read again at once after a change, and once more when a scan ends', () async {
      final store = LibraryStore(db);
      final seen = <int>[];
      final sub = store.watchRoots().listen((r) => seen.add(r.length));
      Future<void> until(int n) async {
        for (var i = 0; i < 200 && (seen.isEmpty || seen.last != n); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(seen.last, n);
      }

      await until(0);
      await store.addRoot('/a');
      await until(1);
      await store.whileScanning(() async {
        await store.addRoot('/b');
        await store.addRoot('/c');
      });
      await until(3);
      unawaited(sub.cancel()); // Done only when the next change comes.
    });

    test('removing a folder forgets its books', () async {
      final store = LibraryStore(db);
      final scanner = LibraryScanner(store, coverDir: covers, workers: 1);
      writeBook(root, 'Solo.cbz', 2);
      final id = await store.addRoot(root.path);
      await scanner.scan();
      expect(await store.books(), hasLength(1));
      await store.removeRoot(id);
      expect(await store.books(), isEmpty);
      await scanner.dispose();
    });
  });

  group('screen', () {
    Future<ProviderContainer> pumpApp(
      WidgetTester tester, {
      Size size = const Size(1280, 800),
      String? initialPath,
      Keymap? keymap,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            coverDirProvider.overrideWithValue(covers),
            classicCvOnly,
            if (keymap != null) keymapProvider.overrideWithValue(keymap),
          ],
          child: ComicRedrApp(initialPath: initialPath),
        ),
      );
      await tester.pump();
      return ProviderScope.containerOf(tester.element(find.byType(ComicRedrApp)));
    }

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
        await tester.pump();
      }
    }

    Future<void> key(WidgetTester tester, LogicalKeyboardKey k, {String? character}) async {
      await tester.sendKeyEvent(k, character: character);
      await settle(tester);
    }

    Future<void> scan(WidgetTester tester, ProviderContainer c) async {
      await tester.runAsync(() async {
        await c.read(libraryStoreProvider).addRoot(root.path);
        await c.read(scannerProvider).scan();
      });
      await settle(tester);
    }

    /// A key or tap that opens a book: the book opens on isolates and real
    /// files, which only finish on the real event loop.
    Future<void> opening(WidgetTester tester, Future<void> Function() action) async {
      await tester.runAsync(() async {
        await action();
        await Future<void>.delayed(const Duration(milliseconds: 500));
      });
      await settle(tester);
    }

    String status(WidgetTester tester) => tester.widget<Text>(find.byKey(const Key('status'))).data!;

    testWidgets('an empty library offers to add a folder', (tester) async {
      await pumpApp(tester);
      await settle(tester);
      expect(find.byKey(const Key('addRootEmpty')), findsOneWidget);
      expect(find.text('Open a comic'), findsOneWidget);
    });

    testWidgets('keys move over the books, open one, and Esc comes back', (tester) async {
      writeShelf(root);
      final c = await pumpApp(tester);
      await scan(tester, c);
      expect(status(tester), '4 books  ·  1 could not be read');
      // The Books tab: every book, in file order.
      await key(tester, LogicalKeyboardKey.tab); // The sidebar.
      await key(tester, LogicalKeyboardKey.keyB);
      await key(tester, LogicalKeyboardKey.enter); // Books tab.
      expect(find.text('The Spirit #1'), findsOneWidget);
      expect(find.text('The Spirit #2'), findsOneWidget);
      expect(find.text('Indie'), findsOneWidget);

      await key(tester, LogicalKeyboardKey.keyL); // Indie.
      await key(tester, LogicalKeyboardKey.keyL); // Pepper Carrot #6.
      await key(tester, LogicalKeyboardKey.keyL); // The Spirit #1.
      // The wide layout shows the selection in the detail pane.
      expect(
        find.descendant(of: find.byKey(const Key('detail')), matching: find.text('Not started · 4 pages')),
        findsOneWidget,
      );
      await opening(tester, () => tester.sendKeyEvent(LogicalKeyboardKey.enter)); // Opens it.
      expect(c.read(readerProvider).book?.title, 'The Spirit #1');

      // ] follows the folder (#1 → #2).
      await tester.runAsync(() => c.read(readerProvider.notifier).handle(const ReaderCommand(ReaderIntent.nextBook)));
      await settle(tester);
      expect(c.read(readerProvider).book?.title, 'The Spirit #2');
      await tester.runAsync(() => c.read(readerProvider.notifier).handle(const ReaderCommand(ReaderIntent.nextBook)));
      await settle(tester);
      expect(status(tester), 'No next book in this folder');

      // mm bookmarks the page; Esc goes back to the library, to the books,
      // and the book shows its bookmark in the detail pane.
      await key(tester, LogicalKeyboardKey.keyL);
      await tester.runAsync(() => c.read(readerProvider.notifier).handle(const ReaderCommand(ReaderIntent.bookmark)));
      await settle(tester);
      // Read for over five minutes: the comic counts as started.
      c.read(readerProvider.notifier).clock = () => DateTime.now().add(const Duration(minutes: 6));
      await key(tester, LogicalKeyboardKey.escape);
      expect(c.read(readerProvider).book, isNull);
      expect(find.text('The Spirit #2'), findsWidgets);
      await tester.tap(find.text('The Spirit #2').first);
      await settle(tester);
      expect(find.text('Page 2'), findsOneWidget);
      expect(find.text('On page 2 of 3'), findsOneWidget);

      // The sidebar's R goes to Reading.
      await key(tester, LogicalKeyboardKey.tab);
      await key(tester, LogicalKeyboardKey.keyR);
      await key(tester, LogicalKeyboardKey.enter);
      expect(find.text('The Spirit #2'), findsOneWidget);
      expect(find.text('Indie'), findsNothing, reason: 'never opened');
    });

    bool sidebarFocused(WidgetTester tester) =>
        tester.widget<Focus>(find.byKey(const Key('librarySidebar'))).focusNode!.hasPrimaryFocus;

    int underlines(WidgetTester tester) => tester
        .widgetList<Text>(find.descendant(of: find.byType(NavigationRail), matching: find.byType(Text)))
        .where(
          (text) =>
              text.textSpan is TextSpan &&
              (text.textSpan! as TextSpan).children!.any(
                (span) => span is TextSpan && span.style?.decoration == TextDecoration.underline,
              ),
        )
        .length;

    LibraryTab current(WidgetTester tester) => tester.state<LibraryScreenState>(find.byType(LibraryScreen)).tab;

    testWidgets('Tab focuses the sidebar; each letter works only there, with an underline', (tester) async {
      writeShelf(root);
      final c = await pumpApp(tester);
      await scan(tester, c);
      expect(underlines(tester), 0);
      await key(tester, LogicalKeyboardKey.keyB);
      expect(current(tester), LibraryTab.folders, reason: 'B outside the sidebar is no navigation');
      await key(tester, LogicalKeyboardKey.tab);
      expect(current(tester), LibraryTab.folders, reason: 'Tab moves focus, not the destination');
      expect(sidebarFocused(tester), isTrue);
      expect(underlines(tester), 6);
      for (final (letter, destination) in [
        (LogicalKeyboardKey.keyR, LibraryTab.reading),
        (LogicalKeyboardKey.keyB, LibraryTab.books),
        (LogicalKeyboardKey.keyC, LibraryTab.collections),
        (LogicalKeyboardKey.keyH, LibraryTab.history),
        (LogicalKeyboardKey.keyF, LibraryTab.folders),
        (LogicalKeyboardKey.keyM, LibraryTab.bookmarks),
      ]) {
        await key(tester, letter);
        expect(current(tester), destination);
        expect(sidebarFocused(tester), isTrue);
        expect(underlines(tester), 6);
        expect(c.read(readerProvider).book, isNull);
      }
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyB, character: 'B');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await settle(tester);
      expect(current(tester), LibraryTab.books, reason: 'uppercase letters work too');
      await key(tester, LogicalKeyboardKey.keyM);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await settle(tester);
      expect(current(tester), LibraryTab.bookmarks, reason: 'Alt+B is no sidebar letter');
      await key(tester, LogicalKeyboardKey.tab);
      expect(sidebarFocused(tester), isFalse);
      expect(underlines(tester), 0);
      await key(tester, LogicalKeyboardKey.keyB);
      expect(current(tester), LibraryTab.bookmarks);
      await tester.tap(find.text('Books').first);
      await settle(tester);
      expect(sidebarFocused(tester), isFalse);
      expect(underlines(tester), 0);
      await key(tester, LogicalKeyboardKey.keyB);
      expect(current(tester), LibraryTab.books, reason: 'a pointer-selected destination enables no hidden letters');
    });

    /// `g` and a capital letter, as typed: g, then Shift and the letter.
    Future<void> goKey(WidgetTester tester, LogicalKeyboardKey letter, String character) async {
      await tester.sendKeyEvent(LogicalKeyboardKey.keyG, character: 'g');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(letter, character: character);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await settle(tester);
    }

    const goKeys = [
      (LogicalKeyboardKey.keyR, 'R', LibraryTab.reading),
      (LogicalKeyboardKey.keyB, 'B', LibraryTab.books),
      (LogicalKeyboardKey.keyC, 'C', LibraryTab.collections),
      (LogicalKeyboardKey.keyH, 'H', LibraryTab.history),
      (LogicalKeyboardKey.keyF, 'F', LibraryTab.folders),
      (LogicalKeyboardKey.keyM, 'M', LibraryTab.bookmarks),
    ];

    testWidgets('gR gB gC gH gF gM go to their tab from the content, the sidebar and an open comic', (tester) async {
      writeShelf(root);
      final c = await pumpApp(tester);
      await scan(tester, c);
      // From the content, without the sidebar.
      for (final (letter, character, destination) in goKeys) {
        await goKey(tester, letter, character);
        expect(current(tester), destination, reason: 'g$character');
        expect(sidebarFocused(tester), isFalse);
      }
      // From the focused sidebar: the keys come back to the content.
      await key(tester, LogicalKeyboardKey.tab);
      expect(sidebarFocused(tester), isTrue);
      await goKey(tester, LogicalKeyboardKey.keyB, 'B');
      expect(current(tester), LibraryTab.books);
      // With a comic open: it closes and the tab shows.
      await key(tester, LogicalKeyboardKey.tab);
      expect(sidebarFocused(tester), isFalse);
      await key(tester, LogicalKeyboardKey.keyL);
      await opening(tester, () => tester.sendKeyEvent(LogicalKeyboardKey.enter));
      expect(c.read(readerProvider).book, isNotNull);
      await tester.runAsync(() async {
        await tester.sendKeyEvent(LogicalKeyboardKey.keyG, character: 'g');
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyH, character: 'H');
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await Future<void>.delayed(const Duration(milliseconds: 500));
      });
      await settle(tester);
      expect(c.read(readerProvider).book, isNull);
      expect(current(tester), LibraryTab.history);
    });

    testWidgets('ga opens a random unread comic, from the library and over the one open', (tester) async {
      writeShelf(root);
      final c = await pumpApp(tester);
      await scan(tester, c);
      final library = tester.state<LibraryScreenState>(find.byType(LibraryScreen));
      Future<void> ga() => opening(tester, () async {
        await tester.sendKeyEvent(LogicalKeyboardKey.keyG, character: 'g');
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA, character: 'a');
      });
      final opened = <String>[];
      for (var i = 0; i < 3; i++) {
        await ga();
        final book = c.read(readerProvider).book;
        expect(book, isNotNull, reason: 'ga number ${i + 1} opened a comic');
        expect(opened, isNot(contains(book!.key)), reason: 'the open comic is never picked again at once');
        opened.add(book.key);
        // Read for over five minutes: it is being read now, so no longer unread.
        c.read(readerProvider.notifier).clock = () => DateTime.now().add(const Duration(minutes: 6));
        await opening(tester, () => c.read(readerProvider.notifier).close());
        await opening(tester, () => c.read(readerProvider.notifier).open(book.path));
        c.read(readerProvider.notifier).clock = DateTime.now;
      }
      // The fourth readable comic is the last unread one; then nothing is left.
      expect(library.randomUnread(except: c.read(readerProvider).book?.key), isNotNull);
      await ga();
      final last = c.read(readerProvider).book!;
      expect(opened, isNot(contains(last.key)));
      expect(library.randomUnread(except: last.key), isNull);
    });

    testWidgets('sidebar arrows, ends and exit keys; prefixes and pointer/search focus stay local', (tester) async {
      writeShelf(root);
      final c = await pumpApp(tester);
      await scan(tester, c);
      await key(tester, LogicalKeyboardKey.tab);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(current(tester), LibraryTab.bookmarks);
      await key(tester, LogicalKeyboardKey.keyK);
      expect(current(tester), LibraryTab.folders);
      await key(tester, LogicalKeyboardKey.end);
      expect(current(tester), LibraryTab.bookmarks);
      await key(tester, LogicalKeyboardKey.home);
      expect(current(tester), LibraryTab.reading);
      for (final exit in [LogicalKeyboardKey.enter, LogicalKeyboardKey.escape, LogicalKeyboardKey.arrowRight]) {
        await key(tester, exit);
        expect(sidebarFocused(tester), isFalse);
        expect(underlines(tester), 0);
        await key(tester, LogicalKeyboardKey.tab);
      }
      await key(tester, LogicalKeyboardKey.keyG); // Must not leave a global g prefix.
      await key(tester, LogicalKeyboardKey.tab);
      await key(tester, LogicalKeyboardKey.keyC);
      expect(find.byKey(const Key('collectionDialog')), findsNothing);
      await key(tester, LogicalKeyboardKey.tab);
      await tester.tap(find.byKey(const Key('search')));
      await settle(tester);
      expect(underlines(tester), 0);
      await tester.enterText(find.byKey(const Key('search')), 'bcfh');
      expect(current(tester), LibraryTab.reading, reason: 'letters in search are text');
      await key(tester, LogicalKeyboardKey.escape);
      await key(tester, LogicalKeyboardKey.tab);
      await key(tester, LogicalKeyboardKey.f11);
      expect(c.read(readerProvider).fullscreen, isTrue, reason: 'non-character global keys still work');
    });

    testWidgets('configured cycle keys enter and leave sidebar; its prefix clears on blur', (tester) async {
      writeShelf(root);
      final map = Keymap([
        for (final b in Keymap.defaults().bindings)
          if (b.intent != ReaderIntent.cycleModeForward && b.intent != ReaderIntent.cycleModeBack) b,
        const Binding(['g', 'y'], ReaderIntent.cycleModeForward),
        const Binding(['C-t'], ReaderIntent.cycleModeBack),
      ]);
      final c = await pumpApp(tester, keymap: map);
      await scan(tester, c);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyG);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyY);
      await settle(tester);
      expect(sidebarFocused(tester), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyG);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyY);
      await settle(tester);
      expect(sidebarFocused(tester), isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyG);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyY);
      await settle(tester);
      await key(tester, LogicalKeyboardKey.keyG);
      await key(tester, LogicalKeyboardKey.escape);
      expect(sidebarFocused(tester), isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyG);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyY);
      await settle(tester);
      await key(tester, LogicalKeyboardKey.keyB);
      expect(current(tester), LibraryTab.books, reason: 'no old prefix takes B');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(tester);
      expect(sidebarFocused(tester), isFalse);
    });

    testWidgets('passive wide details pointer input leaves sidebar focus', (tester) async {
      writeShelf(root);
      final c = await pumpApp(tester);
      await scan(tester, c);
      await key(tester, LogicalKeyboardKey.tab);
      await key(tester, LogicalKeyboardKey.keyB);
      await key(tester, LogicalKeyboardKey.enter);
      await key(tester, LogicalKeyboardKey.keyL);
      final title = find.descendant(of: find.byKey(const Key('detail')), matching: find.text('Indie'));
      expect(title, findsOneWidget);
      await key(tester, LogicalKeyboardKey.tab);
      await tester.tap(title);
      await settle(tester);
      expect(sidebarFocused(tester), isFalse);
      expect(underlines(tester), 0);
      await key(tester, LogicalKeyboardKey.keyC);
      expect(current(tester), LibraryTab.books, reason: 'passive details taps enable no hidden shortcut');
      await key(tester, LogicalKeyboardKey.tab);
      await tester.sendEventToBinding(
        PointerScrollEvent(position: tester.getCenter(title), scrollDelta: const Offset(0, 20)),
      );
      await settle(tester);
      expect(sidebarFocused(tester), isFalse, reason: 'scrolling the details also leaves keyboard navigation');
      await key(tester, LogicalKeyboardKey.tab);
      await key(tester, LogicalKeyboardKey.keyH);
      await tester.tapAt(const Offset(500, 500)); // Blank space in an empty History pane.
      await settle(tester);
      expect(sidebarFocused(tester), isFalse);
      expect(underlines(tester), 0);
    });

    testWidgets('ambiguous sidebar digit bindings finish on deadline and cancel on blur', (tester) async {
      writeShelf(root);
      final map = Keymap([
        for (final b in Keymap.defaults().bindings)
          if (b.intent != ReaderIntent.cycleModeForward &&
              b.intent != ReaderIntent.cycleModeBack &&
              b.keys.first != '1')
            b,
        const Binding(['1', '1'], ReaderIntent.cycleModeForward),
        const Binding(['1', '1', '1'], ReaderIntent.cycleModeForward),
        const Binding(['C-t'], ReaderIntent.cycleModeBack),
      ]);
      final c = await pumpApp(tester, keymap: map);
      await scan(tester, c);
      Future<void> toggle() async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
      }

      await toggle();
      expect(sidebarFocused(tester), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit1, character: '1');
      await tester.sendKeyEvent(LogicalKeyboardKey.digit1, character: '1');
      expect(sidebarFocused(tester), isTrue, reason: 'the shorter binding waits for a possible third digit');
      await tester.pump(const Duration(milliseconds: 500));
      expect(sidebarFocused(tester), isFalse, reason: '11 fires when 111 did not follow');
      await toggle();
      await tester.sendKeyEvent(LogicalKeyboardKey.digit1, character: '1');
      await tester.sendKeyEvent(LogicalKeyboardKey.digit1, character: '1');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(sidebarFocused(tester), isFalse);
      await toggle();
      await tester.pump(const Duration(milliseconds: 500));
      expect(sidebarFocused(tester), isTrue, reason: 'blur cancelled the old deadline');
    });

    testWidgets('resizing a focused sidebar to bottom tabs releases its letters', (tester) async {
      writeShelf(root);
      final c = await pumpApp(tester);
      await scan(tester, c);
      await key(tester, LogicalKeyboardKey.tab);
      expect(sidebarFocused(tester), isTrue);
      tester.view.physicalSize = const Size(411, 800);
      await settle(tester);
      expect(find.byKey(const Key('librarySidebar')), findsNothing);
      await key(tester, LogicalKeyboardKey.tab);
      expect(current(tester), LibraryTab.bookmarks);
      await key(tester, LogicalKeyboardKey.keyC);
      expect(current(tester), LibraryTab.bookmarks);
    });

    testWidgets('phone bottom navigation keeps Tab cycling', (tester) async {
      writeShelf(root);
      final c = await pumpApp(tester, size: const Size(411, 800));
      await scan(tester, c);
      await key(tester, LogicalKeyboardKey.tab);
      expect(current(tester), LibraryTab.bookmarks);
      expect(find.byKey(const Key('librarySidebar')), findsNothing);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await key(tester, LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(current(tester), LibraryTab.folders);
    });

    testWidgets('/ searches, Enter returns to the covers, Esc clears', (tester) async {
      writeShelf(root);
      final c = await pumpApp(tester);
      await scan(tester, c);
      await key(tester, LogicalKeyboardKey.tab);
      await key(tester, LogicalKeyboardKey.keyB);
      await key(tester, LogicalKeyboardKey.enter); // Books tab.
      expect(find.text('The Spirit #1'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.slash, character: '/');
      await tester.enterText(find.byKey(const Key('search')), 'eisner');
      await settle(tester);
      expect(find.text('The Spirit #2'), findsOneWidget);
      expect(find.text('The Spirit #1'), findsNothing);
      expect(find.text('Indie'), findsNothing);
      // l typed into the field is text, not a key command.
      expect(c.read(readerProvider).book, isNull);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      await opening(tester, () => tester.sendKeyEvent(LogicalKeyboardKey.enter)); // Opens the first result.
      expect(c.read(readerProvider).book?.title, 'The Spirit #2');
      await key(tester, LogicalKeyboardKey.escape);
      await key(tester, LogicalKeyboardKey.escape); // Clears the search.
      expect(find.text('Indie'), findsOneWidget);
    });

    testWidgets('/ still reaches the search after a folder opens while it is typed in', (tester) async {
      writeShelf(root);
      final c = await pumpApp(tester);
      await scan(tester, c);
      await tester.tap(find.descendant(of: find.byType(NavigationRail), matching: find.text('Folders')));
      await settle(tester);
      await key(tester, LogicalKeyboardKey.backspace); // Up to the list of library folders.
      await key(tester, LogicalKeyboardKey.slash, character: '/');
      await tester.enterText(find.byKey(const Key('search')), 'pepper');
      await settle(tester);
      // A click on the folder while the cursor is in the search box.
      await tester.tap(find.text('Comics'), kind: PointerDeviceKind.mouse);
      await settle(tester);
      expect(find.byKey(const Key('breadcrumb')), findsOneWidget);
      expect(find.text('Barefoot Bride'), findsNothing);

      bool searching() => tester.widget<TextField>(find.byKey(const Key('search'))).focusNode!.hasFocus;
      // The click took the cursor out of the box, and the keys still work.
      expect(searching(), isFalse);
      await key(tester, LogicalKeyboardKey.slash, character: '/');
      expect(searching(), isTrue);
      // The last search is selected, so typing replaces it.
      final text = tester.widget<TextField>(find.byKey(const Key('search'))).controller!;
      expect(text.selection, const TextSelection(baseOffset: 0, extentOffset: 6));
      // Enter goes to the first result; the keys work again.
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      expect(searching(), isFalse);
      await opening(tester, () => tester.sendKeyEvent(LogicalKeyboardKey.enter));
      expect(c.read(readerProvider).book?.title, 'Pepper Carrot #6');
    });

    testWidgets('an empty library folder shows a plain tile and its details', (tester) async {
      writeShelf(root);
      final empty = Directory('${tmp.path}/Empty')..createSync();
      final c = await pumpApp(tester);
      await scan(tester, c);
      await tester.runAsync(() => c.read(libraryStoreProvider).addRoot(empty.path));
      await settle(tester);
      await tester.tap(find.descendant(of: find.byType(NavigationRail), matching: find.text('Folders')));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('Empty'), findsOneWidget);
      await tester.tap(find.text('Empty'));
      await settle(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the Folders tab walks into sub-folders and back out', (tester) async {
      writeShelf(root);
      final old = Directory('${root.path}/Indie/Old')..createSync();
      writeBook(old, 'Old One.cbz', 2);
      final c = await pumpApp(tester);
      await scan(tester, c);
      await tester.tap(find.descendant(of: find.byType(NavigationRail), matching: find.text('Folders')));
      await settle(tester);
      // The only library folder: the tab starts inside it. Backspace goes up
      // to the list of library folders: the one, with every book under it.
      expect(find.byKey(const Key('breadcrumb')), findsOneWidget);
      await key(tester, LogicalKeyboardKey.backspace);
      // Comics, selected, so its details beside the covers name it too.
      expect(find.descendant(of: find.byKey(const Key('grid')), matching: find.text('Comics')), findsOneWidget);
      expect(find.text('5 books'), findsWidgets);

      await key(tester, LogicalKeyboardKey.keyL); // Selects it.
      await key(tester, LogicalKeyboardKey.enter); // Into Comics.
      // Sub-folders first, then the books; a folder of pages is a book.
      expect(find.byKey(const Key('breadcrumb')), findsOneWidget);
      expect(find.text('Indie'), findsWidgets);
      expect(find.text('2 books'), findsWidgets, reason: 'the The Spirit folder counts its two');
      // The search box has all of a wide header that the path leaves.
      tester.view.physicalSize = const Size(2600, 800);
      await settle(tester);
      final box = tester.getRect(find.byType(TextField));
      final crumbs = tester.getRect(find.byKey(const Key('breadcrumb')));
      expect(box.left - crumbs.right, closeTo(12, 1));
      expect(box.width, greaterThan(800));
      tester.view.physicalSize = const Size(1280, 800);
      await settle(tester);
      expect(find.text('Pepper Carrot #6'), findsWidgets);
      expect(find.text('The Spirit'), findsWidgets, reason: 'the folder tile, not its books');
      expect(find.text('The Spirit #1'), findsNothing, reason: 'it is inside the The Spirit folder');
      expect(find.text('Barefoot Bride'), findsNothing, reason: 'it is inside Indie');

      await key(tester, LogicalKeyboardKey.enter); // Indie is selected first.
      expect(find.text('Old'), findsWidgets);
      await tester.tap(find.text('Old').first); // A tap goes straight in.
      await settle(tester);
      expect(find.text('Old'), findsWidgets, reason: 'the book in it is named by the folder');

      // The breadcrumb goes back to any folder above.
      await tester.tap(find.descendant(of: find.byKey(const Key('breadcrumb')), matching: find.text('Comics')));
      await settle(tester);
      expect(find.text('Indie'), findsWidgets);
      expect(find.text('Old'), findsNothing);

      // Esc goes up a folder, with the folder you left selected.
      await key(tester, LogicalKeyboardKey.enter);
      await key(tester, LogicalKeyboardKey.escape);
      expect(find.descendant(of: find.byKey(const Key('detail')), matching: find.text('Indie')), findsOneWidget);
      // Backspace goes up a folder too, and does nothing at the top.
      await key(tester, LogicalKeyboardKey.backspace);
      expect(find.byKey(const Key('breadcrumb')), findsNothing);
      expect(find.text('5 books'), findsWidgets);
      await key(tester, LogicalKeyboardKey.backspace);
      expect(find.text('5 books'), findsWidgets);

      // A book opens from inside a folder.
      await key(tester, LogicalKeyboardKey.enter); // Into Comics; Indie, the first folder, is selected.
      await key(tester, LogicalKeyboardKey.enter); // Into Indie; Old, the first in it, is selected.
      await key(tester, LogicalKeyboardKey.keyL); // The book in it, named Indie.
      await opening(tester, () => tester.sendKeyEvent(LogicalKeyboardKey.enter));
      expect(c.read(readerProvider).book?.title, 'Indie');
      // Esc from the reader comes back to the same folder.
      await key(tester, LogicalKeyboardKey.escape);
      expect(find.text('Old'), findsWidgets);
      // Backspace in the search field edits the text; it does not go up.
      await key(tester, LogicalKeyboardKey.slash, character: '/');
      await tester.enterText(find.byKey(const Key('search')), 'ol');
      await key(tester, LogicalKeyboardKey.backspace);
      expect(find.byKey(const Key('breadcrumb')), findsOneWidget);
      expect(find.text('Old'), findsWidgets);
      await tester.enterText(find.byKey(const Key('search')), '');
      await settle(tester);

      // Indie emptied on disk while shown: the view goes up to Comics.
      await tester.runAsync(() async {
        Directory('${root.path}/Indie').deleteSync(recursive: true);
        await c.read(scannerProvider).scan();
      });
      await settle(tester);
      expect(find.text('Old'), findsNothing);
      expect(find.text('The Spirit'), findsWidgets);
      expect(find.text('No books in this folder any more.'), findsNothing);
    });

    testWidgets('a comic with copies in two folders shows in both, and opens the copy you are on', (tester) async {
      final nancy = Directory('${root.path}/Nancy')..createSync();
      final unread = Directory('${root.path}/Unread/Nancy')..createSync(recursive: true);
      final copy = writeBook(nancy, 'Nancy.cbz', 3);
      File(copy).copySync('${unread.path}/Nancy.cbz');
      final c = await pumpApp(tester);
      await scan(tester, c);
      final books = await tester.runAsync(() => c.read(libraryStoreProvider).books());
      expect(books, hasLength(1), reason: 'one comic, two files');
      expect(books!.single.copies.map((f) => f.path), [p.normalize('${unread.path}/Nancy.cbz')]);
      expect(books.single.name, 'Nancy');

      await tester.tap(find.descendant(of: find.byType(NavigationRail), matching: find.text('Folders')));
      await settle(tester);
      await key(tester, LogicalKeyboardKey.backspace); // Up to the list of library folders.
      expect(find.text('2 books'), findsWidgets, reason: 'a file in each folder');
      await key(tester, LogicalKeyboardKey.keyL);
      await key(tester, LogicalKeyboardKey.enter); // Into Comics.
      // "Unread" sorts first; its copy is a folder of its own now.
      await tester.tap(find.text('Unread').first);
      await settle(tester);
      await tester.tap(find.text('Nancy').first);
      await settle(tester);
      await opening(tester, () => tester.sendKeyEvent(LogicalKeyboardKey.enter));
      expect(c.read(readerProvider).book?.path, p.normalize('${unread.path}/Nancy.cbz'));
      await key(tester, LogicalKeyboardKey.escape);

      await tester.tap(find.descendant(of: find.byKey(const Key('breadcrumb')), matching: find.text('Comics')));
      await settle(tester);
      await tester.tap(find.text('Nancy').first);
      await settle(tester);
      expect(find.text('Nancy'), findsWidgets);
    });

    testWidgets('shuffle shows a random page of each book in a folder, remembered across starts', (tester) async {
      writeShelf(root);
      final c = await pumpApp(tester);
      await scan(tester, c);
      await tester.tap(find.descendant(of: find.byType(NavigationRail), matching: find.text('Folders')));
      await settle(tester);
      // The only library folder: the tab starts inside it.
      await key(tester, LogicalKeyboardKey.keyL); // Its first item.
      Finder shuffled() => find.byWidgetPredicate(
        (w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('shuffled-'),
      );
      expect(shuffled(), findsNothing);

      // S turns it on: every book tile makes a page other than its cover,
      // and a folder's tile a page of a comic in it.
      await key(tester, LogicalKeyboardKey.keyS, character: 'S');
      for (var i = 0; i < 50 && shuffled().evaluate().length < 3; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
        await tester.pump();
      }
      final keys = {for (final e in shuffled().evaluate()) (e.widget.key! as ValueKey<String>).value};
      expect(keys, hasLength(3), reason: 'the Indie and The Spirit folders, and Pepper Carrot');
      final indie = (await tester.runAsync(() => c.read(libraryStoreProvider).books()))!
          .firstWhere((b) => b.name == 'Indie');
      expect(keys.where((k) => k.startsWith('shuffled-${indie.key}-')), hasLength(1), reason: 'the Indie folder');
      final pages = Directory('$covers/pages')
          .listSync(recursive: true)
          .whereType<File>()
          .map((f) => p.basename(f.path));
      expect(pages, isNot(contains('1.jpg')), reason: 'the cover is never the pick');
      expect(find.byKey(const Key('reshuffle')), findsOneWidget);
      final saved = await tester.runAsync(() => SettingsStore(db).loadBool(SettingsStore.shuffle));
      expect(saved, isTrue);

      // gs picks again; the grid scrolling or rebuilding does not.
      await tester.pump();
      expect({for (final e in shuffled().evaluate()) (e.widget.key! as ValueKey<String>).value}, keys);
      var changed = false;
      for (var round = 0; round < 8 && !changed; round++) {
        await key(tester, LogicalKeyboardKey.keyG, character: 'g');
        await key(tester, LogicalKeyboardKey.keyS, character: 's');
        for (var i = 0; i < 5; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
          await tester.pump();
        }
        changed = !{for (final e in shuffled().evaluate()) (e.widget.key! as ValueKey<String>).value}.containsAll(keys);
      }
      expect(changed, isTrue, reason: 'The Spirit #1 has four pages to pick from');

      // A book still opens where it was.
      await key(tester, LogicalKeyboardKey.keyL);
      await key(tester, LogicalKeyboardKey.keyL);
      await key(tester, LogicalKeyboardKey.keyL); // Pepper Carrot, after the two folders.
      await opening(tester, () => tester.sendKeyEvent(LogicalKeyboardKey.enter));
      expect(c.read(readerProvider).book, isNotNull);
      expect(c.read(readerProvider).page, 0);
      await key(tester, LogicalKeyboardKey.escape);

      // A new start keeps shuffle on; S turns it off. (In the library: the
      // comic just read would open at start otherwise.)
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => SettingsStore(db).saveBool(SettingsStore.continueAtStart, false));
      final c2 = await pumpApp(tester);
      await settle(tester);
      await tester.tap(find.descendant(of: find.byType(NavigationRail), matching: find.text('Folders')));
      await settle(tester);
      expect(find.byKey(const Key('breadcrumb')), findsOneWidget, reason: 'inside Comics');
      for (var i = 0; i < 50 && shuffled().evaluate().length < 3; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
        await tester.pump();
      }
      expect(shuffled(), findsNWidgets(3));
      await key(tester, LogicalKeyboardKey.keyS, character: 'S');
      expect(shuffled(), findsNothing);
      expect(find.byKey(const Key('reshuffle')), findsNothing);
      expect(c2.read(readerProvider).book, isNull);
    });

    testWidgets('S shuffles the Books and Collections tabs too, a collection with a page of one of its comics', (
      tester,
    ) async {
      writeShelf(root);
      final c = await pumpApp(tester);
      await scan(tester, c);
      // A collection, so the Collections tab has a group tile to shuffle.
      await tester.runAsync(() async {
        final store = c.read(libraryStoreProvider);
        final books = await store.books();
        await store.addToCollection(books.first.key, 'Barefoot');
      });
      Finder shuffled() => find.byWidgetPredicate(
        (w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('shuffled-'),
      );
      Future<void> waitFor(int n) async {
        for (var i = 0; i < 50 && shuffled().evaluate().length < n; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
          await tester.pump();
        }
      }

      await tester.tap(find.text('Collections').first);
      await settle(tester);
      expect(shuffled(), findsNothing);
      await key(tester, LogicalKeyboardKey.keyS, character: 'S');
      await waitFor(1);
      expect(shuffled(), findsOneWidget, reason: 'the Barefoot collection');
      expect(find.byKey(const Key('shuffle')), findsOneWidget);

      await tester.tap(find.text('Books').first);
      await settle(tester);
      await waitFor(4);
      expect(shuffled(), findsNWidgets(4), reason: 'every book, shuffle stays on across tabs');
      await key(tester, LogicalKeyboardKey.keyS, character: 'S');
      expect(shuffled(), findsNothing);
    });

    testWidgets('F filters the Folders tab by type, length and date, the bar clears it, and it is kept', (
      tester,
    ) async {
      writeShelf(root);
      File('${root.path}/Sunday Strip 7.png').writeAsBytesSync([...png, 7]);
      writeBook(root, 'Long Saga.cbz', 30);
      // The Spirit #2 last changed two years ago; the rest just now.
      File('${root.path}/The Spirit/2.cbz').setLastModifiedSync(DateTime.now().subtract(const Duration(days: 730)));
      final c = await pumpApp(tester);
      await scan(tester, c);
      await tester.tap(find.descendant(of: find.byType(NavigationRail), matching: find.text('Folders')));
      await settle(tester);
      await key(tester, LogicalKeyboardKey.backspace); // Up to the list of library folders.
      expect(find.descendant(of: find.byKey(const Key('grid')), matching: find.text('6 books')), findsOneWidget);
      await key(tester, LogicalKeyboardKey.keyL);
      await key(tester, LogicalKeyboardKey.enter); // Into Comics.
      expect(find.byKey(const Key('filterBarClear')), findsNothing);

      // F opens the filter; only the types the library has are offered.
      await key(tester, LogicalKeyboardKey.keyF, character: 'F');
      expect(find.byKey(const Key('filterDialog')), findsOneWidget);
      expect(find.byKey(const Key('filterType-cbz')), findsOneWidget);
      expect(find.byKey(const Key('filterType-pdf')), findsNothing);
      await tester.tap(find.byKey(const Key('filterType-image')));
      await settle(tester);
      await tester.tap(find.byKey(const Key('filterDone')));
      await settle(tester);
      expect(find.text('Sunday Strip #7'), findsWidgets);
      expect(find.text('The Spirit #1'), findsNothing);
      expect(find.text('Pepper Carrot #6'), findsNothing);
      expect(find.text('Indie'), findsNothing, reason: 'nothing in it passes');
      expect(
        find.descendant(of: find.byKey(const Key('filterBarType')), matching: find.text('Single image')),
        findsOne,
      );
      // It combines with the search.
      await key(tester, LogicalKeyboardKey.slash, character: '/');
      await tester.enterText(find.byKey(const Key('search')), 'spirit');
      await settle(tester);
      expect(find.text('Nothing matches "spirit" with this filter.'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('search')), '');
      await settle(tester);

      // Its x takes the type off; the bar goes with the last part.
      await tester.tap(
        find.descendant(
          of: find.byKey(const Key('filterBarType')),
          matching: find.byTooltip('Take this off the filter'),
        ),
      );
      await settle(tester);
      expect(find.byKey(const Key('filterBarClear')), findsNothing);
      expect(find.text('The Spirit'), findsWidgets, reason: 'the folder tile; its books are inside it');

      // By length: of these only the comic of 30 pages is 24 to 63 pages
      // long. (The cursor is still in the search box, so by the button.)
      await tester.tap(find.byKey(const Key('filter')));
      await settle(tester);
      await tester.ensureVisible(find.byKey(const Key('filterPages-to64')));
      await settle(tester);
      await tester.tap(find.byKey(const Key('filterPages-to64')));
      await settle(tester);
      await tester.tap(find.byKey(const Key('filterDone')));
      await settle(tester);
      expect(find.text('Long Saga'), findsWidgets);
      expect(find.text('The Spirit #1'), findsNothing);
      expect(find.text('Sunday Strip #7'), findsNothing);
      expect(
        find.descendant(of: find.byKey(const Key('filterBarPages')), matching: find.text('24 to 63 pages')),
        findsOne,
      );
      expect(
        await tester.runAsync(() => SettingsStore(db).loadString(SettingsStore.folderFilter)),
        contains('"pages":"to64"'),
      );
      await tester.tap(
        find.descendant(
          of: find.byKey(const Key('filterBarPages')),
          matching: find.byTooltip('Take this off the filter'),
        ),
      );
      await settle(tester);
      expect(find.byKey(const Key('filterBarClear')), findsNothing);

      // By date: only the book changed over a year ago; the header button
      // opens it too.
      await tester.tap(find.byKey(const Key('filter')));
      await settle(tester);
      // The test font's wide letters wrap the sizes above onto more lines
      // than the app's own font does, which leaves this chip out of sight.
      await tester.ensureVisible(find.byKey(const Key('filterDate-older')));
      await settle(tester);
      await tester.tap(find.byKey(const Key('filterDate-older')));
      await settle(tester);
      await tester.tap(find.byKey(const Key('filterDone')));
      await settle(tester);
      expect(find.text('The Spirit'), findsWidgets, reason: 'the folder holds the only book that old');
      expect(find.text('Pepper Carrot #6'), findsNothing);
      expect(find.text('Sunday Strip #7'), findsNothing);
      final saved = await tester.runAsync(() => SettingsStore(db).loadString(SettingsStore.folderFilter));
      expect(saved, contains('older'));

      // A new start keeps it; up at the top the count is what passes.
      await tester.pumpWidget(const SizedBox());
      await pumpApp(tester);
      await settle(tester);
      await tester.tap(find.descendant(of: find.byType(NavigationRail), matching: find.text('Folders')));
      await settle(tester);
      await key(tester, LogicalKeyboardKey.backspace);
      expect(find.byKey(const Key('filterBarClear')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const Key('grid')), matching: find.text('1 book')), findsOneWidget);

      // Too big for anything here: said so, and Clear filter brings all back.
      await key(tester, LogicalKeyboardKey.keyF, character: 'F');
      await tester.tap(find.byKey(const Key('filterSize-over200')));
      await settle(tester);
      await key(tester, LogicalKeyboardKey.escape); // Closes the dialog.
      expect(find.byKey(const Key('filterDialog')), findsNothing);
      expect(find.text('No comics match the filter.'), findsOneWidget);
      await tester.tap(find.byKey(const Key('filterBarClear')));
      await settle(tester);
      expect(find.descendant(of: find.byKey(const Key('grid')), matching: find.text('6 books')), findsOneWidget);
      expect(await tester.runAsync(() => SettingsStore(db).loadString(SettingsStore.folderFilter)), isNull);
    });

    testWidgets('gS, go and gO sort the Folders tab, by key and by the button, and the order is kept', (tester) async {
      // Page counts tell them apart: Alpha 3, Beta 9, Gamma 5.
      writeBook(root, 'Alpha.cbz', 3);
      writeBook(root, 'Beta.cbz', 9);
      writeBook(root, 'Gamma.cbz', 5);
      final c = await pumpApp(tester);
      await scan(tester, c);
      final books = (await tester.runAsync(() => c.read(libraryStoreProvider).books()))!;
      final seriesOf = {for (final b in books) b.key: b.series};
      // The covers in reading order, by where they are on screen.
      List<String> shown() {
        final covers = find
            .byWidgetPredicate((w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('b:'))
            .evaluate()
            .toList();
        final at = {for (final e in covers) e: tester.getTopLeft(find.byWidget(e.widget))};
        covers.sort((a, b) => at[a]!.dy != at[b]!.dy ? at[a]!.dy.compareTo(at[b]!.dy) : at[a]!.dx.compareTo(at[b]!.dx));
        return [for (final e in covers) seriesOf[(e.widget.key! as ValueKey<String>).value.split(':')[1]]!];
      }

      Future<void> alt(String letter) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyEvent(
          LogicalKeyboardKey(LogicalKeyboardKey.keyA.keyId + letter.codeUnitAt(0) - 0x61),
          character: letter,
        );
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        await settle(tester);
      }

      Future<String?> saved() =>
          tester.runAsync(() => SettingsStore(db).loadString(SettingsStore.folderSort)).then((v) => v);

      await tester.tap(find.descendant(of: find.byType(NavigationRail), matching: find.text('Folders')));
      await settle(tester);
      expect(find.byKey(const Key('breadcrumb')), findsOneWidget, reason: 'inside Comics, the only library folder');
      expect(shown(), ['Alpha', 'Beta', 'Gamma']);
      expect(find.text('Sort: Name, A to Z'), findsOneWidget);

      // gS opens the window; Alt+P sorts by pages, most first, at once.
      await key(tester, LogicalKeyboardKey.keyG, character: 'g');
      await key(tester, LogicalKeyboardKey.keyS, character: 'S');
      expect(find.byKey(const Key('sortDialog')), findsOneWidget);
      await alt('p');
      expect(shown(), ['Beta', 'Gamma', 'Alpha']);
      expect(await saved(), 'pages');
      // Alt+R turns it round; Alt+D closes the window.
      await alt('r');
      expect(shown(), ['Alpha', 'Gamma', 'Beta']);
      expect(await saved(), 'pages:reversed');
      await alt('d');
      expect(find.byKey(const Key('sortDialog')), findsNothing);
      expect(find.text('Sort: Pages, fewest first'), findsOneWidget);

      // go: the next order (issue), still reversed, and a notice says so.
      await key(tester, LogicalKeyboardKey.keyG, character: 'g');
      await key(tester, LogicalKeyboardKey.keyO, character: 'o');
      expect(shown(), ['Gamma', 'Beta', 'Alpha']);
      expect(find.text('Sorted by issue, last to first'), findsOneWidget);
      // gO: the other way round.
      await key(tester, LogicalKeyboardKey.keyG, character: 'g');
      await key(tester, LogicalKeyboardKey.keyO, character: 'O');
      expect(shown(), ['Alpha', 'Beta', 'Gamma']);
      expect(await saved(), 'issue');

      // A new start keeps it; the button opens the window, a chip picks.
      await tester.runAsync(() => SettingsStore(db).saveString(SettingsStore.folderSort, 'pages'));
      await tester.pumpWidget(const SizedBox());
      await pumpApp(tester);
      await settle(tester);
      await tester.tap(find.descendant(of: find.byType(NavigationRail), matching: find.text('Folders')));
      await settle(tester);
      expect(shown(), ['Beta', 'Gamma', 'Alpha']);
      await tester.tap(find.byKey(const Key('sort')));
      await settle(tester);
      await tester.tap(find.byKey(const Key('sort-name')));
      await settle(tester);
      await key(tester, LogicalKeyboardKey.escape);
      expect(find.byKey(const Key('sortDialog')), findsNothing);
      expect(shown(), ['Alpha', 'Beta', 'Gamma']);
      expect(await saved(), isNull, reason: 'the usual order is no setting');
    });

    testWidgets('every tab that lists comics has an order of its own: the Books tab sorted, Folders left be', (
      tester,
    ) async {
      // Page counts tell them apart: Alpha 3, Beta 9, Gamma 5.
      writeBook(root, 'Alpha.cbz', 3);
      writeBook(root, 'Beta.cbz', 9);
      writeBook(root, 'Gamma.cbz', 5);
      final c = await pumpApp(tester);
      await scan(tester, c);
      final books = (await tester.runAsync(() => c.read(libraryStoreProvider).books()))!;
      final seriesOf = {for (final b in books) b.key: b.series};
      List<String> shown() {
        final covers = find
            .byWidgetPredicate((w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('b:'))
            .evaluate()
            .toList();
        final at = {for (final e in covers) e: tester.getTopLeft(find.byWidget(e.widget))};
        covers.sort((a, b) => at[a]!.dy != at[b]!.dy ? at[a]!.dy.compareTo(at[b]!.dy) : at[a]!.dx.compareTo(at[b]!.dx));
        return [for (final e in covers) seriesOf[(e.widget.key! as ValueKey<String>).value.split(':')[1]]!];
      }

      Future<String?> saved(String setting) =>
          tester.runAsync(() => SettingsStore(db).loadString(setting)).then((v) => v);
      Future<void> tab(String name) async {
        await tester.tap(find.descendant(of: find.byType(NavigationRail), matching: find.text(name)));
        await settle(tester);
      }

      // The Reading tab has its own usual order, last read; nothing saved.
      await tab('Reading');
      expect(find.text('Sort: Last read, latest first'), findsOneWidget);

      await tab('Books');
      expect(shown(), ['Alpha', 'Beta', 'Gamma']);
      expect(find.text('Sort: Name, A to Z'), findsOneWidget);
      // gS opens the window for this tab; Alt+P sorts by pages at once.
      await key(tester, LogicalKeyboardKey.keyG, character: 'g');
      await key(tester, LogicalKeyboardKey.keyS, character: 'S');
      expect(find.text('Sort the Books tab'), findsOneWidget);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyP, character: 'p');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await settle(tester);
      await key(tester, LogicalKeyboardKey.escape);
      expect(shown(), ['Beta', 'Gamma', 'Alpha']);
      expect(await saved(SettingsStore.booksSort), 'pages');
      // gO turns it round.
      await key(tester, LogicalKeyboardKey.keyG, character: 'g');
      await key(tester, LogicalKeyboardKey.keyO, character: 'O');
      expect(shown(), ['Alpha', 'Gamma', 'Beta']);
      expect(await saved(SettingsStore.booksSort), 'pages:reversed');

      // The Folders tab keeps its own order, and its go leaves Books be.
      await tab('Folders');
      expect(find.text('Sort: Name, A to Z'), findsOneWidget);
      expect(await saved(SettingsStore.folderSort), isNull);
      await key(tester, LogicalKeyboardKey.keyG, character: 'g');
      await key(tester, LogicalKeyboardKey.keyO, character: 'o');
      expect(await saved(SettingsStore.folderSort), 'added');
      expect(await saved(SettingsStore.booksSort), 'pages:reversed');

      // A new start keeps the Books tab's order; the Reading tab picked by
      // name is saved as such, its usual order being another.
      await tester.pumpWidget(const SizedBox());
      await pumpApp(tester);
      await settle(tester);
      await tab('Books');
      expect(shown(), ['Alpha', 'Gamma', 'Beta']);
      expect(find.text('Sort: Pages, fewest first'), findsOneWidget);
      await tab('Reading');
      await tester.tap(find.byKey(const Key('sort')));
      await settle(tester);
      await tester.tap(find.byKey(const Key('sort-name')));
      await settle(tester);
      await key(tester, LogicalKeyboardKey.escape);
      expect(await saved(SettingsStore.readingSort), 'name');
    });

    /// The app's own start: first frame, the start-up scan, the books.
    Future<void> starting(WidgetTester tester) async {
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
        await tester.pump();
      }
    }

    testWidgets('a folder of comics given at start opens on the Folders tab there', (tester) async {
      writeShelf(root);
      Directory('${root.path}/Indie/Old').createSync();
      writeBook(Directory('${root.path}/Indie/Old'), 'Old One.cbz', 2);
      await LibraryStore(db).addRoot(root.path);
      final c = await pumpApp(tester, initialPath: '${root.path}/Indie');
      await starting(tester);
      // Inside the library folder Comics: walked to Indie, not added again.
      expect(c.read(readerProvider).book, isNull);
      expect(find.byKey(const Key('breadcrumb')), findsOneWidget);
      expect(find.text('Indie'), findsWidgets);
      expect(find.text('Old'), findsWidgets);
      expect((await LibraryStore(db).roots()).length, 1);
      await key(tester, LogicalKeyboardKey.backspace); // Up to Comics.
      expect(find.text('Indie'), findsWidgets, reason: 'the folder you came from stays selected');
      // Read last by the scan, which may still be making covers.
      await eventually(tester, () => expect(find.text('The Spirit'), findsWidgets), settle: settle);
      await eventually(tester, () => expect(find.text('Pepper Carrot #6'), findsWidgets), settle: settle);
    });

    testWidgets('a folder outside the library given at start is added and shown', (tester) async {
      writeShelf(root);
      final c = await pumpApp(tester, initialPath: '${root.path}/Indie');
      await starting(tester);
      expect(c.read(readerProvider).book, isNull);
      expect((await LibraryStore(db).roots()).map((r) => r.path), ['${root.path}/Indie']);
      expect(find.byKey(const Key('breadcrumb')), findsOneWidget);
      expect(find.text('Barefoot Bride'), findsWidgets);
    });

    testWidgets('a folder of page images given at start opens as a book', (tester) async {
      writeShelf(root);
      final c = await pumpApp(tester, initialPath: '${root.path}/Pepper Carrot e06');
      await starting(tester);
      expect(c.read(readerProvider).book?.title, isNotNull);
      expect(await LibraryStore(db).roots(), isEmpty);
    });

    bool inside(WidgetTester tester) => find.byKey(const Key('breadcrumb')).evaluate().isNotEmpty;
    Future<void> chooseFolders(WidgetTester tester) async {
      await tester.tap(find.descendant(of: find.byType(NavigationRail), matching: find.text('Folders')));
      await settle(tester);
    }

    testWidgets('the library starts on Folders inside the only library folder, a comic begun or not', (tester) async {
      writeShelf(root);
      // Scanned before the app starts, on the real event loop (isolates).
      await tester.runAsync(() async {
        final store = LibraryStore(db);
        final scanner = LibraryScanner(store, coverDir: covers, workers: 1);
        await store.addRoot(root.path);
        await scanner.scan();
        await scanner.dispose();
        // A comic part way read: the library used to open on Reading for it.
        final key = (await store.books()).firstWhere((b) => b.name == 'Indie').key;
        await db
            .into(db.progress)
            .insert(ProgressCompanion.insert(contentKey: key, page: 2, percent: 0.6, updatedAt: DateTime.now()));
      });
      final c = await pumpApp(tester);
      await starting(tester);
      expect(c.read(readerProvider).book, isNull);
      expect(current(tester), LibraryTab.folders);
      expect(inside(tester), isTrue, reason: 'inside Comics, not on its one tile');
      await eventually(tester, () => expect(find.text('The Spirit'), findsWidgets), settle: settle);
      expect(find.text('Indie'), findsWidgets);
    });

    testWidgets('Backspace goes up to the library folders and stays; choosing Folders again goes back in', (
      tester,
    ) async {
      writeShelf(root);
      final c = await pumpApp(tester);
      await scan(tester, c);
      expect(inside(tester), isTrue);

      // Backspace: the list of library folders, the one tile.
      await key(tester, LogicalKeyboardKey.backspace);
      expect(inside(tester), isFalse);
      expect(find.descendant(of: find.byKey(const Key('grid')), matching: find.text('Comics')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const Key('grid')), matching: find.text('4 books')), findsOneWidget);
      // It stays there, whatever builds the screen again: a scan, more keys.
      await scan(tester, c);
      await key(tester, LogicalKeyboardKey.keyL);
      await key(tester, LogicalKeyboardKey.backspace);
      expect(inside(tester), isFalse);
      expect(find.descendant(of: find.byKey(const Key('grid')), matching: find.text('4 books')), findsOneWidget);

      // Folders chosen again goes back in.
      await chooseFolders(tester);
      expect(inside(tester), isTrue);
      expect(find.text('The Spirit'), findsWidgets);

      // The breadcrumb's Folders goes up and stays up too.
      await tester.tap(find.descendant(of: find.byKey(const Key('breadcrumb')), matching: find.text('Folders')));
      await settle(tester);
      expect(inside(tester), isFalse);
      await scan(tester, c);
      expect(inside(tester), isFalse);
      // Another tab and back: chosen again, so inside.
      await tester.tap(find.descendant(of: find.byType(NavigationRail), matching: find.text('Books')));
      await settle(tester);
      await chooseFolders(tester);
      expect(inside(tester), isTrue);

      // Walking into the library folder from the list is as before.
      await key(tester, LogicalKeyboardKey.backspace);
      await key(tester, LogicalKeyboardKey.enter); // The folder left is selected.
      expect(inside(tester), isTrue);
    });

    testWidgets('with two library folders the top of Folders lists both', (tester) async {
      writeShelf(root);
      final other = Directory('${tmp.path}/Other')..createSync();
      writeBook(other, 'Solo.cbz', 2);
      final c = await pumpApp(tester);
      await scan(tester, c);
      await tester.runAsync(() async {
        await c.read(libraryStoreProvider).addRoot(other.path);
        await c.read(scannerProvider).scan();
      });
      await settle(tester);
      // Chosen again: the top, which lists both.
      await chooseFolders(tester);
      expect(inside(tester), isFalse);
      expect(find.descendant(of: find.byKey(const Key('grid')), matching: find.text('Comics')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const Key('grid')), matching: find.text('Other')), findsOneWidget);
      // A new start opens there too.
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => SettingsStore(db).saveBool(SettingsStore.continueAtStart, false));
      await pumpApp(tester);
      await starting(tester);
      expect(current(tester), LibraryTab.folders);
      expect(inside(tester), isFalse);
      expect(find.descendant(of: find.byKey(const Key('grid')), matching: find.text('Comics')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const Key('grid')), matching: find.text('Other')), findsOneWidget);
    });

    testWidgets('a library folder added after start is entered', (tester) async {
      writeShelf(root);
      final c = await pumpApp(tester);
      await settle(tester);
      expect(find.byKey(const Key('addRootEmpty')), findsOneWidget);
      expect(current(tester), LibraryTab.folders);
      await scan(tester, c); // Adds Comics, as the first start's ~/Comics is.
      expect(inside(tester), isTrue);
      expect(find.text('The Spirit'), findsWidgets);
      expect(find.text('Pepper Carrot #6'), findsWidgets);
    });

    testWidgets('on a phone-sized screen a tap goes into a folder, and back comes out', (tester) async {
      writeShelf(root);
      final c = await pumpApp(tester, size: const Size(400, 800));
      await scan(tester, c);
      // The bottom tab: the header inside a folder names the tab too.
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Folders')));
      await settle(tester);
      // Inside Comics, the only library folder; a tap goes into The Spirit.
      expect(find.byKey(const Key('folderUp')), findsOneWidget);
      await tester.tap(find.text('The Spirit'));
      await settle(tester);
      expect(find.text('The Spirit #1'), findsOneWidget);
      // Android's back gesture goes up a folder at a time.
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.text('The Spirit'), findsOneWidget);
      await tester.tap(find.byKey(const Key('folderUp')));
      await settle(tester);
      expect(find.byKey(const Key('folderUp')), findsNothing);
      expect(
        find.descendant(of: find.byKey(const Key('grid')), matching: find.text('Comics')),
        findsOneWidget,
        reason: 'the list of library folders',
      );
    });

    testWidgets('on a phone-sized screen a tap shows the book, and Read opens it', (tester) async {
      writeShelf(root);
      final c = await pumpApp(tester, size: const Size(400, 800));
      await scan(tester, c);
      expect(find.byType(NavigationBar), findsOneWidget);
      // The Folders tab, inside Comics, the only library folder.
      await tester.tap(find.text('The Spirit'));
      await settle(tester);
      await tester.tap(find.text('The Spirit #1'));
      await settle(tester);
      expect(find.text('Not started · 4 pages'), findsOneWidget);
      await opening(tester, () => tester.tap(find.byKey(const Key('read'))));
      expect(c.read(readerProvider).book?.title, 'The Spirit #1');
    });
  });
}
