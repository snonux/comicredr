import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:comic_formats/comic_formats.dart' show naturalCompare;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:reader_input/reader_input.dart';

import '../action_menu.dart';
import '../data/settings_store.dart';
import '../grid_zoom.dart';
import '../hotkeys.dart';
import '../input/key_tokens.dart';
import '../reader/bookmark_list.dart';
import '../reader/guided.dart';
import '../reader/reader_notifier.dart';
import '../reader/recent_books.dart';
import '../undo_notice.dart';
import 'book_detail.dart';
import 'bulk_actions.dart';
import 'clear_reading.dart';
import 'cover_card.dart';
import 'default_folder.dart';
import 'edit_dialog.dart';
import 'folder_filter.dart';
import 'folder_filter_dialog.dart';
import 'folder_sort.dart';
import 'folder_sort_dialog.dart';
import 'library_items.dart';
import 'library_panes.dart';
import 'library_status.dart';
import 'library_store.dart';
import 'move_books.dart';
import 'providers.dart';
import 'random_unread.dart';
import 's3_actions.dart';
import 'settings_dialog.dart';
import 'shuffle.dart';

enum LibraryTab {
  reading('Reading', Icons.auto_stories),
  books('Books', Icons.menu_book),
  collections('Collections', Icons.label_outline, short: 'Groups'),
  history('History', Icons.history),
  folders('Folders', Icons.folder),
  bookmarks('Bookmarks', Icons.bookmarks, short: 'Marks');

  const LibraryTab(this.label, this.icon, {String? short}) : short = short ?? label;

  final String label;

  /// A letter local to the focused sidebar; Books and Bookmarks differ.
  String get letter => this == bookmarks ? 'm' : label[0].toLowerCase();

  /// The label under the phone's bottom tabs, where a long one wraps.
  final String short;
  final IconData icon;

  /// The intent that goes to this tab from anywhere: `g` and the tab's
  /// capital letter by default (gR gB gC gH gF gM), the same letters the
  /// focused sidebar underlines.
  ReaderIntent get intent => switch (this) {
    reading => ReaderIntent.goReading,
    books => ReaderIntent.goBooks,
    collections => ReaderIntent.goCollections,
    history => ReaderIntent.goHistory,
    folders => ReaderIntent.goFolders,
    bookmarks => ReaderIntent.goBookmarks,
  };

  /// The tab [intent] goes to; null for an intent that goes to no tab.
  static LibraryTab? of(ReaderIntent intent) => values.where((t) => t.intent == intent).firstOrNull;
}

/// The library (design plan sections 4 and 8): what you are reading, your
/// folders, every book and your collections, as cover grids with a search
/// field. Keys and touch drive it through the same intents as the
/// reader: `hjkl` and the arrows move between covers, Enter opens, `/`
/// searches, Tab focuses the sidebar, Esc backs out. The Folders tab walks the
/// folders on disk: Enter goes into a folder, Esc back up; the folder a
/// book is in names it (there are no series; see [LibraryBook.series]).
///
/// Layout follows the plan's breakpoints: bottom navigation under 600 dp, a
/// navigation rail from 600, and a detail pane beside the grid over 1000.
class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({
    super.key,
    required this.onAddRoot,
    required this.onOpenFile,
    required this.onOpenFolder,
    this.onContinue,
    this.onMenu,
    this.onTouchGuide,
    this.onRescan,
    this.onExportSidecars,
    this.onExportSettings,
    this.onImportSettings,
    this.keysFocus,
    this.pending = '',
    this.hidden = false,
  });

  /// A comic covers the library: it keeps what it showed last and does not
  /// build again until it shows. Each page turn and each page the detector
  /// finished rebuilt it (sorting thousands of comics) while nobody saw it.
  final bool hidden;

  /// Where keys go outside the search field, to hand focus back on Enter.
  final FocusNode? keysFocus;

  final VoidCallback onAddRoot;
  final VoidCallback onOpenFile;
  final VoidCallback onOpenFolder;

  /// Opens the comic read last where it was left (`C`).
  final VoidCallback? onContinue;

  /// Opens the menu (`F10`), for the header's ⋮.
  final VoidCallback? onMenu;

  /// Opens the touch tutorial (`gT`), for its button in Settings.
  final VoidCallback? onTouchGuide;

  /// Scans the library folders and watches them anew, after a folder came
  /// back into the library (the Undo of taking it out).
  final Future<void> Function()? onRescan;

  /// Writes every book's sidecar to a folder of the person's choosing.
  final VoidCallback? onExportSidecars;

  /// Everything but the comics to one file, and back from one.
  final VoidCallback? onExportSettings;
  final VoidCallback? onImportSettings;

  /// The half-typed key sequence, for the status line.
  final String pending;

  @override
  ConsumerState<LibraryScreen> createState() => LibraryScreenState();
}

class LibraryScreenState extends ConsumerState<LibraryScreen> implements CoverSizer {
  LibraryTab? _tab;
  int? _group; // The collection drilled into on the Collections tab.
  bool _favourites = false; // The Favourites collection open on the Collections tab.
  String? _groupSelected; // The collection to select again when backing out.
  String? _folder; // The folder walked into on the Folders tab, null at the top.
  String? _folderRoot; // The library folder it is under.
  bool _rootListed = false; // _folderRoot has been seen among the roots.
  // Backspace or Esc went up out of the only library folder to the list of
  // library folders; until the tab is chosen again it stays there.
  bool _upToRoots = false;
  bool _autoFirst = false; // Keep the first item selected until a key or tap.
  String _query = '';
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _sidebarFocus = FocusNode(debugLabel: 'Library sidebar');
  bool _hasSidebar = false;
  Keymap? _sidebarKeymap;
  KeySequenceResolver? _sidebarResolver;
  Timer? _sidebarTimer;
  final _scroll = ScrollController();
  String? _selected;
  Set<String> _selectedBooks = const {}; // The keys of the books it stands for.
  bool _detail = false; // The narrow layout's full-screen detail page.

  /// Books marked for an action on several (Shift+arrows, `V`, Ctrl+A,
  /// Ctrl/Shift+click, Select), by content key.
  final _marked = <String>{};

  /// Where the run of Shift+arrows or Shift+clicks started (an item id),
  /// and the marks there were before it: the run marks every comic from
  /// here to the selection, on top of those.
  String? _anchor;
  Set<String> _beforeRun = const {};

  /// Taps mark rather than open: the Select button on a phone.
  bool _selecting = false;

  // Grid geometry from the last layout, for keyboard movement.
  int _cols = 2;
  double _rowExtent = 300;
  double _viewport = 600;
  List<LibraryItem> _items = const [];

  /// Shuffle on the tabs of covers (`S`): random pages instead of covers,
  /// picked by [_seed].
  bool _shuffle = false;
  int _seed = 0;
  final _random = math.Random();

  /// The Folders tab's filter by type, size, date and completed (`F`), kept
  /// across restarts.
  FolderFilter _filter = FolderFilter.none;

  /// Each sortable tab's order (`gS`, `go`, `gO`), kept across restarts;
  /// a tab not in it is in its usual order ([usualSort]).
  final Map<LibraryTab, FolderSort> _sorts = {};

  /// The tabs that can be sorted (task 534), each with the setting its
  /// order is kept in: every tab that lists comics. History is left out:
  /// it is a log of sittings, in the order they were.
  static const sortSettings = {
    LibraryTab.reading: SettingsStore.readingSort,
    LibraryTab.books: SettingsStore.booksSort,
    LibraryTab.collections: SettingsStore.collectionsSort,
    LibraryTab.folders: SettingsStore.folderSort,
    LibraryTab.bookmarks: SettingsStore.bookmarksSort,
  };

  /// [t]'s order before anything was picked: what the tab showed before
  /// it could be sorted. Last read for the Reading tab, name for the rest.
  static FolderSort usualSort(LibraryTab t) =>
      t == LibraryTab.reading ? const FolderSort(order: SortOrder.read) : FolderSort.usual;

  /// The order of [t]: picked, or its usual one.
  FolderSort _sortOf(LibraryTab t) => _sorts[t] ?? usualSort(t);

  /// The current tab's order.
  FolderSort get _sort => _sortOf(tab);

  /// Whether the current tab can be sorted.
  bool get _sortable => sortSettings.containsKey(tab);

  /// How wide a cover aims to be, in logical pixels: the cover grids' zoom
  /// (`+` `-`, Ctrl and the wheel, a pinch), one size for every tab of
  /// covers, kept across restarts. Null for the default.
  double? _coverTarget;

  /// The default cover width, and the steps and limits of the zoom
  /// ([GridZoom.covers]: 72 to 480 px).
  /// The cover files are 512 pixels wide, so a cover sized by hand
  /// ([coverDecodeWidth]) is sharp up to 512 device pixels: all the way
  /// on a screen of one pixel a point, to 256 px on a 2x one and about
  /// 170 px on a 3x phone. Bigger than that it is the same picture scaled
  /// up, and soft. (Covers of the usual size are decoded 400 pixels wide
  /// on every screen, [usualCoverDecodeWidth].) The
  /// limit is not lowered on such screens for it: big covers are asked
  /// for to see them big, soft or not, and sharper files would mean
  /// making every cover in the library and on S3 again (the guide says
  /// where they turn soft).
  static const _defaultCover = 160.0;
  static const _coverGap = GridZoom.coversGap;
  static const _coverPad = 12.0;
  static const _coverZoom = GridZoom.covers;

  /// The cover grid's width inside its padding at the last layout.
  double _inner = 0;

  /// Ctrl and the wheel and the pinch; it knows when a touch was a pinch.
  final _zoomArea = GlobalKey<GridZoomAreaState>();

  @override
  void initState() {
    super.initState();
    unawaited(_loadCoverSize());
    unawaited(
      ref
          .read(settingsStoreProvider)
          .loadBool(SettingsStore.shuffle)
          .then((on) {
            if (on == true && mounted) setState(() => _shuffle = true);
          })
          .catchError((Object e) => debugPrint('Could not read the shuffle setting: $e')),
    );
    unawaited(
      ref
          .read(settingsStoreProvider)
          .loadString(SettingsStore.folderFilter)
          .then((text) {
            if (mounted) setState(() => _filter = FolderFilter.decode(text));
          })
          .catchError((Object e) => debugPrint('Could not read the folder filter: $e')),
    );
    unawaited(_loadSort());
    _reshuffle();
  }

  /// Takes up the saved cover size; unset, or anything that is no width
  /// ([SettingsStore.parseSize]: a settings file edited by hand), is the
  /// default. So is the default width itself, [_defaultCover], which only
  /// a file written by hand or by another program holds (the app saves
  /// the usual size as no setting): it means the usual size, with its
  /// pictures and its two covers a row at least, not a size set by hand
  /// that happens to be as wide. The setting is left as it was read.
  Future<void> _loadCoverSize() async {
    try {
      final kept = SettingsStore.parseSize(await ref.read(settingsStoreProvider).loadString(SettingsStore.coverSize));
      final target = kept == _defaultCover ? null : kept;
      if (mounted && target != _coverTarget) setState(() => _coverTarget = target);
    } catch (e) {
      debugPrint('Could not read the cover size: $e');
    }
  }

  /// The grid of covers is on screen: a tab of covers with something on
  /// it, and no details page over it (a phone-wide window). Only then is
  /// there anything to size, and a width to work the columns out from.
  bool get _coversShown => _zoomArea.currentState != null && _inner > 0;

  /// The covers a row for the size asked for, in a grid [inner] wide:
  /// the usual ones, or zoomed, what the size asked for gives.
  int _columnsIn(double inner) => switch (_coverTarget) {
    null => usualCoverColumns(inner),
    final target => _coverZoom.columns(inner, target),
  };

  /// The covers a row at the usual size in a grid [inner] wide: as many
  /// 160 px covers as fit, and never one a row, however narrow the window.
  /// Exactly what it was before covers could be sized, at every width
  /// ([GridZoom.fitting], without the allowance a kept size needs).
  @visibleForTesting
  static int usualCoverColumns(double inner) => math.max(2, _coverZoom.fitting(inner, _defaultCover));

  /// What Settings' Cover size line shows (covers a row, bigger and smaller
  /// possible, sized by hand), as of the last frame: the line listens to
  /// it, so it follows a window made wider, the first comics of a scan and
  /// a `+` from elsewhere while Settings is open.
  final _sizerState = ValueNotifier<(int?, bool, bool, bool)>((null, false, false, false));
  bool _sizerDue = false;

