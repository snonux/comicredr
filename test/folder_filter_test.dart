import 'package:comicredr/src/library/folder_filter.dart';
import 'package:comicredr/src/library/library_store.dart';
import 'package:flutter_test/flutter_test.dart';

LibraryBook book(String format, {int? size, DateTime? modified, int pages = 1}) => LibraryBook(
  key: '$format-$size-$modified-$pages',
  series: 'S',
  pageCount: pages,
  format: format,
  path: '/c/$format',
  addedAt: DateTime(2020),
  size: size,
  modified: modified,
);

void main() {
  final now = DateTime(2026, 9, 27, 12);

  test('no filter lets everything through, even without a size or date', () {
    expect(FolderFilter.none.isActive, isFalse);
    expect(FolderFilter.none.accepts(book('cbz'), now), isTrue);
  });

  test('types: none picked is every type, else only those picked', () {
    final f = FolderFilter.none.toggle('pdf').toggle('folder');
    expect(f.accepts(book('pdf'), now), isTrue);
    expect(f.accepts(book('folder'), now), isTrue);
    expect(f.accepts(book('cbz'), now), isFalse);
    expect(f.toggle('pdf').toggle('folder'), FolderFilter.none);
  });

  test('size ranges meet without a gap, in MB as file managers count', () {
    const mb = 1000000;
    expect(SizeRange.under10.accepts(10 * mb - 1), isTrue);
    expect(SizeRange.under10.accepts(10 * mb), isFalse);
    expect(SizeRange.to50.accepts(10 * mb), isTrue);
    expect(SizeRange.to200.accepts(199 * mb), isTrue);
    expect(SizeRange.over200.accepts(200 * mb), isTrue);
    expect(SizeRange.over200.accepts(null), isFalse);
    for (final bytes in [0, 5 * mb, 10 * mb, 50 * mb, 200 * mb, 900 * mb]) {
      final hits = SizeRange.values.where((r) => r != SizeRange.any && r.accepts(bytes));
      expect(hits, hasLength(1), reason: '$bytes bytes');
    }
  });

  test('date ranges count back from now', () {
    DateTime ago(int days) => now.subtract(Duration(days: days));
    expect(DateRange.day.accepts(now.subtract(const Duration(hours: 23)), now), isTrue);
    expect(DateRange.day.accepts(ago(2), now), isFalse);
    expect(DateRange.week.accepts(ago(6), now), isTrue);
    expect(DateRange.month.accepts(ago(31), now), isFalse);
    expect(DateRange.year.accepts(ago(300), now), isTrue);
    expect(DateRange.older.accepts(ago(300), now), isFalse);
    expect(DateRange.older.accepts(ago(400), now), isTrue);
    expect(DateRange.week.accepts(null, now), isFalse);
  });

  test('lengths meet without a gap; an unknown count passes only Any length', () {
    expect(PageRange.under24.accepts(23), isTrue);
    expect(PageRange.under24.accepts(24), isFalse);
    expect(PageRange.to64.accepts(24), isTrue);
    expect(PageRange.to64.accepts(64), isFalse);
    expect(PageRange.to200.accepts(64), isTrue);
    expect(PageRange.over200.accepts(200), isTrue);
    for (final pages in [1, 23, 24, 63, 64, 199, 200, 900]) {
      final hits = PageRange.values.where((r) => r != PageRange.any && r.accepts(pages));
      expect(hits, hasLength(1), reason: '$pages pages');
    }
    for (final r in PageRange.values) {
      expect(r.accepts(0), r == PageRange.any, reason: r.name);
    }
    const f = FolderFilter(pages: PageRange.to64);
    expect(f.isActive, isTrue);
    expect(f.accepts(book('cbz', pages: 30), now), isTrue);
    expect(f.accepts(book('cbz', pages: 3), now), isFalse);
    expect(f.copyWith(pages: PageRange.any), FolderFilter.none);
    expect(f.hashCode, isNot(FolderFilter.none.hashCode));
  });

  // 3i5: a comic of exactly 200 pages was in "Over 200 pages" and missing
  // from "64 to 200 pages". The one range that takes a comic must be the one
  // whose name says so, on the bound and right beside it.
  test('a length is named for the page counts it takes, up to its bounds', () {
    const named = {
      23: 'Under 24 pages',
      24: '24 to 63 pages',
      63: '24 to 63 pages',
      64: '64 to 199 pages',
      199: '64 to 199 pages',
      200: '200 pages or more',
      201: '200 pages or more',
    };
    String name(int pages) => PageRange.values.singleWhere((r) => r != PageRange.any && r.accepts(pages)).label;
    expect({for (final pages in named.keys) pages: name(pages)}, named);
  });

  test('a size is named for the bytes it takes, up to its bounds', () {
    const mb = 1000000;
    const named = {
      10 * mb - 1: 'Under 10 MB',
      10 * mb: '10 to under 50 MB',
      50 * mb - 1: '10 to under 50 MB',
      50 * mb: '50 to under 200 MB',
      199 * mb: '50 to under 200 MB',
      200 * mb - 1: '50 to under 200 MB',
      200 * mb: '200 MB or more',
      201 * mb: '200 MB or more',
    };
    String name(int bytes) => SizeRange.values.singleWhere((r) => r != SizeRange.any && r.accepts(bytes)).label;
    expect({for (final bytes in named.keys) bytes: name(bytes)}, named);
  });

  test('the parts combine', () {
    const f = FolderFilter(formats: {'cbz'}, size: SizeRange.to50, date: DateRange.week);
    final fresh = now.subtract(const Duration(days: 1));
    expect(f.accepts(book('cbz', size: 20000000, modified: fresh), now), isTrue);
    expect(f.accepts(book('pdf', size: 20000000, modified: fresh), now), isFalse);
    expect(f.accepts(book('cbz', size: 2000000, modified: fresh), now), isFalse);
    expect(f.accepts(book('cbz', size: 20000000, modified: DateTime(2020)), now), isFalse);
  });

  test('saved and read back; nothing filtered saves nothing; junk reads as no filter', () {
    const f = FolderFilter(formats: {'pdf', 'cbz'}, size: SizeRange.over200, date: DateRange.older);
    expect(FolderFilter.decode(f.encode()), f);
    expect(FolderFilter.none.encode(), isNull);
    expect(FolderFilter.decode(null), FolderFilter.none);
    expect(FolderFilter.decode('not json'), FolderFilter.none);
    expect(FolderFilter.decode('{"size": "huge", "formats": [1, "pdf"]}'), const FolderFilter(formats: {"pdf"}));
    // The length is saved only when set, so a filter without it reads, and
    // is written, as before it existed.
    const long = FolderFilter(pages: PageRange.over200);
    expect(long.encode(), contains('"pages":"over200"'));
    expect(FolderFilter.decode(long.encode()), long);
    expect(const FolderFilter(size: SizeRange.to50).encode(), isNot(contains('pages')));
    expect(FolderFilter.decode('{"size": "to50", "pages": "huge"}'), const FolderFilter(size: SizeRange.to50));
  });
}