  /// After this frame, tells whoever listens what the cover size line
  /// should say now. Called from every build and layout, where it can
  /// change; told after the frame, since a listener rebuilds and nothing
  /// may be marked for that while the frame is built.
  void _tellSizer() {
    if (_sizerDue) return;
    _sizerDue = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _sizerDue = false;
      if (mounted) _sizerState.value = (coversPerRow, canGrowCovers, canShrinkCovers, coversZoomed);
    });
  }

  @override
  void addListener(VoidCallback listener) => _sizerState.addListener(listener);
  @override
  void removeListener(VoidCallback listener) => _sizerState.removeListener(listener);

  // CoverSizer, for Settings' Cover size buttons: the same steps as the
  // keys, with the same limits. Worked out from the size asked for and not
  // from [_cols], which only follows at the next layout.
  @override
  int? get coversPerRow => _coversShown ? _columnsIn(_inner) : null;
  @override
  bool get canGrowCovers => _coversShown && _columnsIn(_inner) > _coverZoom.fewest(_inner);
  @override
  bool get canShrinkCovers => _coversShown && _columnsIn(_inner) < _coverZoom.most(_inner);
  @override
  bool get coversZoomed => _coverTarget != null;

  /// Bigger covers (fewer columns) for [by] > 0, smaller for [by] < 0.
  @override
  void zoomCovers(int by) {
    if (_coversShown) _setCoverColumns(_columnsIn(_inner) - by);
  }

  /// The usual cover size again (`=`).
  @override
  void resetCovers() => _setCoverColumns(0, reset: true);

  /// Shows [columns] covers a row, within what the width allows; [reset]
  /// goes back to the default size. What is kept is the cover width that
  /// gives, so a wider window later fits more covers of that size. The
  /// columns the usual size gives at this width are the usual size, as
  /// `=` leaves it (no size kept, the setting unset): `+` and then `-`
  /// changes nothing, not the pictures' decoded width and not what the
  /// Usual size button offers either. At the
  /// smallest or biggest already, nothing changes and nothing is saved;
  /// nor while the covers are not on screen (a list tab, an empty one, a
  /// phone's details page), where a key would change a size nobody sees.
  void _setCoverColumns(int columns, {bool reset = false}) {
    if (!_coversShown) return;
    final next = _coverZoom.clamp(_inner, columns);
    if (reset ? _coverTarget == null : next == _columnsIn(_inner)) return;
    final usual = reset || next == usualCoverColumns(_inner);
    final target = usual ? null : _coverZoom.tileWidth(_inner, next);
    final keep = _keptInView();
    setState(() => _coverTarget = target);
    unawaited(
      ref
          .read(settingsStoreProvider)
          .saveString(SettingsStore.coverSize, target == null ? null : SettingsStore.sizeText(target))
          .catchError((Object e) => debugPrint('Could not save the cover size: $e')),
    );
    // The rows moved: back to the cover that was looked at.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _showAgain(keep);
    });
  }

  /// The cover a zoom must leave in view: the selected one when it shows,
  /// else the first of the row along the top.
  int _keptInView() {
    if (!_scroll.hasClients) return 0;
    final at = _scroll.position.pixels;
    final first = (at ~/ _rowExtent) * _cols;
    final i = _items.indexWhere((it) => it.id == _selected);
    final shown = i >= first && (i ~/ _cols) * _rowExtent < at + _scroll.position.viewportDimension;
    return shown ? i : first;
  }

  /// After a zoom: the row of cover [i] in view again, along the top when
  /// it is not the selected one (whose row only has to show).
  void _showAgain(int i) {
    if (!_scroll.hasClients || _items.isEmpty) return;
    final selected = _items.indexWhere((it) => it.id == _selected);
    if (i == selected) return _reveal();
    final top = (i.clamp(0, _items.length - 1) ~/ _cols) * _rowExtent;
    _scroll.jumpTo(top.clamp(0.0, _scroll.position.maxScrollExtent));
  }

  bool get shuffle => _shuffle;

  FolderFilter get filter => _filter;

  /// Filters every tab that lists comics, remembered for the next start.
  void setFilter(FolderFilter f) {
    if (f == _filter) return;
    setState(() {
      _filter = f;
      _selected = null;
    });
    unawaited(
      ref
          .read(settingsStoreProvider)
          .saveString(SettingsStore.folderFilter, f.encode())
          .catchError((Object e) => debugPrint('Could not save the folder filter: $e')),
    );
  }

  /// The current tab's order.
  FolderSort get sort => _sort;

  /// Takes up the saved order of every sortable tab.
  Future<void> _loadSort() async {
    final store = ref.read(settingsStoreProvider);
    for (final MapEntry(key: t, value: setting) in sortSettings.entries) {
      try {
        final sort = FolderSort.decode(await store.loadString(setting), usual: usualSort(t));
        if (mounted) setState(() => _sorts[t] = sort);
      } catch (e) {
        debugPrint('Could not read the ${t.label} tab\'s sort: $e');
      }
    }
  }

  /// Sorts the current tab, remembered for the next start (nothing kept
  /// for its usual order). The selection stays on its cover, scrolled to
  /// wherever that goes; [say] tells the new order in a notice, for the
  /// keys that change it without a window.
  void setSort(FolderSort s, {bool say = false}) {
    final t = tab, setting = sortSettings[t];
    if (setting == null) return;
    if (say) showNotice(ScaffoldMessenger.of(context), 'Sorted by ${s.label.toLowerCase()}');
    if (s == _sortOf(t)) return;
    setState(() => _sorts[t] = s);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _reveal();
    });
    unawaited(
      ref
          .read(settingsStoreProvider)
          .saveString(setting, s.encode(usual: usualSort(t)))
          .catchError((Object e) => debugPrint('Could not save the ${t.label} tab\'s sort: $e')),
    );
  }

  /// The sort window, for the current tab.
  Future<void> _openSort() async {
    await showFolderSort(context, tab: tab.label, note: _sortNote, sort: _sort, onChanged: setSort);
    widget.keysFocus?.requestFocus();
  }

  /// What the sort window says about the current tab under the orders.
  String get _sortNote {
    const last = 'A comic without the value (never read, no year) goes last.';
    return switch (tab) {
      LibraryTab.folders => 'Sub-folders come first, in the same order. $last',
      LibraryTab.reading => 'Completed comics come after the others, each in this order. $last',
      LibraryTab.collections =>
        'Collections go by their first comic in this order, and the comics in one in it too: '
            'Read goes on with the first not completed. $last',
      LibraryTab.bookmarks => 'Bookmarks go comic by comic in this order, each comic\'s in page order. $last',
      _ => last,
    };
  }

  /// The filter's dialog, offering the formats the library has.
  Future<void> _openFilter() async {
    final books = ref.read(booksProvider).value ?? const <LibraryBook>[];
    await showFolderFilter(
      context,
      filter: _filter,
      formats: {for (final b in books) b.format}.toList(),
      onChanged: setFilter,
    );
    widget.keysFocus?.requestFocus();
  }

  /// `g,`, the header's cog or the empty library's button. One at a time:
  /// the key still reaches the library while the dialog is on its way.
  Future<void> _showSettings() async {
    if (_settingsOpen) return;
    _settingsOpen = true;
    try {
      await showSettings(
        context,
        covers: this,
        onExportSidecars: widget.onExportSidecars,
        onExportSettings: widget.onExportSettings,
        onImportSettings: widget.onImportSettings,
        onTouchGuide: widget.onTouchGuide,
      );
    } finally {
      _settingsOpen = false;
    }
  }

  bool _settingsOpen = false;

  /// Takes up the saved cover size, filter, sort and shuffle setting
  /// again, after an import changed them.
  Future<void> reloadSettings() async {
    await _loadCoverSize();
    await _loadSort();
    try {
      final filter = FolderFilter.decode(await ref.read(settingsStoreProvider).loadString(SettingsStore.folderFilter));
      if (mounted) setState(() => _filter = filter);
    } catch (e) {
      debugPrint('Could not read the folder filter: $e');
    }
    try {
      final on = await ref.read(settingsStoreProvider).loadBool(SettingsStore.shuffle) ?? false;
      if (on == _shuffle || !mounted) return;
      if (on) _reshuffle();
      setState(() => _shuffle = on);
    } catch (e) {
      debugPrint('Could not read the shuffle setting: $e');
    }
  }

  /// Turns shuffle on or off, remembered for the next start. On picks new
  /// pages.
  void setShuffle(bool on) {
    if (on) _reshuffle();
    setState(() => _shuffle = on);
    unawaited(
      ref
          .read(settingsStoreProvider)
          .saveBool(SettingsStore.shuffle, on)
          .catchError((Object e) => debugPrint('Could not save the shuffle setting: $e')),
    );
  }

  /// New random pages for every tile.
  void _reshuffle() => _seed = _random.nextInt(1 << 32);

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    _sidebarTimer?.cancel();
    _sidebarFocus.dispose();
    _scroll.dispose();
    _sizerState.dispose();
    super.dispose();
  }

  LibraryTab get tab => _tab ?? LibraryTab.folders;

  /// The library folder the Folders tab starts in when it is the only one
  /// (`~/Comics` for most): the list of library folders above it would be
  /// that one tile. Backspace from it still goes up to that list, where the
  /// folder's details (take it out of the library) are. Null with none or
  /// several.
  String? _onlyRoot(List<RootInfo>? roots) => roots?.length == 1 ? roots!.single.path : null;

  void _setTab(LibraryTab t) => setState(() {
    // The Folders tab keeps its place; choosing it again goes to the top,
    // which with a single library folder is inside it (build enters it).
    if (t == LibraryTab.folders && tab == LibraryTab.folders) _folder = _folderRoot = null;
    _upToRoots = false;
    _tab = t;
    _autoFirst = false;
    _group = null;
    _favourites = false;
    _selected = null;
    _detail = false;
    if (_scroll.hasClients) _scroll.jumpTo(0);
  });

  /// The same configured intents cycle phone tabs and move between the
  /// sidebar and content when there is a sidebar.
  void _cycleNavigation(int by) {
    if (!_hasSidebar) {
      _setTab(LibraryTab.values[(tab.index + by) % LibraryTab.values.length]);
    } else if (_sidebarFocus.hasPrimaryFocus) {
      _leaveSidebar();
    } else {
      _sidebarFocus.requestFocus();
    }
  }

  void _leaveSidebar() {
    _sidebarTimer?.cancel();
    _sidebarResolver?.reset();
    if (widget.keysFocus case final keys?) {
      keys.requestFocus();
    } else {
      _sidebarFocus.unfocus();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final map = KeyHints.of(context);
    if (identical(map, _sidebarKeymap)) return;
    _sidebarTimer?.cancel();
    _sidebarKeymap = map;
    _sidebarResolver = KeySequenceResolver(
      Keymap([
        for (final b in map.bindings)
          if (b.intent == ReaderIntent.cycleModeForward || b.intent == ReaderIntent.cycleModeBack) b,
      ]),
    );
  }

  /// Ambiguous digit bindings (11 versus 111) finish after the same
  /// deadline as ReaderKeyboard. A pending command never travels on blur.
  void _armSidebarTimer(DateTime now) {
    _sidebarTimer?.cancel();
    final resolver = _sidebarResolver!;
    final at = resolver.deadline;
    if (at == null) return;
    _sidebarTimer = Timer(at.difference(now), () {
      if (!mounted || !_sidebarFocus.hasPrimaryFocus || !identical(resolver, _sidebarResolver)) return;
      final command = resolver.expire(at);
      _armSidebarTimer(at);
      if (command != null) handle(command);
    });
  }

  KeyEventResult _sidebarKey(FocusNode node, KeyEvent event) {
    if (!node.hasPrimaryFocus || event is KeyUpEvent) return KeyEventResult.ignored;
    final hardware = HardwareKeyboard.instance;
    final resolver = _sidebarResolver!;
    final token = keyToken(event, ctrl: hardware.isControlPressed, shift: hardware.isShiftPressed);
    if (!hardware.isAltPressed &&
        !hardware.isMetaPressed &&
        token != null &&
        (resolver.isPending || resolver.keymap.bindings.any((b) => b.keys.first == token))) {
      final now = clock.now();
      final command = resolver.feed(token, now);
      _armSidebarTimer(now);
      if (command != null) {
        handle(command);
        return KeyEventResult.handled;
      }
      if (resolver.isPending) return KeyEventResult.handled;
    }
    if (hardware.isControlPressed || hardware.isAltPressed || hardware.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.arrowRight) {
      _leaveSidebar();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown || key == LogicalKeyboardKey.keyJ) {
      _setTab(LibraryTab.values[(tab.index + 1) % LibraryTab.values.length]);
    } else if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.keyK) {
      _setTab(LibraryTab.values[(tab.index - 1) % LibraryTab.values.length]);
    } else if (key == LogicalKeyboardKey.home) {
      _setTab(LibraryTab.values.first);
    } else if (key == LogicalKeyboardKey.end) {
      _setTab(LibraryTab.values.last);
    } else {
      final letter = (event.character ?? key.keyLabel).toLowerCase();
      final destination = LibraryTab.values.where((t) => t.letter == letter).firstOrNull;
      if (destination != null) {
        _setTab(destination);
      } else {
        // No global prefix can start in the sidebar. Non-character keys
        // such as F11 still reach ReaderKeyboard.
        return key.keyLabel.characters.length == 1 ? KeyEventResult.handled : KeyEventResult.ignored;
      }
    }
    return KeyEventResult.handled;
  }

  Widget _sidebarLabel(LibraryTab tab) {
    if (!_sidebarFocus.hasPrimaryFocus) return Text(tab.label);
    final at = tab.label.toLowerCase().indexOf(tab.letter);
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(text: tab.label.substring(0, at)),
          TextSpan(
            text: tab.label.substring(at, at + 1),
            style: const TextStyle(decoration: TextDecoration.underline),
          ),
          TextSpan(text: tab.label.substring(at + 1)),
        ],
      ),
    );
  }

  /// The library's menu (`F10`, the header's ⋮): what the header has no
  /// room for on a phone, and the actions only keys reached before, so
  /// every one of them has a way by touch.
  List<MenuGroup> menuGroups() {
    final recent = ref.read(recentBooksProvider).firstOrNull;
    final s3 = ref.read(s3StatusProvider).value?.on ?? false;
    return [
      MenuGroup('Library', [
        if (recent != null && widget.onContinue != null)
          MenuEntry(ReaderIntent.continueReading, 'Continue ${recent.title}', Icons.play_circle_outline),
        const MenuEntry(ReaderIntent.openFile, 'Open a comic without adding it', Icons.file_open_outlined),
        const MenuEntry(ReaderIntent.openFolder, 'Open a folder of pages as a comic', Icons.folder_open_outlined),
        const MenuEntry(ReaderIntent.addRoot, 'Add a folder to the library', Icons.create_new_folder_outlined),
        const MenuEntry(ReaderIntent.rescan, 'Rescan the library folders', Icons.refresh),
        const MenuEntry(ReaderIntent.showScanFailures, 'Comics the last scan could not read', Icons.report_outlined),
        const MenuEntry(ReaderIntent.showFavourites, 'Favourites', Icons.star_outline),
        const MenuEntry(ReaderIntent.openRandomUnread, 'A random unread comic', Icons.casino_outlined),
        const MenuEntry(ReaderIntent.clearReading, 'Clear the Reading list…', Icons.playlist_remove),
        if (s3 && _marked.isNotEmpty) ...const [
          MenuEntry(ReaderIntent.uploadToS3, 'Upload the marked comics to S3', Icons.cloud_upload_outlined),
          MenuEntry(ReaderIntent.downloadFromS3, 'Download the marked comics from S3', Icons.cloud_download_outlined),
        ],
      ]),
      if (_marked.isNotEmpty || _selectedItem is BookItem)
        const MenuGroup('Selected comics', [
          MenuEntry(ReaderIntent.toggleStarted, 'Reading started: mark or take the mark off', Icons.auto_stories),
        ]),
      MenuGroup('Filter', [
        const MenuEntry(ReaderIntent.filterFolders, 'Filter…', Icons.filter_list),
        MenuEntry(
          ReaderIntent.filterCompleted,
          'Completed or not: next choice (now ${_filter.completed.label.toLowerCase()})',
          Icons.task_alt,
        ),
      ]),
      if (_sortable)
        MenuGroup('${tab.label} tab', [
          const MenuEntry(ReaderIntent.sortFolders, 'Sort…', Icons.sort),
          MenuEntry(ReaderIntent.nextSortOrder, 'Sort by the next order (now ${_sort.order.label})', Icons.swap_vert),
          MenuEntry(ReaderIntent.reverseSort, 'Reverse the order', Icons.import_export, on: _sort.reversed),
        ]),
      if (_coverTab)
        MenuGroup('Covers', [
          MenuEntry(ReaderIntent.toggleShuffle, 'Shuffle: a random page of each comic', Icons.shuffle, on: _shuffle),
          if (_shuffle) const MenuEntry(ReaderIntent.reshuffle, 'Other random pages', Icons.casino_outlined),
          const MenuEntry(ReaderIntent.zoomIn, 'Bigger covers', Icons.zoom_in),
          const MenuEntry(ReaderIntent.zoomOut, 'Smaller covers', Icons.zoom_out),
          const MenuEntry(ReaderIntent.zoomReset, 'Covers at the usual size', Icons.crop_square),
          if (_items.any((it) => it is BookItem))
            const MenuEntry(ReaderIntent.markAll, 'Mark every comic shown', Icons.done_all),
        ]),
      MenuGroup('App', appEntries(fullscreen: ref.read(readerProvider).fullscreen)),
    ];
  }

  /// Handles a library intent; false for one that means nothing here.
  bool handle(ReaderCommand c) {
    _autoFirst = false;
    final n = _items.length;
    int? index() {
      final i = _items.indexWhere((it) => it.id == _selected);
      return i < 0 ? null : i;
    }

    void move(int by) {
      if (n == 0) return;
      final i = index();
      _select(i == null ? 0 : (i + by).clamp(0, n - 1).toInt());
    }

    // Shift+arrows: the selection moves and every comic between where the
    // run started and it is marked.
    void extend(int Function(int from) to) {
      if (n == 0) return;
      final from = index();
      final i = from == null ? 0 : to(from).clamp(0, n - 1).toInt();
      _startRun(from ?? 0);
      _markRun(i);
      _select(i);
    }

    final marking = _markingIntents.contains(c.intent);
    if (!marking) _anchor = null;
    // With comics marked, these act on all of them.
    final marked = _markedBooks();

    if (_buttonKeys(c, marked)) return true;
    switch (c.intent) {
      case ReaderIntent.nextStep:
        move(c.times);
      case ReaderIntent.prevStep:
        move(-c.times);
      case ReaderIntent.panDown:
        move(_cols * c.times);
      case ReaderIntent.panUp:
        move(-_cols * c.times);
      case ReaderIntent.nextPage:
        move(_cols * math.max<int>(1, _viewport ~/ _rowExtent) * c.times);
      case ReaderIntent.prevPage:
        move(-_cols * math.max<int>(1, _viewport ~/ _rowExtent) * c.times);
      case ReaderIntent.firstPage:
        if (n > 0) _select(0);
      case ReaderIntent.lastPage:
        if (n > 0) _select(c.count != null ? (c.count! - 1).clamp(0, n - 1).toInt() : n - 1);
      case ReaderIntent.activate:
        final i = index();
        if (i != null) _activate(_items[i]);
      case ReaderIntent.cycleModeForward:
        _cycleNavigation(1);
      case ReaderIntent.cycleModeBack:
        _cycleNavigation(-1);
      case ReaderIntent.search:
        _searchFocus.requestFocus();
        // Typing replaces the last search; arrows keep it. After the field
        // has taken focus, which places the cursor itself.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _search.selection = TextSelection(baseOffset: 0, extentOffset: _search.text.length);
        });
      case ReaderIntent.bookmarkList:
        _setTab(LibraryTab.bookmarks);
      case ReaderIntent.showFavourites:
        showFavourites();
      case ReaderIntent.goReading ||
          ReaderIntent.goBooks ||
          ReaderIntent.goCollections ||
          ReaderIntent.goHistory ||
          ReaderIntent.goFolders ||
          ReaderIntent.goBookmarks:
        // From the sidebar too, which then hands the keys back to the content.
        if (_sidebarFocus.hasPrimaryFocus) _leaveSidebar();
        _setTab(LibraryTab.of(c.intent)!);
      case ReaderIntent.markLeft:
        extend((i) => i - c.times);
      case ReaderIntent.markRight:
        extend((i) => i + c.times);
      case ReaderIntent.markUp:
        extend((i) => i - _cols * c.times);
      case ReaderIntent.markDown:
        extend((i) => i + _cols * c.times);
      case ReaderIntent.markToFirst:
        extend((_) => 0);
      case ReaderIntent.markToLast:
        extend((_) => n - 1);
      case ReaderIntent.markAll:
        _markAll();
      case ReaderIntent.toggleFavourite when marked.isNotEmpty:
        unawaited(_bulk(() => toggleFavourites(context, ref, marked)));
      case ReaderIntent.toggleFavourite:
      // And x in the Favourites, with nothing marked, is * on the selected comic: out, with an Undo.
      case ReaderIntent.remove when _favourites && marked.isEmpty:
        if (_selectedItem case BookItem(:final book)) {
          unawaited(_toggleFavourite(book));
        }
      case ReaderIntent.remove:
        if (_selectedItem case BookmarkItem(:final bookmark, :final book)) {
          final i = index()!;
          unawaited(_bookmarkChanged(book, () => ref.read(libraryStoreProvider).deleteBookmark(bookmark.id)));
          // The next one down takes the selection, as in the reader's list.
          final next = i + 1 < n ? _items[i + 1] : (i > 0 ? _items[i - 1] : null);
          setState(() => _selected = next?.id);
        }
      case ReaderIntent.back:
        return back();
      case ReaderIntent.up:
        _folderUp();
      // The page's zoom keys size the covers here, as in the page grid.
      case ReaderIntent.zoomIn when _coverTab:
        zoomCovers(c.times);
      case ReaderIntent.zoomOut when _coverTab:
        zoomCovers(-c.times);
      case ReaderIntent.zoomReset when _coverTab:
        resetCovers();
      case ReaderIntent.toggleShuffle when _coverTab:
        setShuffle(!_shuffle);
      case ReaderIntent.reshuffle when _coverTab && _shuffle:
        setState(_reshuffle);
      case ReaderIntent.resetBook when marked.isNotEmpty:
        unawaited(_bulk(() => resetBooks(context, ref, marked)));
      case ReaderIntent.deleteBook when marked.isNotEmpty:
        unawaited(_bulk(() => _deleteMarked(marked)));
      case ReaderIntent.filterFolders:
        unawaited(_openFilter());
      case ReaderIntent.filterCompleted:
        // Y: the completed part cycles, every comic → not completed →
        // completed only, and the notice says where it is.
        final next = _filter.completed.cycled;
        setFilter(_filter.copyWith(completed: next));
        showNotice(
          ScaffoldMessenger.of(context),
          next == CompletedFilter.any ? 'Filter: every comic' : 'Filter: ${next.label.toLowerCase()}',
        );
      case ReaderIntent.sortFolders when _sortable:
        unawaited(_openSort());
      case ReaderIntent.nextSortOrder when _sortable:
        setSort(_sort.next(), say: true);
      case ReaderIntent.reverseSort when _sortable:
        setSort(_sort.flipped(), say: true);
      case ReaderIntent.clearReading:
        unawaited(clearReadingList(context, ref).whenComplete(() => widget.keysFocus?.requestFocus()));
      case ReaderIntent.resetBook:
        if (_selectedItem case BookItem(:final book) when !book.remoteOnly) {
          unawaited(resetBook(context, ref, book).whenComplete(() => widget.keysFocus?.requestFocus()));
        }
      case ReaderIntent.deleteBook:
        if (_selectedItem case BookItem(:final book) when book.remoteOnly) {
          // Nothing here to delete: taking it off S3 is what is left.
          unawaited(_s3Action(() => removeBooksFromS3(context, ref, [book])));
        } else if (_selectedItem case BookItem(:final book)) {
          unawaited(
            deleteLibraryBook(
              context,
              ref,
              book,
              beforeDelete: () => selectNeighbourOf(book.key),
            ).whenComplete(() => widget.keysFocus?.requestFocus()),
          );
        }
      case ReaderIntent.markBook:
        if (_selectedItem case BookItem(:final book)) {
          _toggleMark(book);
          move(1);
        }
      case ReaderIntent.moveBooks:
        final books = _markedOrSelected(marked);
        if (books.isNotEmpty) unawaited(_bulk(() => _moveBooks(books)));
      case ReaderIntent.addToCollection:
        final books = _markedOrSelected(marked);
        if (books.isNotEmpty) unawaited(_bulk(() => addBooksToCollection(context, ref, books)));
      case ReaderIntent.uploadToS3:
        final books = _actOn();
        if (books.isNotEmpty) unawaited(_s3Action(() => uploadBooks(context, ref, books)));
      case ReaderIntent.removeFromS3:
        final books = _actOn();
        if (books.isNotEmpty) unawaited(_s3Action(() => removeBooksFromS3(context, ref, books)));
      case ReaderIntent.showDetails:
        if (_selectedItem case BookItem(:final book) when !book.remoteOnly) {
          unawaited(showBookDetails(context, ref, book).whenComplete(() => widget.keysFocus?.requestFocus()));
        }
      case ReaderIntent.editBook:
        final done = widget.keysFocus?.requestFocus;
        switch (_selectedItem) {
          case BookItem(:final book) when !book.remoteOnly:
            unawaited(editBook(context, ref, book).whenComplete(() => done?.call()));
          case BookmarkItem(:final bookmark, :final book):
            unawaited(_editNote(book, bookmark).whenComplete(() => done?.call()));
          default:
        }
      default:
        return false;
    }
    return true;
  }

  /// The keys task 263 gave to buttons that had none, `y` (completed) and
  /// `x` in an open collection: true when [c] was one of them. (`u`, the
  /// notice's Undo, is HomeScreen's: it works over an open comic too.)
  bool _buttonKeys(ReaderCommand c, List<LibraryBook> marked) {
    switch (c.intent) {
      case ReaderIntent.remove when _openCollection != null && (marked.isNotEmpty || !_favourites):
        // With comics marked, all of them, like the other keys of the
        // marks; else the selected one.
        final collection = _openCollection!;
        if (marked.isNotEmpty) {
          unawaited(_bulk(() => takeOutOfCollection(context, ref, marked, collection)));
        } else if (_selectedItem case BookItem(:final book)) {
          unawaited(_takeOutOfCollection(book, collection));
        }
      case ReaderIntent.toggleCompleted:
        // The marked comics, else the selected one (also one only on S3,
        // which is told why nothing is marked); the marks go after.
        final books = marked.isNotEmpty ? marked : [if (_selectedItem case BookItem(:final book)) book];
        if (books.isNotEmpty) unawaited(_bulk(() => toggleCompleted(context, ref, books)));
      case ReaderIntent.toggleStarted:
        final books = marked.isNotEmpty ? marked : [if (_selectedItem case BookItem(:final book)) book];
        if (books.isNotEmpty) unawaited(_bulk(() => toggleStarted(context, ref, books)));
      case ReaderIntent.downloadFromS3:
        final books = _actOn().where((b) => b.remoteOnly).toList();
        if (books.isNotEmpty) unawaited(_s3Action(() => downloadBooks(context, ref, books)));
      case ReaderIntent.removeRoot:
        if (_selectedItem case FolderItem(:final folder)) {
          if (folder.root case final root?) unawaited(_removeRoot(root.id, root.path));
        }
      case ReaderIntent.showScanFailures:
        _showFailures(context);
      case ReaderIntent.showSettings:
        unawaited(_showSettings());
      default:
        return false;
    }
    return true;
  }

  /// The collection whose comics are shown (the Favourites are one), null
  /// on any other screen.
  String? get _openCollection {
    if (tab != LibraryTab.collections) return null;
    if (_favourites) return favouritesCollection;
    if (_group == null) return null;
    final books = ref.read(booksProvider).value ?? const <LibraryBook>[];
    return _groups(books).where((g) => g.id == _group).firstOrNull?.name;
  }

  /// Esc: closes the detail page, then clears the search, then leaves the
  /// open collection or goes up a folder. False when there is nothing left
  /// to back out of.
  bool back() {
    if (_marked.isNotEmpty || _selecting) {
      _clearMarks();
    } else if (_detail) {
      setState(() => _detail = false);
    } else if (_query.isNotEmpty) {
      _search.clear();
      setState(() => _query = '');
    } else if (_group != null || _favourites) {
      setState(() {
        _group = null;
        _favourites = false;
        _selected = _groupSelected;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
    } else if (!_folderUp()) {
      return false;
    }
    return true;
  }

  /// `gA`, or the button in a library folder's details: out of the
  /// library, its files left alone, and said in a notice, since by key
  /// nothing else shows that it happened but a cover gone. The notice
  /// offers it back (Undo, `u`): two keys take a whole folder of comics
  /// off the shelves, and nothing asks first. Putting it back adds the
  /// folder again and scans it, which finds what was there; positions,
  /// bookmarks and collections were never gone, they go by the comics'
  /// content.
  Future<void> _removeRoot(int id, String path) async {
    final messenger = ScaffoldMessenger.of(context);
    final undoLabel = KeyHints.tip(context, 'Undo', ReaderIntent.undo);
    final store = ref.read(libraryStoreProvider), settings = ref.read(settingsStoreProvider);
    final scanner = ref.read(scannerProvider);
    final rescan = widget.onRescan;
    final undoNotice = ref.read(undoNoticeProvider);
    final bool remembered;
    try {
      remembered = await removeLibraryFolder(store, settings, id, path);
    } catch (e) {
      debugPrint('Could not take $path out of the library: $e');
      showNotice(messenger, 'Could not take ${p.basename(path)} out of the library', mustRead: true);
      return;
    }
    undoNotice.show(
      messenger,
      '${p.basename(path)} taken out of the library; its comics stay on disk',
      label: undoLabel,
      // Said in a notice when it throws (the folder gone from the
      // disk meanwhile, the index refusing).
      failed: 'Could not put ${p.basename(path)} back in the library',
      undo: () async {
        await restoreLibraryFolder(store, settings, path, forget: remembered);
        // HomeScreen's rescan also watches the folder again.
        await (rescan?.call() ?? scanner.scan());
      },
    );
  }

  /// Backspace, and Esc once nothing else is open: up to the folder above
  /// on the Folders tab. False at the top or on another tab.
  bool _folderUp() {
    if (tab != LibraryTab.folders || _folder == null) return false;
    _detail = false;
    if (_folder == _folderRoot) {
      final from = _folder!;
      _openFolder(null, up: true);
      setState(() => _selected = 'f:$from');
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
    } else {
      _upTo(p.dirname(_folder!));
    }
    return true;
  }

  /// `ga`: a random unread comic of the library that the filter (`F`)
  /// lets through, not [except] (the open comic); see [pickUnread]. Null
  /// when none is left. [randomForTests] makes the pick repeatable.
  LibraryBook? randomUnread({String? except}) {
    final books = ref.read(booksProvider).value ?? const <LibraryBook>[];
    final now = DateTime.now();
    return pickUnread(
      books,
      shown: (b) => !_filter.isActive || _filter.accepts(b, now),
      except: except,
      random: randomForTests,
    );
  }

  @visibleForTesting
  math.Random? randomForTests;

  /// `gf`, or the star in the header: the Favourites collection, open on
  /// the Collections tab, with its first comic selected.
  void showFavourites() {
    _setTab(LibraryTab.collections);
    _search.clear();
    // Esc comes back out to the Favourites cover.
    final books = ref.read(booksProvider).value ?? const <LibraryBook>[];
    final group = _groups(books).where((s) => s.name == favouritesCollection).firstOrNull;
    setState(() {
      _query = '';
      _favourites = true;
      _groupSelected = group == null ? null : GroupItem(group).id;
    });
    _autoFirst = true;
  }

  /// `*` on a cover or the star in the details: in the Favourites or out.
  /// Taken out in the Favourites view, the comic leaves it at once, the
  /// next one is selected, and a notice offers it back.
  Future<void> _toggleFavourite(LibraryBook book) async {
    final on = !book.favourite;
    if (!on && _favourites) {
      final i = _items.indexWhere((it) => it.id == _selected);
      if (i >= 0 && _items[i].id == BookItem(book).id) {
        final next = i + 1 < _items.length ? _items[i + 1] : (i > 0 ? _items[i - 1] : null);
        setState(() => _selected = next?.id);
      }
    }
    final messenger = ScaffoldMessenger.of(context);
    final undoLabel = KeyHints.tip(context, 'Undo', ReaderIntent.undo);
    final done = await setFavourite(ref, book, on);
    if (!done) {
      showNotice(messenger, 'Could not change the favourites for ${book.name}', mustRead: true);
      return;
    }
    if (on) {
      showNotice(messenger, '${book.name} added to Favourites');
      return;
    }
    // With the undo key (u) as well as the button.
    ref
        .read(undoNoticeProvider)
        .show(
          messenger,
          '${book.name} taken out of Favourites',
          label: undoLabel,
          failed: 'Could not put ${book.name} back in Favourites',
          undo: () async {
            // The index refusing is a failure to tell, like anything thrown.
            if (!await setFavourite(ref, book, true)) throw StateError('the index refused');
          },
        );
  }

  /// `x` on a comic in an open collection (the Favourites have their own
  /// rule above): the next comic is selected, and [takeOutOfCollection]
  /// takes this one out with a notice that offers it back. Before task 263
  /// only the x on the chip in the comic's details did this, which no key
  /// reached.
  Future<void> _takeOutOfCollection(LibraryBook book, String collection) async {
    final i = _items.indexWhere((it) => it.id == _selected);
    if (i >= 0) {
      final next = i + 1 < _items.length ? _items[i + 1] : (i > 0 ? _items[i - 1] : null);
      setState(() => _selected = next?.id);
    }
    await takeOutOfCollection(context, ref, [book], collection);
  }

  /// Shows [dir], under the library folder [root], on the Folders tab: for a
  /// folder opened from the command line, Open With or a drop.
  void showFolder(String dir, {required String root}) {
    _setTab(LibraryTab.folders);
    _openFolder(dir, root: root);
    _search.clear();
    setState(() => _query = '');
    _autoFirst = true;
  }

  /// Walks to [dir] under the library folder [root]; null goes to the top.
  /// [up] is a deliberate way up to the list of library folders (the
  /// breadcrumb), which a single library folder is then not entered from.
  void _openFolder(String? dir, {String? root, bool up = false}) {
    setState(() {
      _upToRoots = dir == null && up;
      if (root != _folderRoot) _rootListed = false;
      _autoFirst = false;
      _folder = dir;
      _folderRoot = dir == null ? null : root;
      // Each folder walked into gets pages of its own.
      _reshuffle();
      _selected = null;
      _detail = false;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _select(int i) {
    setState(() => _selected = _items[i].id);
    _reveal();
  }

  static Set<String> _books(LibraryItem? item) => switch (item) {
    BookItem(:final book) => {book.key},
    GroupItem(:final group) => {for (final b in group.books) b.key},
    _ => const {},
  };

  /// The cover or row the selection is on, if it is still shown.
  LibraryItem? get _selectedItem => _items.where((it) => it.id == _selected).firstOrNull;

  /// The book [contentKey] is about to be deleted: the cover next to it
  /// takes the selection, the one after it or else the one before. A group
  /// that keeps other books stays selected.
  void selectNeighbourOf(String contentKey) {
    final i = _items.indexWhere((it) => _books(it).contains(contentKey));
    if (i < 0) return;
    final item = _items[i];
    if (item is GroupItem && _books(item).length > 1) {
      setState(() => _selected = item.id);
      return;
    }
    final next = i + 1 < _items.length ? _items[i + 1] : (i > 0 ? _items[i - 1] : null);
    setState(() {
      _selected = next?.id;
      _selectedBooks = _books(next);
      _detail = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
  }

  /// The cover that takes the selection when the selected one has just left
  /// the current tab because the filter goes by completed and its mark
  /// changed (`y`, the marks bar, the tick in its details, or the reader
  /// reaching its last page while the library waits under it); null when
  /// that is not what happened. Without this nothing was selected after:
  /// the details pane closed and Enter opened nothing. The rule is the one
  /// a delete has ([_deleteMarked]): of the covers shown [before], the
  /// first after the last that left, else the nearest before it. An Undo
  /// brings the comic back and leaves the selection where it is, as the
  /// Undo of a favourite taken out does.
  ///
  /// A change of the filter itself never comes here: [setFilter] drops the
  /// selection, as for any other part of the filter, since a comic the new
  /// filter hides was not acted on. Called from build, so it sets fields
  /// without setState.
  String? _neighbourUnderFilter(List<LibraryItem> before, List<LibraryBook> books) {
    final hidden = books.any(
      (b) =>
          _selectedBooks.contains(b.key) &&
          ((tab == LibraryTab.reading && !b.started) || !_filter.completed.accepts(b.completed)),
    );
    if (!hidden) return null;
    final shown = {for (final it in _items) it.id};
    final last = before.lastIndexWhere((it) => !shown.contains(it.id));
    final next = [
      ...before.skip(last + 1),
      ...before.take(last + 1).toList().reversed,
    ].where((it) => shown.contains(it.id)).firstOrNull;
    // A phone's details page of the comic that left: back to the covers.
    _detail = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _reveal();
    });
    return next?.id;
  }

  /// Scrolls the selected cover into view.
  void _reveal() {
    final i = _items.indexWhere((it) => it.id == _selected);
    if (i < 0 || !_scroll.hasClients) return;
    final top = (i ~/ _cols) * _rowExtent;
    final pos = _scroll.position;
    double? to;
    if (top < pos.pixels || _rowExtent > pos.viewportDimension) {
      // Above the screen, or a row taller than the screen (covers zoomed
      // right in, in a low window): it shows from its top.
      to = top;
    } else if (top + _rowExtent > pos.pixels + pos.viewportDimension) {
      to = top + _rowExtent - pos.viewportDimension + 16;
    }
    if (to != null) _scroll.jumpTo(to.clamp(0, pos.maxScrollExtent));
  }

  void _activate(LibraryItem item) {
    switch (item) {
      case GroupItem(:final group) when tab == LibraryTab.collections && group.name == favouritesCollection:
        showFavourites();
      case GroupItem(:final group):
        setState(() {
          _groupSelected = item.id;
          _group = group.id;
          // The group's comics are in the tab's order (_itemsFor), so this
          // is the first comic not completed in the list that opens.
          _selected = BookItem(group.next).id;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
      case FolderItem(:final folder):
        _openFolder(folder.path, root: folder.root?.path ?? _folderRoot);
        _autoFirst = true;
      case BookItem(:final book):
        read(book);
      case BookmarkItem(:final bookmark, :final book):
        // Without a panel, guided view shows the page whole.
        read(book, at: (page: bookmark.page, panel: bookmark.panel ?? pageStart));
    }
  }

  /// Runs a change to a bookmark of [book] in the index, then writes the
  /// book's sidecar, so it travels.
  Future<void> _bookmarkChanged(LibraryBook book, Future<void> Function() change) async {
    try {
      await change();
      await ref.read(sidecarSyncProvider).writeBeside(book.path, book.key, folder: book.isFolder);
    } catch (e) {
      debugPrint('Could not change the bookmark: $e');
    }
  }

  Future<void> _editNote(LibraryBook book, BookmarkInfo bookmark) async {
    final note = await askBookmarkNote(context, bookmark);
    if (note == null) return;
    String? fresh;
    await _bookmarkChanged(book, () async => fresh = await ref.read(libraryStoreProvider).setNote(bookmark.id, note));
    // The note gives the bookmark a new id: keep it selected.
    if (fresh != null && mounted && _selected == 'm:${bookmark.id}') setState(() => _selected = 'm:$fresh');
  }

  void read(LibraryBook book, {Place? at}) {
    // On S3 only: its page, with the Download button.
    if (book.remoteOnly) {
      setState(() {
        _selected = BookItem(book).id;
        _detail = true;
      });
      return;
    }
    unawaited(ref.read(readerProvider.notifier).open(book.path, at: at));
  }

  void _toggleMark(LibraryBook book) => setState(() {
    if (!_marked.remove(book.key)) _marked.add(book.key);
  });

  void _clearMarks() => setState(() {
    _marked.clear();
    _selecting = false;
    _anchor = null;
  });

  /// The intents that carry a run of marks on rather than end it.
  static const _markingIntents = {
    ReaderIntent.markLeft,
    ReaderIntent.markRight,
    ReaderIntent.markUp,
    ReaderIntent.markDown,
    ReaderIntent.markToFirst,
    ReaderIntent.markToLast,
  };

  /// Starts a run of marks at the item [i], unless one is going on.
  void _startRun(int i) {
    if (_anchor != null && _items.any((it) => it.id == _anchor)) return;
    _anchor = _items[i].id;
    _beforeRun = {..._marked};
  }

  /// Marks every comic from the run's start to the item [to], on top of
  /// the marks from before the run; one the run went past and came back
  /// from is unmarked again, as in a file manager. Folders and groups in
  /// between are passed over.
  void _markRun(int to) {
    final from = _items.indexWhere((it) => it.id == _anchor);
    if (from < 0) return;
    final (lo, hi) = from <= to ? (from, to) : (to, from);
    setState(() {
      _marked
        ..clear()
        ..addAll(_beforeRun);
      for (final it in _items.sublist(lo, hi + 1)) {
        if (it is BookItem) _marked.add(it.book.key);
      }
    });
  }

  /// Ctrl+A, or Mark all in the marks bar: every comic shown, or none of
  /// them when they are all marked already.
  void _markAll() {
    final shown = [
      for (final it in _items)
        if (it is BookItem) it.book.key,
    ];
    setState(() {
      _anchor = null;
      if (shown.isNotEmpty && shown.every(_marked.contains)) {
        _marked.removeAll(shown);
      } else {
        _marked.addAll(shown);
      }
    });
  }

  /// The marked books still in the library, in the order of their paths.
  List<LibraryBook> _markedBooks() {
    if (_marked.isEmpty) return const [];
    final all = ref.read(booksProvider).value ?? const <LibraryBook>[];
    // A comic with copies is the copy shown, so a move or a delete in a
    // folder acts on the file in that folder.
    final shown = {
      for (final it in _items.reversed)
        if (it is BookItem && _marked.contains(it.book.key)) it.book.key: it.book,
    };
    return [
      for (final b in all)
        if (_marked.contains(b.key)) shown[b.key] ?? b,
    ]..sort((a, b) => naturalCompare(a.path, b.path));
  }

  /// Runs an action on the marked books; the marks go once it went ahead.
  Future<void> _bulk(Future<bool> Function() action) async {
    final done = await action();
    if (!mounted) return;
    if (done) _clearMarks();
    widget.keysFocus?.requestFocus();
  }

  /// Deletes the marked books; the selection moves to the first cover after
  /// the last of them that stays.
  Future<bool> _deleteMarked(List<LibraryBook> books) {
    final keys = {for (final b in books) b.key};
    return deleteLibraryBooks(
      context,
      ref,
      books,
      beforeDelete: () {
        final last = _items.lastIndexWhere((it) => _books(it).any(keys.contains));
        final stays = [
          for (final it in [..._items.skip(last + 1), ..._items.take(last + 1).toList().reversed])
            if (!_books(it).every(keys.contains) || _books(it).isEmpty) it,
        ];
        setState(() {
          _selected = stays.firstOrNull?.id;
          _selectedBooks = _books(stays.firstOrNull);
          _detail = false;
        });
      },
    );
  }

  /// The books a move or a collection is for: the [marked] ones, else the
  /// selected comic's.
  List<LibraryBook> _markedOrSelected(List<LibraryBook> marked) => marked.isNotEmpty
      ? marked
      : switch (_selectedItem) {
          BookItem(:final book) when !book.remoteOnly => [book],
          _ => const [],
        };

  /// Moves [books] to a folder picked in a list, the shown folder first;
  /// the selection stays on the cover after the last of them, as a delete
  /// leaves it.
  Future<bool> _moveBooks(List<LibraryBook> books) {
    final keys = {for (final b in books) b.key};
    return moveLibraryBooks(
      context,
      ref,
      books,
      current: tab == LibraryTab.folders ? _folder : null,
      beforeMove: () {
        if (tab != LibraryTab.folders) return;
        final last = _items.lastIndexWhere((it) => _books(it).any(keys.contains));
        final stays = [
          for (final it in [..._items.skip(last + 1), ..._items.take(last + 1).toList().reversed])
            if (!_books(it).every(keys.contains) || _books(it).isEmpty) it,
        ];
        setState(() {
          _selected = stays.firstOrNull?.id;
          _selectedBooks = _books(stays.firstOrNull);
          _detail = false;
        });
      },
    );
  }

  /// The books an S3 action is for: the marked ones, else the selected
  /// cover's (a group's or folder's books too).
  List<LibraryBook> _actOn() {
    final all = ref.read(booksProvider).value ?? const <LibraryBook>[];
    if (_marked.isNotEmpty) return all.where((b) => _marked.contains(b.key)).toList();
    final keys = _books(_selectedItem);
    return all.where((b) => keys.contains(b.key)).toList();
  }

  /// Runs an S3 action on the marks; they clear unless it was cancelled.
  Future<void> _s3Action(Future<Object?> Function() action) async {
    final done = await action();
    if (mounted && done != false) {
      _clearMarks();
      widget.keysFocus?.requestFocus();
    }
  }

  /// The bar over the grid while books are marked: how many, and what to
  /// do with all of them.
  Widget _marksBar(BuildContext context) {
    final theme = Theme.of(context);
    final marked = _markedBooks();
    final local = marked.where((b) => !b.remoteOnly).toList();
    final s3 = ref.watch(s3StatusProvider).value?.on ?? false;
    final narrow = MediaQuery.sizeOf(context).width < 600;
    // Each names its key as the keymap has it now; a phone has no room.
    Widget button(String key, IconData icon, String label, ReaderIntent intent, VoidCallback onPressed) =>
        TextButton.icon(
          key: Key(key),
          onPressed: onPressed,
          icon: Icon(icon),
          label: Text(narrow ? label : _tip(label, intent)),
        );
    return Material(
      key: const Key('marksBar'),
      color: theme.colorScheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
        child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 4,
          children: [
            _marksCount(theme, marked.length, narrow: narrow),
            const SizedBox(width: 4),
            button('marksAll', Icons.select_all, 'All', ReaderIntent.markAll, _markAll),
            if (local.isNotEmpty) ..._marksLocalButtons(marked, local, button),
            if (marked.isNotEmpty)
              button(
                'marksDelete',
                Icons.delete_outline,
                'Delete',
                ReaderIntent.deleteBook,
                () => _bulk(() => _deleteMarked(marked)),
              ),
            if (s3) ..._marksS3Buttons(marked, button),
            TextButton(
              key: const Key('marksClear'),
              onPressed: _clearMarks,
              child: Text(narrow ? 'Clear' : _tip('Clear', ReaderIntent.back)),
            ),
          ],
        ),
      ),
    );
  }

  /// The marks bar's first words: how many comics are marked, or with none
  /// how to mark some (a phone, [narrow], has no Shift).
  Widget _marksCount(ThemeData theme, int marked, {required bool narrow}) => Text(
    marked == 0
        ? (narrow ? 'Tap covers to mark them' : 'Tap covers, or Shift+arrows, to mark them')
        : '$marked selected',
    key: const Key('marksCount'),
    style: theme.textTheme.titleSmall,
  );

  /// The marks bar's buttons for the marked comics on this device ([local],
  /// of all the [marked]): favourite, completed, move, collection, reset.
  List<Widget> _marksLocalButtons(
    List<LibraryBook> marked,
    List<LibraryBook> local,
    Widget Function(String key, IconData icon, String label, ReaderIntent intent, VoidCallback onPressed) button,
  ) => [
    button(
      'marksFavourite',
      local.every((b) => b.favourite) ? Icons.star : Icons.star_outline,
      local.every((b) => b.favourite) ? 'Unfavourite' : 'Favourite',
      ReaderIntent.toggleFavourite,
      () => _bulk(() => toggleFavourites(context, ref, marked)),
    ),
    button(
      'marksStarted',
      Icons.auto_stories,
      local.every((b) => b.started) ? 'Not started' : 'Started',
      ReaderIntent.toggleStarted,
      () => _bulk(() => toggleStarted(context, ref, marked)),
    ),
    button(
      'marksCompleted',
      local.every((b) => b.completed) ? Icons.check_circle : Icons.check_circle_outline,
      local.every((b) => b.completed) ? 'Not completed' : 'Completed',
      ReaderIntent.toggleCompleted,
      () => _bulk(() => toggleCompleted(context, ref, marked)),
    ),
    button(
      'marksMove',
      Icons.drive_file_move_outline,
      'Move',
      ReaderIntent.moveBooks,
      () => _bulk(() => _moveBooks(local)),
    ),
    button(
      'marksCollection',
      Icons.label_outline,
      'Collection',
      ReaderIntent.addToCollection,
      () => _bulk(() => addBooksToCollection(context, ref, marked)),
    ),
    button(
      'marksReset',
      Icons.restart_alt,
      'Reset',
      ReaderIntent.resetBook,
      () => _bulk(() => resetBooks(context, ref, marked)),
    ),
  ];

  /// The marks bar's S3 buttons, each only while a marked comic can take it.
  List<Widget> _marksS3Buttons(
    List<LibraryBook> marked,
    Widget Function(String key, IconData icon, String label, ReaderIntent intent, VoidCallback onPressed) button,
  ) => [
    if (marked.any((b) => b.s3 == null))
      button(
        'marksUpload',
        Icons.cloud_upload,
        'Upload to S3',
        ReaderIntent.uploadToS3,
        () => _s3Action(() => uploadBooks(context, ref, marked)),
      ),
    if (marked.any((b) => b.remoteOnly))
      button(
        'marksDownload',
        Icons.cloud_download,
        'Download',
        ReaderIntent.downloadFromS3,
        () => _s3Action(() => downloadBooks(context, ref, marked)),
      ),
    if (marked.any((b) => b.s3 != null))
      button(
        'marksRemove',
        Icons.cloud_off,
        'Remove from S3',
        ReaderIntent.removeFromS3,
        () => _s3Action(() => removeBooksFromS3(context, ref, marked)),
      ),
  ];

  /// Under the header while the filter is on, and on every sortable tab
  /// always (the sort button lives at the end): what the filter lets
  /// through, each part with its own x, and a way to clear it all. A tap
  /// on a part opens the filter. Its own line, as the header has no room
  /// left beside a breadcrumb. The sort button is at its end, so the
  /// filter's parts stay where they were before there was one.
  Widget _filterBar(BuildContext context) {
    final f = _filter;
    return Container(
      key: const Key('filterBar'),
      alignment: AlignmentDirectional.centerStart,
      padding: const EdgeInsets.fromLTRB(8, 0, 12, 4),
      child: LayoutBuilder(
        builder: (context, box) => Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: _filterParts(f)),
            // Every tab but History is sorted; the sort button stays at
            // the end, so the filter's parts did not move when it came.
            if (_sortable) _sortButton(narrow: box.maxWidth < 600),
          ],
        ),
      ),
    );
  }

  /// The filter's parts while it is on, and Clear filter.
  Widget _filterParts(FolderFilter f) => Wrap(
    spacing: 8,
    runSpacing: 4,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      if (f.formats.isNotEmpty)
        _filterPart(
          'filterBarType',
          (f.formats.map(formatLabel).toList()..sort()).join(', '),
          f.copyWith(formats: const {}),
        ),
      if (f.size != SizeRange.any) _filterPart('filterBarSize', f.size.label, f.copyWith(size: SizeRange.any)),
      if (f.date != DateRange.any)
        _filterPart('filterBarDate', 'Modified: ${f.date.label.toLowerCase()}', f.copyWith(date: DateRange.any)),
      if (f.completed != CompletedFilter.any)
        _filterPart('filterBarCompleted', f.completed.label, f.copyWith(completed: CompletedFilter.any)),
      if (f.pages != PageRange.any) _filterPart('filterBarPages', f.pages.label, f.copyWith(pages: PageRange.any)),
      if (f.isActive)
        Tooltip(
          message: _tip('By key: Clear all in the filter', ReaderIntent.filterFolders),
          child: TextButton(
            key: const Key('filterBarClear'),
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            onPressed: () => setFilter(FolderFilter.none),
            child: const Text('Clear filter'),
          ),
        ),
    ],
  );

  /// The sort's button: the order in its label (only the order's name on a
  /// narrow window), the way round in the tooltip as well, with its key.
  Widget _sortButton({required bool narrow}) => Tooltip(
    message: _tip('Sort: ${_sort.label}', ReaderIntent.sortFolders),
    child: TextButton.icon(
      key: const Key('sort'),
      // 48 tall, not the 40 of a compact button: it is on screen from the
      // start (the Folders tab is where the app begins), and the tap-target
      // guideline applies to it like to anything else.
      style: TextButton.styleFrom(minimumSize: const Size(64, 48)),
      icon: Icon(_sort.reversed ? Icons.arrow_upward : Icons.sort),
      label: Text(narrow ? _sort.order.label : 'Sort: ${_sort.label}', maxLines: 1, overflow: TextOverflow.ellipsis),
      onPressed: _openSort,
    ),
  );

  static const _shuffleKey = ReaderIntent.toggleShuffle;
  static const _markHelp = 'Mark comics to delete, reset, favourite or sync together';

  /// [text] with the key [intent] has now, for a tooltip or a label.
  String _tip(String text, ReaderIntent intent) => KeyHints.tip(context, text, intent);

  /// One part of what the filter lets through; [without] is the filter
  /// with that part off, which its x sets.
  Widget _filterPart(String key, String label, FolderFilter without) => InputChip(
    key: Key(key),
    label: Text(label),
    visualDensity: VisualDensity.compact,
    // By key the filter is changed in its dialog; the x has none of its own.
    tooltip: _tip('Change the filter', ReaderIntent.filterFolders),
    onPressed: _openFilter,
    onDeleted: () => setFilter(without),
    deleteButtonTooltipMessage: 'Take this off the filter',
  );

  /// A tap: selects, and a second tap on the selected cover opens it. On a
  /// phone-sized screen a tap on a book shows its detail page.
  void _tap(LibraryItem item, {required bool wide}) {
    _autoFirst = false;
    // Shift+click marks every comic from the run's start, or the selected
    // cover, to this one.
    if (HardwareKeyboard.instance.isShiftPressed) {
      final to = _items.indexWhere((it) => it.id == item.id);
      final from = _items.indexWhere((it) => it.id == (_anchor ?? _selected));
      if (to >= 0) {
        _startRun(from < 0 ? to : from);
        _markRun(to);
        setState(() => _selected = item.id);
        return;
      }
    }
    _anchor = null;
    if (item is BookItem && (_selecting || HardwareKeyboard.instance.isControlPressed)) {
      _toggleMark(item.book);
      setState(() => _selected = item.id);
      return;
    }
    if (item is BookItem && !wide) {
      setState(() {
        _selected = item.id;
        _detail = true;
      });
      return;
    }
    if (_selected == item.id || item is GroupItem || item is FolderItem) {
      _activate(item);
    } else {
      setState(() => _selected = item.id);
    }
  }

  /// The groups a cover can open: collections on their tab. Kept while the
  /// books are the same: the header asks for them at every build, and the
  /// list below again, and working them out sorts every collection.
  List<LibraryGroup> _groups(List<LibraryBook> books) {
    if (!identical(books, _groupsFrom)) {
      _groupsFrom = books;
      _groupsNow = collectionGroups(books);
    }
    return _groupsNow;
  }

  List<LibraryBook>? _groupsFrom;
  List<LibraryGroup> _groupsNow = const [];

  /// Whether a comic is in [folder] or under it, kept while the books and
  /// the folder are the same: every build asks.
  bool _holdsBooks(String folder, List<LibraryBook> books) {
    if (!identical(books, _holdsFrom) || folder != _holdsFolder) {
      _holdsFrom = books;
      _holdsFolder = folder;
      _holds = books.any((b) => p.isWithin(folder, b.path) || b.copies.any((c) => p.isWithin(folder, c.path)));
    }
    return _holds;
  }

  List<LibraryBook>? _holdsFrom;
  String? _holdsFolder;
  bool _holds = false;

  /// Tabs that are lists of their own rather than cover grids.
  bool get _listTab => tab == LibraryTab.history;

  /// A tab of covers, where shuffle shows: all but History and Bookmarks.
  bool get _coverTab => tab != LibraryTab.history && tab != LibraryTab.bookmarks;

  /// The books the filter lets through ([FolderFilter.accepts]), for any
  /// tab that lists comics; the Folders tab also counts them into its
  /// folders. With no filter, [books] itself.
  List<LibraryBook> _shown(List<LibraryBook> books) {
    if (!_filter.isActive) return books;
    final now = DateTime.now();
    return [
      for (final b in books)
        if (_filter.accepts(b, now)) b,
    ];
  }

  List<LibraryItem> _itemsFor(List<LibraryBook> books, List<RootInfo> roots, List<BookmarkInfo> bookmarks) {
    final q = _query.trim();
    switch (tab) {
      case LibraryTab.reading:
        // Completed comics last, whatever the order (usually last read).
        final started = _shown(books).where((b) => b.started && b.matches(q)).toList();
        return [for (final b in _sort.books(started, completedLast: true)) BookItem(b)];
      case LibraryTab.collections when _favourites:
        final favourites = _groups(books).where((s) => s.name == favouritesCollection).firstOrNull;
        return [
          for (final b in _sort.books(_shown(favourites?.books ?? const <LibraryBook>[])))
            if (b.matches(q)) BookItem(b),
        ];
      case LibraryTab.collections:
        // Resolve the open group before filtering. An empty group stays
        // open, and collections keep the IDs assigned from all their names.
        final all = _groups(books);
        final open = all.where((g) => g.id == _group).firstOrNull;
        if (open != null) {
          return [
            for (final b in _sort.books(_shown(open.books)))
              if (b.matches(q)) BookItem(b),
          ];
        }
        // Each collection's comics go in the tab's order, the order the
        // open collection lists them in (above), so its cover, Read or
        // Continue (LibraryGroup.next: the first not completed), the
        // details pane's list and the selection on opening it all agree
        // with what opening it shows (task z74). The list of collections
        // follows the same order, by each one's first comic.
        final shown = [for (final g in all) LibraryGroup(g.id, g.name, _sort.books(_shown(g.books)))];
        return [
          for (final g in _sort.byFirstBook(shown, (g) => g.books, (g) => g.name))
            if (g.matches(q)) GroupItem(g),
        ];
      case LibraryTab.books:
        // Every book, by name (file order, as on the Folders tab) unless sorted.
        return [
          for (final b in _sort.books(_shown(books)))
            if (b.matches(q)) BookItem(b),
        ];
      case LibraryTab.folders:
        final now = DateTime.now();
        // A comic with copies in several folders is in each of them.
        final files = [for (final b in books) ...b.everyFile];
        final filtered = _filter.isActive ? files.where((b) => _filter.accepts(b, now)).toList() : files;
        if (_folder == null) {
          return [
            for (final f in _sort.folders(LibraryFolder.roots(roots, filtered)))
              // A library folder with nothing the filter lets through goes
              // too; without a filter an empty one stays, to be taken out.
              if (f.matches(q) && (!_filter.isActive || f.books.isNotEmpty)) FolderItem(f),
          ];
        }
        final (:folders, books: here) = LibraryFolder.children(_folder!, filtered);
        return [
          for (final f in _sort.folders(folders))
            if (f.matches(q)) FolderItem(f),
          for (final b in _sort.books(here))
            if (b.matches(q)) BookItem(b),
        ];
      case LibraryTab.history:
        return const [];
      case LibraryTab.bookmarks:
        final byBook = <String, List<BookmarkInfo>>{};
        for (final m in bookmarks) {
          (byBook[m.contentKey] ??= []).add(m);
        }
        final lower = q.toLowerCase();
        // Book by book in the tab's order (file order unless sorted), each
        // book's bookmarks in reading order.
        return [
          for (final b in _sort.books(_shown(books)))
            for (final m in byBook[b.key] ?? const <BookmarkInfo>[])
              if (b.matches(q) || (m.note?.toLowerCase().contains(lower) ?? false)) BookmarkItem(m, b),
        ];
    }
  }

  /// Works out the covers or rows to show ([_items]) and keeps the selection
  /// on one of them where it can. Called from build, so it sets fields
  /// without setState.
  void _takeItems(List<LibraryBook> books, List<RootInfo> roots, List<BookmarkInfo> bookmarks) {
    final before = _items;
    // A build with nothing new for the list (the selection moved, a mark
    // set, the window resized) keeps it: working it out sorts the whole
    // library, a tenth of a second for some thousands of comics. The lists
    // come new from their providers whenever anything in them changes; the
    // hour is there for the filter's dates, counted back from now.
    final inputs = (books, roots, bookmarks, tab, _query, _filter, _favourites, _group, _folder, _sort, _hour());
    if (inputs != _itemsFrom) {
      _items = _itemsFor(books, roots, bookmarks);
      _itemsFrom = inputs;
    }
    // A folder just opened: its first item, even as a scan adds more.
    if (_autoFirst && _items.isNotEmpty) _selected = _items.first.id;
    if (_selected != null && !_items.any((it) => it.id == _selected)) {
      // An edit changed the book's facts: the selection follows the books.
      // Its completed mark took it off the filtered tab: the cover next to it.
      _selected =
          _items.where((it) => _books(it).any(_selectedBooks.contains)).firstOrNull?.id ??
          _neighbourUnderFilter(before, books);
    }
    _selectedBooks = _books(_selectedItem);
  }

  /// What [_items] was last worked out from, by [_takeItems].
  Object? _itemsFrom;

  static int _hour() => DateTime.now().millisecondsSinceEpoch ~/ Duration.millisecondsPerHour;

  /// What [build] made last, given again while [LibraryScreen.hidden].
  Widget? _built;

  @override
  Widget build(BuildContext context) {
    final built = _built;
    if (widget.hidden && built != null) {
      // Still listened to, so nothing is read afresh when the comic closes.
      ref.watch(booksProvider);
      ref.watch(rootsProvider);
      ref.watch(scanStatusProvider);
      return built;
    }
    return _built = _build(context);
  }

  Widget _build(BuildContext context) {
    _tellSizer();
    final booksNow = ref.watch(booksProvider);
    final books = booksNow.value ?? const <LibraryBook>[];
    final roots = ref.watch(rootsProvider).value;
    // Always open on the folders, which give the library its structure
    // (snonux, 2026-11-14; it used to be Reading when a comic was begun).
    // Decided once the folders and books are read.
    if (_tab == null && roots != null && (booksNow.hasValue || booksNow.hasError)) _tab = LibraryTab.folders;
    // The top of the Folders tab with a single library folder is inside it
    // (see [_onlyRoot]): at start, when the folder is added later (the first
    // start's ~/Comics) and when the tab is chosen again; not after going
    // up out of it on purpose. A folder asked for (the command line, Open
    // With) is already set, so it is kept.
    if (_tab == LibraryTab.folders && _folder == null && !_upToRoots) {
      if (_onlyRoot(roots) case final root?) {
        _folder = _folderRoot = root;
        _rootListed = false;
        _selected = null;
      }
    }
    // A library folder taken out of the library while we are in it. One
    // just added may not be in the list yet.
    if (_folderRoot != null && roots != null) {
      if (roots.any((r) => r.path == _folderRoot)) {
        _rootListed = true;
      } else if (_rootListed) {
        _folder = _folderRoot = null;
      }
    }
    // The folder shown was deleted or emptied on disk: up to the nearest
    // folder above that still holds books, as a file manager would.
    // Not while the books are still loading or a scan may be adding them: a
    // folder opened at start has none yet.
    final settled = ref.watch(booksProvider).hasValue && !(ref.watch(scanStatusProvider).value?.running ?? true);
    while (settled && _folder != null && _folder != _folderRoot && !_holdsBooks(_folder!, books)) {
      _folder = p.dirname(_folder!);
      _selected = null;
      _detail = false;
    }
    final bookmarks = tab == LibraryTab.bookmarks
        ? ref.watch(allBookmarksProvider).value ?? const <BookmarkInfo>[]
        : const <BookmarkInfo>[];
    _takeItems(books, roots ?? const [], bookmarks);

    final empty = roots != null && roots.isEmpty && books.isEmpty;
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= 1000;
        final rail = box.maxWidth >= 600;
        _hasSidebar = rail && !empty;
        final selectedItem = _selectedItem;
        final Widget body = empty
            ? EmptyLibrary(
                onAddRoot: widget.onAddRoot,
                onOpenFile: widget.onOpenFile,
                onOpenFolder: widget.onOpenFolder,
                onSettings: () => _showSettings(),
              )
            : _detail && !wide && selectedItem is BookItem
            ? BookDetail(
                book: selectedItem.book,
                onRead: read,
                onBack: back,
                onBeforeDelete: () => selectNeighbourOf(selectedItem.book.key),
                marked: _marked.contains(selectedItem.book.key),
                // Back to the covers, where taps go on marking.
                onMark: () => setState(() {
                  _anchor = null;
                  _toggleMark(selectedItem.book);
                  _selecting = _marked.isNotEmpty;
                  _detail = false;
                }),
              )
            : _detail && !wide && selectedItem is FolderItem
            ? _folderDetail(selectedItem, read, onBack: back)
            : Column(
                children: [
                  _header(context, books),
                  if (_marked.isNotEmpty || _selecting) _marksBar(context),
                  if (_sortable || _filter.isActive) _filterBar(context),
                  Expanded(
                    child: switch (tab) {
                      LibraryTab.history => HistoryPane(
                        books: _shown(books),
                        query: _query.trim(),
                        onRead: read,
                        filtered: _filter.isActive,
                      ),
                      LibraryTab.bookmarks => _bookmarkRows(context),
                      _ => _grid(context, wide),
                    },
                  ),
                ],
              );
        final Widget? pane = !wide || empty || _listTab
            ? null
            : switch (selectedItem) {
                BookItem(:final book) => BookDetail(
                  book: book,
                  onRead: read,
                  onBeforeDelete: () => selectNeighbourOf(book.key),
                  marked: _marked.contains(book.key),
                  onMark: () => setState(() {
                    _anchor = null;
                    _toggleMark(book);
                    // Taps on covers go on marking, as with Select on a phone.
                    _selecting = _marked.isNotEmpty;
                  }),
                ),
                GroupItem(:final group) => GroupDetail(group: group, onRead: read),
                FolderItem() => _folderDetail(selectedItem, read),
                BookmarkItem(:final book) => BookDetail(
                  book: book,
                  onRead: read,
                  onBeforeDelete: () => selectNeighbourOf(book.key),
                ),
                null => null,
              };
        final content = Column(
          children: [
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (rail && !empty)
                    // Scrolls when the tabs do not fit: a short window, or
                    // large text.
                    Focus(
                      key: const Key('librarySidebar'),
                      focusNode: _sidebarFocus,
                      descendantsAreFocusable: false,
                      onKeyEvent: _sidebarKey,
                      onFocusChange: (_) {
                        _sidebarTimer?.cancel();
                        _sidebarResolver?.reset();
                        setState(() {});
                      },
                      child: LayoutBuilder(
                        builder: (context, box) => SingleChildScrollView(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(minHeight: box.maxHeight),
                            child: IntrinsicHeight(
                              child: NavigationRail(
                                selectedIndex: tab.index,
                                labelType: NavigationRailLabelType.all,
                                onDestinationSelected: (i) {
                                  _leaveSidebar();
                                  _setTab(LibraryTab.values[i]);
                                },
                                destinations: [
                                  for (final t in LibraryTab.values)
                                    NavigationRailDestination(
                                      // The tooltip names the tab's own key (gR … gM).
                                      icon: Tooltip(
                                        message: KeyHints.tip(context, t.label, t.intent),
                                        child: Icon(t.icon),
                                      ),
                                      label: _sidebarLabel(t),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  Expanded(child: body),
                  if (pane != null) ...[const VerticalDivider(width: 1), SizedBox(width: 380, child: pane)],
                ],
              ),
            ),
            LibraryStatus(books: books, pending: widget.pending, onFailures: () => _showFailures(context)),
          ],
        );
        return Scaffold(
          body: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (_) {
              if (_sidebarFocus.hasPrimaryFocus) _leaveSidebar();
            },
            onPointerSignal: (_) {
              if (_sidebarFocus.hasPrimaryFocus) _leaveSidebar();
            },
            child: SafeArea(child: content),
          ),
          bottomNavigationBar: rail || empty
              ? null
              : NavigationBar(
                  selectedIndex: tab.index,
                  // Six tabs leave no room for every label on a phone.
                  labelBehavior: NavigationDestinationLabelBehavior.onlyShowSelected,
                  onDestinationSelected: (i) => _setTab(LibraryTab.values[i]),
                  destinations: [
                    for (final t in LibraryTab.values)
                      NavigationDestination(
                        icon: Icon(t.icon),
                        label: t.short,
                        tooltip: KeyHints.tip(context, t.label, t.intent),
                      ),
                  ],
                ),
        );
      },
    );
  }

  /// A folder's details, in the pane beside the covers or, with [onBack],
  /// as a page of its own. Its button for a library folder goes the way
  /// of `gA` ([_removeRoot]).
  Widget _folderDetail(FolderItem item, void Function(LibraryBook, {Place? at}) read, {VoidCallback? onBack}) =>
      FolderDetail(
        folder: item.folder,
        onOpen: () => _activate(item),
        onRead: read,
        onRemoveRoot: _removeRoot,
        onBack: onBack,
      );

  /// The arrow that leaves an open collection; [text] says
  /// where to, and the tooltip adds the key.
  Widget _backButton(String text) =>
      IconButton(icon: const Icon(Icons.arrow_back), tooltip: _tip(text, ReaderIntent.back), onPressed: back);

  Widget _header(BuildContext context, List<LibraryBook> books) {
    final theme = Theme.of(context);
    final group = _group == null ? null : _groups(books).where((g) => g.id == _group).firstOrNull;
    // A phone's header is tight: smaller buttons, and gs alone reshuffles.
    final narrow = MediaQuery.sizeOf(context).width < 600;
    // A small tablet in portrait (600 to 840 wide) has the rail but not the
    // room for the tab's name as well: the search box shrank to "Searc…".
    // The rail names the tab there.
    final titled = MediaQuery.sizeOf(context).width >= 840;
    // What names the open collection or folder, beside the search box.
    Widget? name;
    var share = 0.5;
    if (group != null) {
      name = Text(group.name, style: theme.textTheme.titleLarge, overflow: TextOverflow.ellipsis);
    } else if (tab == LibraryTab.collections && _favourites) {
      name = Text(favouritesCollection, style: theme.textTheme.titleLarge, overflow: TextOverflow.ellipsis);
    } else if (tab == LibraryTab.folders && _folder != null) {
      name = _breadcrumb(theme);
      share = 0.75;
    }
    final row = Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 4),
      child: Row(
        children: [
          if (group != null || (tab == LibraryTab.collections && _favourites))
            _backButton('Back to collections')
          else if (tab == LibraryTab.folders && _folder != null)
            IconButton(
              key: const Key('folderUp'),
              icon: const Icon(Icons.arrow_upward),
              tooltip: KeyHints.tip(context, 'Up a folder', ReaderIntent.back),
              onPressed: back,
            )
          else if (titled) ...[
            // A phone's bottom tabs name the tab already, a small tablet's rail too.
            Text(tab.label, style: theme.textTheme.titleLarge),
            const SizedBox(width: 16),
          ],
          Expanded(child: name == null ? _searchField() : _nameAndSearch(name, share)),
          // On a phone, only on the Reading tab: the Folders tab's header,
          // where the app starts, has no room left for it.
          if (ref.watch(recentBooksProvider).firstOrNull case final last?
              when widget.onContinue != null && (!narrow || tab == LibraryTab.reading))
            IconButton(
              key: const Key('continue'),
              icon: const Icon(Icons.play_circle_outline),
              tooltip: KeyHints.tip(context, 'Continue ${last.title}', ReaderIntent.continueReading),
              onPressed: widget.onContinue,
            ),
          IconButton(
            key: const Key('favourites'),
            icon: Icon(_favourites && tab == LibraryTab.collections ? Icons.star : Icons.star_outline),
            tooltip: KeyHints.tip(context, 'Favourites', ReaderIntent.showFavourites),
            onPressed: showFavourites,
          ),
          IconButton(
            key: const Key('addRoot'),
            icon: const Icon(Icons.create_new_folder_outlined),
            tooltip: KeyHints.tip(context, 'Add a folder to the library', ReaderIntent.addRoot),
            onPressed: widget.onAddRoot,
          ),
          if (_coverTab) ...[
            IconButton(
              key: const Key('shuffle'),
              icon: Icon(_shuffle ? Icons.shuffle_on_outlined : Icons.shuffle),
              isSelected: _shuffle,
              tooltip: _tip(_shuffle ? 'Show covers again' : 'Shuffle: a random page of each comic', _shuffleKey),
              onPressed: () => setShuffle(!_shuffle),
            ),
            if (_shuffle && !narrow)
              IconButton(
                key: const Key('reshuffle'),
                icon: const Icon(Icons.casino_outlined),
                tooltip: KeyHints.tip(context, 'Other random pages', ReaderIntent.reshuffle),
                onPressed: () => setState(_reshuffle),
              ),
          ],
          // Not on a phone-wide header inside a folder, where the up arrow
          // takes its room (32 px too many at 320 dp, the tab's start with a
          // single library folder): the menu and R rescan there.
          if (tab == LibraryTab.folders && !(narrow && _folder != null))
            IconButton(
              key: const Key('rescan'),
              icon: const Icon(Icons.refresh),
              tooltip: KeyHints.tip(context, 'Rescan the library folders', ReaderIntent.rescan),
              onPressed: () => ref.read(scannerProvider).scan(),
            ),
          // Wider screens have Shift and Ctrl, and Mark in the details pane or page.
          if (narrow && !_listTab && tab != LibraryTab.bookmarks)
            IconButton(
              key: const Key('select'),
              icon: Icon(_selecting ? Icons.checklist_rtl : Icons.checklist),
              isSelected: _selecting,
              tooltip: _selecting ? _tip('Stop marking', ReaderIntent.back) : _tip(_markHelp, ReaderIntent.markBook),
              onPressed: () => _selecting ? _clearMarks() : setState(() => _selecting = true),
            ),
          // Where opening a comic without adding it was, which is its
          // first line now; the gear stays last, where it always was.
          IconButton(
            key: const Key('menuButton'),
            icon: const Icon(Icons.more_vert),
            tooltip: KeyHints.tip(context, 'Menu', ReaderIntent.openMenu),
            onPressed: widget.onMenu,
          ),
          IconButton(
            key: const Key('settings'),
            icon: const Icon(Icons.settings_outlined),
            tooltip: KeyHints.tip(context, 'Settings', ReaderIntent.showSettings),
            onPressed: () => _showSettings(),
          ),
        ],
      ),
    );
    if (!narrow) return row;
    return IconButtonTheme(
      data: IconButtonThemeData(style: IconButton.styleFrom(visualDensity: VisualDensity.compact)),
      child: row,
    );
  }

  Widget _searchField() => TextField(
    key: const Key('search'),
    controller: _search,
    focusNode: _searchFocus,
    decoration: InputDecoration(
      isDense: true,
      prefixIcon: const Icon(Icons.search),
      hintText: KeyHints.tip(context, 'Search titles, creators', ReaderIntent.search),
      border: const OutlineInputBorder(),
      // The filter, on any tab that lists comics: a funnel at the search
      // box's end, filled while a filter is on. The header row has no room
      // for it beside the breadcrumb (a tablet with the details pane, a
      // phone), so it sits in the box, whose width gives and takes with
      // it; the filter combines with the search, so it belongs there.
      suffixIcon: LayoutBuilder(
        builder: (context, constraints) {
          // A narrow box keeps the funnel and gives up the clear x (Esc
          // clears the search); a sliver of a box has room for no button.
          final room = constraints.maxWidth;
          if (room < 48) return const SizedBox.shrink();
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_query.isNotEmpty && room >= 108)
                IconButton(
                  icon: const Icon(Icons.clear),
                  tooltip: KeyHints.tip(context, 'Clear the search', ReaderIntent.back),
                  onPressed: () => back(),
                ),
              IconButton(
                key: const Key('filter'),
                icon: Icon(_filter.isActive ? Icons.filter_alt : Icons.filter_alt_outlined),
                isSelected: _filter.isActive,
                tooltip: KeyHints.tip(
                  context,
                  'Filter by type, size, date, completed, length',
                  ReaderIntent.filterFolders,
                ),
                onPressed: _openFilter,
              ),
            ],
          );
        },
      ),
    ),
    onChanged: (q) => setState(() {
      _query = q;
      _selected = null;
    }),
    onSubmitted: (_) {
      widget.keysFocus?.requestFocus();
      if (_items.isNotEmpty) _select(0);
    },
  );

  /// [name], in no more than [share] of the room, and the search box in all
  /// that it leaves. Two flexible children of the header would each keep
  /// their share: a short name left a gap at the header's end and a search
  /// box too narrow to read.
  Widget _nameAndSearch(Widget name, double share) => LayoutBuilder(
    builder: (context, box) => Row(
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: math.max(0, box.maxWidth - 12) * share),
          child: name,
        ),
        const SizedBox(width: 12),
        Expanded(child: _searchField()),
      ],
    ),
  );

  /// Where you are on the Folders tab: the library folder, then each
  /// folder down to this one. A tap on one goes there.
  Widget _breadcrumb(ThemeData theme) {
    final root = _folderRoot!;
    final crumbs = [
      root,
      for (final part in p.split(p.relative(_folder!, from: root)))
        if (part != '.') part,
    ];
    final paths = <String>[];
    for (final (i, c) in crumbs.indexed) {
      paths.add(i == 0 ? c : p.join(paths.last, c));
    }
    return SingleChildScrollView(
      key: const Key('breadcrumb'),
      scrollDirection: Axis.horizontal,
      reverse: true, // The folder you are in stays in view.
      child: Row(
        children: [
          // No key of their own: Backspace goes up a folder at a time.
          Tooltip(
            message: KeyHints.tip(context, 'All library folders: up, a folder at a time', ReaderIntent.up),
            child: TextButton(onPressed: () => _openFolder(null, up: true), child: const Text('Folders')),
          ),
          for (final (i, path) in paths.indexed) ...[
            const Icon(Icons.chevron_right, size: 18),
            i == paths.length - 1
                ? Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Text(p.basename(path), style: theme.textTheme.titleLarge),
                  )
                : Tooltip(
                    message: KeyHints.tip(context, 'Up to ${p.basename(path)}, a folder at a time', ReaderIntent.up),
                    child: TextButton(onPressed: () => _upTo(path), child: Text(p.basename(path))),
                  ),
          ],
        ],
      ),
    );
  }

  /// Goes up to [dir], one of the folders above this one, with the folder
  /// on the way back down selected.
  void _upTo(String dir) {
    final from = p.join(dir, p.split(p.relative(_folder!, from: dir)).first);
    _openFolder(dir, root: _folderRoot);
    setState(() => _selected = 'f:$from');
    WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
  }

  /// The files the last scan could not read, and why: `g!` or a tap on
  /// the status line's count. With none, a notice says so.
  void _showFailures(BuildContext context) {
    final failed = ref.read(scanStatusProvider).value?.failed ?? const [];
    if (failed.isEmpty) {
      showNotice(ScaffoldMessenger.of(context), 'The last scan could read every comic');
      return;
    }
    unawaited(
      showDialog<void>(
        context: context,
        builder: (context) => DialogHotkeys(
          child: AlertDialog(
            key: const Key('failuresDialog'),
            title: const Text('Could not read'),
            content: SizedBox(
              width: 520,
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final (path, why) in failed)
                    ListTile(dense: true, title: Text(p.basename(path)), subtitle: Text('$why\n$path')),
                ],
              ),
            ),
            actions: [
              TextButton(autofocus: true, onPressed: () => Navigator.pop(context), child: const Mnemonic('Close')),
            ],
          ),
        ),
      ).whenComplete(() => widget.keysFocus?.requestFocus()),
    );
  }

  static const _bookmarkRowHeight = 76.0;

  /// The Bookmarks tab: every bookmark and mark in the library, book by
  /// book. A tap opens the book there; `e` writes a note, `x` removes.
  Widget _bookmarkRows(BuildContext context) {
    final theme = Theme.of(context);
    if (_items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            _query.isNotEmpty
                ? 'Nothing matches "$_query"${_filter.isActive ? ' with this filter' : ''}.'
                : _filter.isActive
                ? 'No bookmarks match the filter.'
                : 'No bookmarks yet. In the reader, mm or the bookmark button bookmarks the page, '
                      'or the panel in guided view.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyLarge,
          ),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, box) {
        _cols = 1;
        _rowExtent = _bookmarkRowHeight;
        _viewport = box.maxHeight;
        return ListView.builder(
          key: const Key('bookmarksTab'),
          controller: _scroll,
          itemExtent: _bookmarkRowHeight,
          itemCount: _items.length,
          itemBuilder: (context, i) {
            final item = _items[i] as BookmarkItem;
            final m = item.bookmark;
            final selected = item.id == _selected;
            return Container(
              decoration: BoxDecoration(
                border: selected ? Border.all(color: Colors.amber, width: 3) : null,
                borderRadius: BorderRadius.circular(6),
              ),
              margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
              child: ListTile(
                key: Key('bookmarkItem-$i'),
                leading: ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: SizedBox(width: 36, height: 54, child: CoverImage(bookKey: item.book.key, width: 96)),
                ),
                title: Text(item.book.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(
                  [
                    '${m.mark == null ? '' : "Mark '${m.mark}, "}${describePlace(m)}',
                    if (m.note != null) m.note!,
                  ].join('  ·  '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () {
                  setState(() => _selected = item.id);
                  _activate(item);
                },
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.edit_note),
                      tooltip: KeyHints.tip(context, 'Note', ReaderIntent.editBook),
                      onPressed: () => _editNote(item.book, m),
                    ),
                    IconButton(
                      icon: const Icon(Icons.delete_outline),
                      tooltip: KeyHints.tip(context, 'Remove', ReaderIntent.remove),
                      onPressed: () =>
                          _bookmarkChanged(item.book, () => ref.read(libraryStoreProvider).deleteBookmark(m.id)),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _grid(BuildContext context, bool wide) {
    if (_items.isEmpty) {
      final filtered = _filter.isActive;
      final text = _query.isNotEmpty
          ? 'Nothing matches "$_query"${filtered ? ' with this filter' : ''}.'
          : filtered
          ? (tab == LibraryTab.folders && _folder != null
                ? 'No comics in this folder match the filter.'
                : 'No comics match the filter.')
          : tab == LibraryTab.folders
          ? (_folder == null ? 'No library folders yet. A adds one.' : 'No books in this folder any more.')
          : tab == LibraryTab.reading
          ? 'Books you start reading show up here.'
          : tab == LibraryTab.collections && _favourites
          ? 'No favourites yet. * on a comic, in the reader or on its cover here, adds it; so does the star in its details.'
          : tab == LibraryTab.collections
          ? 'No collections yet. Open a book\'s details and add it to one.'
          : 'No books found yet.';
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(text, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodyLarge),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, box) {
        const pad = _coverPad, gap = _coverGap;
        final inner = _inner = box.maxWidth - pad * 2;
        _tellSizer();
        _cols = _columnsIn(inner);
        final itemW = _coverZoom.tileWidth(inner, _cols);
        final extent = itemW * 1.5 + 48;
        _rowExtent = extent + gap;
        _viewport = box.maxHeight;
        return GridZoomArea(
          key: _zoomArea,
          columns: _cols,
          onColumns: (n) {
            _setCoverColumns(n);
            return _columnsIn(_inner);
          },
          builder: (context, physics) => _covers(physics, wide: wide, extent: extent, itemW: itemW),
        );
      },
    );
  }

  /// The grid of covers, [_cols] a row, each [itemW] wide in rows [extent]
  /// high, scrolling with [physics] (null for the usual ones).
  Widget _covers(ScrollPhysics? physics, {required bool wide, required double extent, required double itemW}) {
    final shuffle = _shuffle && _coverTab;
    final sizes = coverPictureSizes(itemW * MediaQuery.devicePixelRatioOf(context), zoomed: _coverTarget != null);
    return GridView.builder(
      key: const Key('grid'),
      controller: _scroll,
      physics: physics,
      padding: const EdgeInsets.all(_coverPad),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: _cols,
        mainAxisExtent: extent,
        mainAxisSpacing: _coverGap,
        crossAxisSpacing: _coverGap,
      ),
      itemCount: _items.length,
      itemBuilder: (context, i) => _cover(_items[i], wide: wide, shuffle: shuffle, sizes: sizes),
    );
  }

  /// One cover of the grid: [item]'s, or with [shuffle] a random page from
  /// it, decoded [sizes] pixels wide.
  Widget _cover(
    LibraryItem item, {
    required bool wide,
    required bool shuffle,
    required ({int cover, int shuffled}) sizes,
  }) {
    // The fingers of a pinch open nothing as they rest or lift.
    bool pinched() => _zoomArea.currentState?.pinched ?? false;
    // A folder or group shuffles too: a random page of a random comic in it.
    final from = !shuffle
        ? null
        : switch (item) {
            BookItem(:final book) => book,
            FolderItem(:final folder) => shuffleBook(item.id, folder.books, _seed),
            GroupItem(:final group) => shuffleBook(item.id, group.books, _seed),
            _ => null,
          };
    return CoverCard(
      item: item,
      marked: item is BookItem && _marked.contains(item.book.key),
      shufflePage: from == null ? null : shufflePage(from.key, from.pageCount, _seed),
      shuffleBook: item is BookItem ? null : from,
      selected: item.id == _selected,
      coverWidth: sizes.cover,
      shuffleSize: sizes.shuffled,
      onTap: () {
        if (!pinched()) _tap(item, wide: wide);
      },
      onLongPress: () {
        if (pinched()) return;
        setState(() {
          _selected = item.id;
          _detail = item is BookItem || item is FolderItem;
        });
      },
    );
  }
}
