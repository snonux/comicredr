import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:comic_analysis/comic_analysis.dart';
import 'package:comic_formats/comic_formats.dart' show PageRegion;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:reader_input/reader_input.dart';

import '../data/progress_store.dart';
import '../timing.dart';
import 'guided.dart';
import 'layout.dart';
import 'page_cache.dart';
import 'page_painters.dart';
import 'reader_notifier.dart';
import 'region.dart';
import 'scroll_speed.dart';

/// How the page is fitted before any zoom.
enum Fit { page, width, height }

/// The open book's fit, for the status line's fit-width button. ReaderView
/// owns the fit and tells it here after each change.
final viewFitProvider = NotifierProvider<ViewFit, Fit>(ViewFit.new);

class ViewFit extends Notifier<Fit> {
  @override
  Fit build() => Fit.page;

  void set(Fit fit) => state = fit;
}

/// The open book on screen: decodes the pages of the current unit through a
/// [PageCache], fits them, and handles zoom and pan. Page turns come from
/// [readerProvider]; view intents arrive through [ReaderViewState.handle].
///
/// Guided view is a camera, not a re-render (design plan section 5): the
/// page stays one image, and an animated transform moves between panels
/// while the rest of the page is dimmed.
///
/// A turned comic (ReaderState.rotation) is the whole view in a
/// [RotatedBox]: everything below lays out, zooms and aims the camera in the
/// turned frame, where the viewport is the screen with its sides swapped for
/// a quarter turn, so guided view, zoom tiles and parts of the page need no
/// rotation maths of their own. Only what comes from the screen (a tapped
/// point) or goes back to it (the transform the touch layer reads) is turned.
///
/// Pages decode at the size they are shown at. Zoomed in past that, by hand
/// or by the guided camera, a sharp tile of just what is on screen is drawn
/// over the page, so memory stays near one screenful however far in the
/// view goes.
class ReaderView extends ConsumerStatefulWidget {
  const ReaderView({super.key});

  @override
  ConsumerState<ReaderView> createState() => ReaderViewState();
}

class ReaderViewState extends ConsumerState<ReaderView> with TickerProviderStateMixin, WidgetsBindingObserver {
  late final _transform = TransformationController()
    ..addListener(_scheduleReport)
    ..addListener(_scheduleTiles);
  late final _camera = AnimationController(vsync: this, duration: const Duration(milliseconds: 220))
    ..addListener(_onCameraTick);

  /// The cue for a quick step held on a page shown whole
  /// (ReaderState.cue): the page zooms out and back in.
  late final _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 450));

  /// The last [ReaderState.cue] seen; null before the first build, so
  /// opening the reader plays nothing.
  int? _seenCue;
  Matrix4Tween? _cameraTween;
  RectTween? _focusTween;

  /// The dimming hole in page coordinates (0..1), or null for no dimming,
  /// and its real shape when the frame is not a rectangle, as points
  /// relative to it (0..1 across it), so it glides with the hole. Its own
  /// listenable, so a glide redraws the dimming and not the whole view at
  /// every frame.
  final _dim = ValueNotifier<({Rect? hole, List<Offset>? shape})>((hole: null, shape: null));

  Rect? get _focus => _dim.value.hole;
  set _focus(Rect? hole) => _dim.value = (hole: hole, shape: _dim.value.shape);

  /// Whether a pan by hand widened the hole ([_lightSeen]) since the camera
  /// last aimed.
  bool _panned = false;

  /// What the camera last aimed at. A change moves the camera; null makes
  /// it cut to its target on the next frame.
  /// The focus is kept as a Rect, compared by value: a balloon's framing is a
  /// new Panel on every build, and comparing those by identity restarted the
  /// glide each frame, so the camera never reached the balloon.
  ({bool guided, int page, Rect? focus, Size viewport, Size content, Trim trim})? _cameraKey;
  PageCache? _cache;
  Object? _cacheBook;
  List<ui.Image> _images = const [];
  List<int> _shownUnit = const [];
  Box? _shownBox;

  /// Runs once a resize or rotation has settled; until then the pages on
  /// screen are stretched to the new size rather than decoded every frame.
  Timer? _resizeTimer;

  /// Sharp tiles over the shown pages, by page number, while zoomed in.
  Map<int, Tile> _tiles = const {};
  Timer? _tileTimer;
  int _tileGeneration = 0;

  /// Auto-trim's cut for each page measured so far in this book.
  final _trims = <int, Trim>{};

  /// Scan clean-up's levels for each page measured so far in this book.
  final _levels = <int, Levels>{};

  /// Whether the pages on screen came from the cache sharpened (`c`).
  bool _shownSharpened = false;

  /// The pages on screen were just swapped for their sharpened (or plain)
  /// selves: the camera stays where it is, though their size in pixels,
  /// and so the fitted size by a hair, changed.
  bool _keepView = false;

  /// The InteractiveViewer's key, bumped for each new page.
  int _viewerGeneration = 0;
  bool _measuring = false;
  int _request = 0;
  Fit _fit = Fit.page;
  Size _viewport = Size.zero;
  Size _content = Size.zero;

  /// Quarter turns clockwise of the frame last laid out (ReaderState.rotation).
  int _turns = 0;

  /// The saved zoom and scroll of the book just opened, applied once its
  /// first page is laid out. Nothing is reported back until then, so the
  /// page loading at identity does not overwrite it.
  ViewSpot? _restore;

  /// Decoded-page budget: a slice of the device's memory and room for a
  /// few pages the size of its largest screen (a tablet's are three times
  /// a phone's), read once.
  static final int _budget = pageBudgetBytes(
    phone: defaultTargetPlatform == TargetPlatform.android,
    memTotal: readMemTotal(),
    screenPixels: _screenPixels(),
  );

  static int? _screenPixels() {
    final sizes = [for (final d in WidgetsBinding.instance.platformDispatcher.displays) d.size];
    if (sizes.isEmpty) return null;
    return sizes.map((s) => (s.width * s.height).round()).reduce(math.max);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // The saved scrolling speed loads now, not on the first key press.
    ref.read(scrollSpeedProvider);
    ref.read(scrollSmoothnessProvider);
  }

  /// The system is short of memory: keep only what is on screen.
  @override
  void didHaveMemoryPressure() => _cache?.shed(_shownUnit.toSet());

  /// In the background the tiles go too, and come back on return; Android
  /// picks the biggest background apps to kill first.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      _cache?.shed(_shownUnit.toSet());
      _clearTiles();
      if (mounted) setState(() {});
    } else if (state == AppLifecycleState.resumed) {
      _scheduleTiles();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _resizeTimer?.cancel();
    _tileTimer?.cancel();
    _clearTiles();
    _disposeImages(_images);
    _cache?.dispose();
    _camera.dispose();
    _dim.dispose();
    _glide.dispose();
    _pulse.dispose();
    _transform.dispose();
    super.dispose();
  }

  void _disposeImages(List<ui.Image> images) {
    for (final i in images) {
      i.dispose();
    }
  }

  void _clearTiles() {
    for (final t in _tiles.values) {
      t.image.dispose();
    }
    _tiles = const {};
    _tileGeneration++; // Tiles still decoding land nowhere.
  }

  /// What each page of a unit of [pages] decodes to fit: the screen in
  /// device pixels, split between the pages side by side, with the side
  /// the fit leaves free unbounded. A 2610 px scan decoded whole is some
  /// 40 MB; fitted to a phone screen it is about 7 MB, and to a laptop
  /// window in fit-page less than that. Guided view starts from the whole
  /// page and zooms with tiles.
  Box _box(bool guided, int pages) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final w = math.max(64, (_viewport.width * dpr / pages).ceil());
    final h = math.max(64, (_viewport.height * dpr).ceil());
    return switch (guided ? Fit.page : _frameFit) {
      Fit.page => (width: w, height: h),
      Fit.width => (width: w, height: 0),
      Fit.height => (width: 0, height: h),
    };
  }

  /// Loads the pages of [s]'s unit, keeping the old ones on screen until the
  /// new ones are decoded, so a page turn never flashes white.
  void _sync(ReaderState s) {
    final book = s.book;
    if (book == null) return;
    if (!identical(book, _cacheBook)) {
      _cache?.dispose();
      _cache = PageCache(
        book.doc,
        budgetBytes: _budget,
        // A sharpened page is at most 24 MB on the phone, 64 MB on the laptop.
        maxSharpenedPixels: defaultTargetPlatform == TargetPlatform.android ? 6 << 20 : 16 << 20,
      );
      _cacheBook = book;
      _shownUnit = const [];
      _trims.clear();
      _levels.clear();
      _restore = ref.read(readerProvider.notifier).takeRestoredView();
      if (_restore case final r?) _fit = Fit.values.asNameMap()[r.fit] ?? _fit;
      _tellFit();
    }
    final unit = s.unit;
    if (_viewport == Size.zero) return;
    final box = _box(s.guided, unit.length);
    final sharpen = s.cleanUp;
    final sameUnit = listEquals(unit, _shownUnit);
    // A new size alone waits for the resize to settle.
    if (sameUnit && sharpen == _shownSharpened && (box == _shownBox || (_resizeTimer?.isActive ?? false))) {
      // Back on the shown pages before another unit's decode landed (`G`
      // then `gg`): that decode must not replace them when it does.
      ++_request;
      return;
    }
    final request = ++_request;
    final cache = _cache!;
    final clock = Stopwatch()..start();
    _decodeAll(cache, unit, box, sharpen).then(
      (images) async {
        timing('page: ${unit.first + 1} decoded', clock);
        if (!mounted || request != _request) {
          _disposeImages(images);
          return;
        }
        // Measured before the swap, so a trimmed page never shows whole
        // first, nor a cleaned-up page yellow.
        final now = ref.read(readerProvider);
        try {
          if (now.trim || now.cleanUp) await _measure(unit, images, trim: now.trim, levels: now.cleanUp);
        } on Object {
          _disposeImages(images);
          rethrow;
        }
        if (!mounted || request != _request) {
          _disposeImages(images);
          return;
        }
        final old = _images;
        // The same pages sharper or smaller after a resize, or sharpened or
        // not (`c`), keep the view.
        final samePages = listEquals(unit, _shownUnit);
        setState(() {
          _clearTiles();
          _images = images;
          _shownUnit = unit;
          _shownBox = box;
          _shownSharpened = sharpen;
          if (samePages) {
            _keepView = true;
          } else {
            _camera.stop();
            _cameraKey = null; // A new page: the camera jumps rather than glides.
            _focus = null;
            _transform.value = Matrix4.identity();
            // A fresh viewer, so a drag's inertia on the page before stops
            // here: it went on moving the new page to the old one's scroll.
            _viewerGeneration++;
          }
        });
        _disposeImages(old);
        final notifier = ref.read(readerProvider.notifier);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          timing('page: ${unit.first + 1} shown', clock);
          notifier.pageShown();
        });
        // The view stayed put, so its sharp tiles come back for the new pages.
        if (samePages) _scheduleTiles();
        // Warm the next two units and the previous one.
        final n = s.pageCount;
        final mode = s.guided ? PageMode.single : s.mode;
        final ahead1 = stepFrom(unit.last, 1, n, mode, coverAlone: s.coverAlone, wide: s.wide);
        final ahead2 = stepFrom(unit.last, 2, n, mode, coverAlone: s.coverAlone, wide: s.wide);
        final behind = stepFrom(unit.first, -1, n, mode, coverAlone: s.coverAlone, wide: s.wide);
        cache.prefetch(
          {
            ...unitAt(ahead1, n, mode, coverAlone: s.coverAlone, wide: s.wide),
            ...unitAt(ahead2, n, mode, coverAlone: s.coverAlone, wide: s.wide),
            ...unitAt(behind, n, mode, coverAlone: s.coverAlone, wide: s.wide),
          },
          box,
          sharpen: sharpen,
        );
      },
      onError: (Object e) {
        if (e is PageCacheClosed || !mounted || request != _request) return;
        ref.read(readerProvider.notifier)
          ..notice('Could not decode page ${unit.first + 1}: $e')
          ..pageShown();
      },
    );
  }

  /// Decodes every page of [unit]; if one fails, the others are disposed
  /// before the error goes on, rather than left to leak.
  static Future<List<ui.Image>> _decodeAll(PageCache cache, List<int> unit, Box box, bool sharpen) async {
    final pending = [for (final p in unit) cache.get(p, box, sharpen: sharpen)];
    final images = <ui.Image>[];
    Object? error;
    StackTrace? trace;
    for (final f in pending) {
      try {
        images.add(await f);
      } on Object catch (e, st) {
        error ??= e;
        trace ??= st;
      }
    }
    if (error == null) return images;
    for (final i in images) {
      i.dispose();
    }
    Error.throwWithStackTrace(error, trace!);
  }

  /// Finds the margins ([trim]) and the levels ([levels]) of [pages] not
  /// measured yet, on one small copy of each decoded page.
  Future<void> _measure(List<int> pages, List<ui.Image> images, {required bool trim, required bool levels}) async {
    final book = _cacheBook;
    for (var k = 0; k < pages.length; k++) {
      final wantTrim = trim && !_trims.containsKey(pages[k]);
      final wantLevels = levels && !_levels.containsKey(pages[k]);
      if (!wantTrim && !wantLevels) continue;
      var t = Trim.full;
      var l = Levels.none;
      try {
        final (rgba, w, h) = await smallCopy(images[k]);
        if (wantTrim) t = findTrim(rgba, w, h);
        if (wantLevels) l = findLevels(rgba, w, h);
      } catch (e) {
        debugPrint('Could not measure page ${pages[k] + 1}: $e');
      }
      // Another book opened meanwhile: its page numbers mean other pages.
      if (!identical(book, _cacheBook)) return;
      if (wantTrim) _trims[pages[k]] = t;
      if (wantLevels) _levels[pages[k]] = l;
    }
  }

  /// `t` or `c` on a page already showing: measure it, then lay it out again.
  void _measureShown(ReaderState s) {
    if (_measuring) return;
    final unit = _shownUnit;
    if ((!s.trim || unit.every(_trims.containsKey)) && (!s.cleanUp || unit.every(_levels.containsKey))) return;
    _measuring = true;
    final clones = [for (final i in _images) i.clone()];
    _measure(unit, clones, trim: s.trim, levels: s.cleanUp).whenComplete(() {
      _disposeImages(clones);
      _measuring = false;
      if (mounted) setState(() {});
    });
  }

  /// The part of shown page [k] (in unit order) to draw.
  Trim _trimOf(ReaderState s, int k) =>
      s.trim && k < _shownUnit.length ? _trims[_shownUnit[k]] ?? Trim.full : Trim.full;

  /// The levels shown page [k] (in unit order) is drawn with.
  Levels _levelsOf(ReaderState s, int k) =>
      s.cleanUp && k < _shownUnit.length ? _levels[_shownUnit[k]] ?? Levels.none : Levels.none;

  /// View intents: zoom, fit and pan. Returns false for anything else.
  bool handle(ReaderCommand c) {
    final guided = ref.read(readerProvider).guided;
    switch (c.intent) {
      case ReaderIntent.fitPage when guided:
      case ReaderIntent.zoomReset when guided:
        _recentre(); // zz re-centres the panel in guided view.
      case ReaderIntent.fitWidth:
        _setFit(Fit.width);
      // Guided view frames panels and has no fit (a flick down there is no
      // reason to leave it).
      case ReaderIntent.toggleFitWidth when guided:
        return true;
      case ReaderIntent.toggleFitWidth:
        _setFit(_fit == Fit.width && _scale <= 1.01 ? Fit.page : Fit.width);
      case ReaderIntent.fitHeight:
        _setFit(Fit.height);
      case ReaderIntent.fitPage:
        _setFit(Fit.page);
      case ReaderIntent.zoomIn:
        _zoom(math.pow(1.25, c.times).toDouble(), at: _unturned(c.at));
      case ReaderIntent.zoomOut:
        _zoom(math.pow(0.8, c.times).toDouble(), at: _unturned(c.at));
      case ReaderIntent.zoomReset:
        _transform.value = _home();
      case ReaderIntent.zoomToggle:
        // A double-tap: back out when zoomed (re-centring the panel in
        // guided view), else about 2.4x on the spot tapped.
        if (_scale > 1.01) return handle(const ReaderCommand(ReaderIntent.zoomReset));
        _zoom(math.pow(1.25, 4).toDouble(), at: _unturned(c.at));
      case ReaderIntent.panDown:
        _pan(Offset(0, _stepShare * _screen.height * c.times), held: c.held);
      case ReaderIntent.panUp:
        _pan(Offset(0, -_stepShare * _screen.height * c.times), held: c.held);
      case ReaderIntent.scrollRight:
        return _panSideways(_stepShare * _screen.width * c.times, guided: guided, held: c.held);
      case ReaderIntent.scrollLeft:
        return _panSideways(-_stepShare * _screen.width * c.times, guided: guided, held: c.held);
      default:
        return false;
    }
    return true;
  }

  void _setFit(Fit fit) {
    setState(() {
      _fit = fit;
      _transform.value = Matrix4.identity();
      _cameraKey = null;
    });
    _scheduleReport();
    _tellFit();
  }

  /// Tells the status line the fit, after the frame: [_sync] runs while
  /// the view builds, when no provider may change.
  void _tellFit() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(viewFitProvider.notifier).set(_fit);
    });
  }

  bool _reportScheduled = false;

  /// Reports after the next layout, when the page size matches the transform
  /// (a page turn or a new fit resets the transform before the new layout).
  void _scheduleReport() {
    if (_reportScheduled) return;
    _reportScheduled = true;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        _reportScheduled = false;
        _reportView();
      })
      ..scheduleFrame();
  }

  /// Tells the reader where zoom and scroll are now, for the saved position.
  /// Guided view's camera follows the panel, so there is nothing to keep.
  void _reportView() {
    if (!mounted || _restore != null || _images.isEmpty || _viewport == Size.zero) return;
    final s = ref.read(readerProvider);
    if (s.book == null || s.guided) return;
    ref.read(readerProvider.notifier).viewChanged(_spot());
  }

  /// Where zoom and scroll are now, for tests.
  @visibleForTesting
  ViewSpot get spot => _spot();

  /// Zoom and the point in the middle of the screen, as fractions of the
  /// laid-out page, which stay true when the window changes size.
  ViewSpot _spot() {
    final zoom = _scale;
    final t = _transform.value.getTranslation();
    final child = _childSize;
    return (
      fit: _fit.name,
      zoom: zoom,
      cx: (_viewport.width / 2 - t.x) / (child.width * zoom),
      cy: (_viewport.height / 2 - t.y) / (child.height * zoom),
    );
  }

  /// The window was resized or the phone rotated from [old]. The page is
  /// fitted to the new size at once, keeping the zoom and the point in the
  /// middle of the screen; guided view's camera re-frames its panel by
  /// itself. The pages decode again at the new size once it settles.
  void _resized(Size old, ReaderState s, {bool keepView = true}) {
    if (keepView &&
        old != Size.zero &&
        _images.isNotEmpty &&
        _restore == null &&
        !s.guided &&
        !_transform.value.isIdentity()) {
      final keep = _spot();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !ref.read(readerProvider).guided) _applyRestore(keep);
      });
    }
    _resizeTimer?.cancel();
    _resizeTimer = Timer(const Duration(milliseconds: 250), () {
      if (mounted) _sync(ref.read(readerProvider));
    });
  }

  /// Puts the saved zoom and scroll back: the saved point in the middle of
  /// the screen, clamped to the page as a drag would be.
  void _applyRestore(ViewSpot r) {
    final child = _childSize;
    final zoom = r.zoom.clamp(1.0, 8.0);
    final m = Matrix4.diagonal3Values(zoom, zoom, 1)
      ..setTranslationRaw(
        _viewport.width / 2 - r.cx * child.width * zoom,
        _viewport.height / 2 - r.cy * child.height * zoom,
        0,
      );
    _transform.value = _clamped(m);
  }

  void _recentre() => setState(() => _cameraKey = null);

  /// Points the camera at the focused panel, or the part of the page picked
  /// by hand ([ReaderState.region]), or back at the whole page, once the
  /// frame is laid out. Within a page the camera glides; onto a new page,
  /// or when the system asks for reduced motion, it cuts.
  void _aimCamera(ReaderState s) {
    final trim = _trimOf(s, 0);
    final origin = _origin(s.guided);
    // What to frame, in the child's coordinates, and the dimming hole, as
    // fractions of the shown pages.
    Rect? rect, focus;
    List<double>? outline;
    if (s.region case final r?) {
      for (final p in _pageRects(s)) {
        if (p.page != r.page) continue;
        // Parts are of the page as it is seen, turned or not.
        final part = unturnRect(partRect(r.split, r.part), _turns);
        rect = Rect.fromLTWH(
          p.rect.left + part.left * p.rect.width,
          p.rect.top + part.top * p.rect.height,
          part.width * p.rect.width,
          part.height * p.rect.height,
        );
        focus = Rect.fromLTWH(
          (rect.left - origin.dx) / _content.width,
          (rect.top - origin.dy) / _content.height,
          rect.width / _content.width,
          rect.height / _content.height,
        );
      }
    } else if (s.focus case final f?) {
      (:focus, :rect) = _panelRects(f, trim, origin);
      outline = s.focusOutline;
    }
    final key = (guided: s.guided, page: s.page, focus: focus, viewport: _viewport, content: _content, trim: trim);
    final last = _cameraKey;
    final keep = _keepView;
    _keepView = false;
    if (key == last) return;
    // Outside guided view the camera has nothing to frame unless a part of
    // the page was picked: a resize keeps the reader's own zoom and scroll
    // (_resized). Pages just swapped for their sharpened selves keep the
    // camera in guided view too.
    final kept =
        keep && (last?.guided, last?.page, last?.focus, last?.trim) == (key.guided, key.page, key.focus, key.trim);
    if (last != null &&
        (kept ||
            (!key.guided && !last.guided && key.focus == null && last.focus == null) &&
                last.page == key.page &&
                last.trim == key.trim)) {
      _cameraKey = key;
      return;
    }
    final glide =
        last != null &&
        last.page == key.page &&
        last.viewport == key.viewport &&
        !MediaQuery.disableAnimationsOf(context);
    _cameraKey = key;
    _panned = false;
    final target = rect == null ? _home() : _cameraAt(rect);
    Rect? hole;
    List<Offset>? shape;
    if (rect != null && focus != null) {
      hole = focus;
      // The outline goes into the trimmed page's coordinates too.
      shape = holeShape(hole, switch (outline) {
        null => null,
        final o => [
          for (final (k, v) in o.indexed) k.isEven ? (v - trim.left) / trim.width : (v - trim.top) / trim.height,
        ],
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // The sharp tile for where the camera is going starts decoding now,
      // so it is ready about when the glide ends.
      _updateTiles(target);
      if (glide) {
        _cameraTween = Matrix4Tween(begin: _transform.value.clone(), end: target);
        _focusTween = RectTween(
          begin: _focus ?? const Rect.fromLTWH(0, 0, 1, 1),
          end: hole ?? const Rect.fromLTWH(0, 0, 1, 1),
        );
        _dim.value = (hole: _focus, shape: shape);
        _camera.forward(from: 0);
      } else {
        _camera.stop();
        _transform.value = target;
        _dim.value = (hole: hole, shape: shape);
      }
    });
  }

  void _onCameraTick() {
    final t = Curves.easeInOut.transform(_camera.value);
    _transform.value = _cameraTween!.lerp(t);
    final hole = _focusTween!.lerp(t);
    // A hole the size of the page means the camera is heading home.
    _focus = _camera.isCompleted && hole == const Rect.fromLTWH(0, 0, 1, 1) ? null : hole;
  }

  double get _scale => _transform.value.getMaxScaleOnAxis();

  /// A drag's friction in guided view: a flick at 2000 px/s glides on
  /// about 3 px for some 7 ms.
  static const _noInertia = 1e-300;

  /// One key pan, as a share of the screen: the speed picked in Settings.
  double get _stepShare => ref.read(scrollSpeedProvider).step;

  /// Zoom and pan as they are now, for the touch layer to tell a swipe that
  /// panned the page from one that could not move it. On a turned comic the
  /// pan is turned back to the screen's directions, so a sideways drag is
  /// still told by x.
  Matrix4 get transform {
    final m = _transform.value.clone();
    if (_turns == 0) return m;
    final t = m.getTranslation();
    final (x, y) = switch (_turns) {
      1 => (-t.y, t.x),
      2 => (-t.x, -t.y),
      _ => (t.y, -t.x),
    };
    return m..setTranslationRaw(x, y, 0);
  }

  /// A point on the screen (as the touch layer reports it) in the turned
  /// frame the page is laid out in.
  math.Point<double>? _unturned(math.Point<double>? at) {
    if (at == null || _turns == 0) return at;
    final v = _viewport; // The frame; the screen is v with its sides swapped for odd turns.
    return switch (_turns) {
      1 => math.Point(at.y, v.height - at.x),
      2 => math.Point(v.width - at.x, v.height - at.y),
      _ => math.Point(v.width - at.y, at.x),
    };
  }

  /// Zooms by [factor] keeping the point [at] still, or the middle of the
  /// viewport when a key asked.
  void _zoom(double factor, {math.Point<double>? at}) {
    final s = (_scale * factor).clamp(1.0, 8.0);
    final f = s / _scale;
    final c = at != null ? Offset(at.x, at.y) : _viewport.center(Offset.zero);
    final m = Matrix4.translationValues(c.dx, c.dy, 0)
      ..multiply(Matrix4.diagonal3Values(f, f, 1))
      ..multiply(Matrix4.translationValues(-c.dx, -c.dy, 0))
      ..multiply(_transform.value);
    _transform.value = _clamped(m);
  }

  /// The distance a key glide still has to go, in the frame's coordinates
  /// (the way the content moves), how fast it moves now (pixels a second),
  /// and the transform it last set: anything else moving the page (a drag,
  /// a page turn, the camera) ends the glide.
  Offset _glideLeft = Offset.zero;
  Offset _glideVelocity = Offset.zero;
  Matrix4? _glideSet;
  Duration _glideTime = Duration.zero;
  late final _glide = createTicker(_onGlideTick);

  /// Left or Right: pans a page zoomed in outside guided view and page
  /// parts. False (so the key steps as before) when the page is not zoomed,
  /// or it is already at that edge and the key was pressed afresh: a held
  /// key stops at the edge rather than running on through the pages.
  bool _panSideways(double dx, {required bool guided, required bool held}) {
    final s = ref.read(readerProvider);
    if (guided || s.parts != null || s.region != null || _scale <= 1.01) return false;
    return _pan(Offset(dx, 0), held: held) || held;
  }

  /// Moves the view by [d] on the screen (right and down positive),
  /// whichever way the comic is turned: a short glide, which a held key
  /// keeps going, or a jump with reduced motion. Returns whether the page
  /// can move that way at all.
  bool _pan(Offset d, {bool held = false}) {
    // The content moves the other way, turned into the frame's coordinates.
    final move = switch (_turns) {
      1 => Offset(-d.dy, d.dx),
      2 => d,
      3 => Offset(d.dy, -d.dx),
      _ => -d,
    };
    final now = _transform.value;
    if (_glide.isActive && now != _glideSet) _stopGlide();
    final t = now.getTranslation();
    final left = _glide.isActive ? _glideLeft : Offset.zero;
    // How far the page can go from where the glide is headed.
    final to = _clamped(
      Matrix4.translationValues(t.x + left.dx + move.dx, t.y + left.dy + move.dy, 0)
        ..multiply(Matrix4.diagonal3Values(_scale, _scale, 1)),
    ).getTranslation();
    final end = _onPages(Offset(t.x, t.y), Offset(to.x, to.y));
    final want = end - Offset(t.x, t.y);
    if ((want - left).distance < 0.5) return false;
    if (MediaQuery.disableAnimationsOf(context)) {
      _stopGlide();
      _moveBy(want);
      return true;
    }
    // A held key's repeats keep adding steps; the glide stays only so far
    // ahead of the page (the spring's lag at that pace) that it moves a step
    // every heldStepSeconds however smooth it is. Presses each go their
    // whole way.
    final cap = move.distance * 2 / (heldStepSeconds * ref.read(scrollSmoothnessProvider).stiffness);
    _glideLeft = held && want.distance > cap ? want * (cap / want.distance) : want;
    if (!_glide.isActive) {
      _glideTime = Duration.zero;
      _glideVelocity = Offset.zero;
      _glideSet = now;
      _glide.start();
    }
    return true;
  }

  /// Where a key pan to [to] may go from [from]: the pages' own edges, not
  /// the dark margin beside a tall page, and not at all along a side the
  /// pages fit on screen, so Right on such a page turns it. Guided view looks
  /// where its panel is.
  Offset _onPages(Offset from, Offset to) {
    final s = ref.read(readerProvider);
    final rects = _pageRects(s);
    if (s.guided || rects.isEmpty) return to;
    final pages = rects.map((r) => r.rect).reduce((a, b) => a.expandToInclude(b));
    final scale = _scale;
    // Only ever towards an edge the page has not passed: a page dragged
    // into the margin stays there rather than snapping back sideways.
    double axis(double to, double from, double start, double end, double view) {
      final lo = view - end * scale, hi = -start * scale;
      if (to == from || lo > hi) return from;
      return to > from ? math.min(to, math.max(hi, from)) : math.max(to, math.min(lo, from));
    }

    return Offset(
      axis(to.dx, from.dx, pages.left, pages.right, _viewport.width),
      axis(to.dy, from.dy, pages.top, pages.bottom, _viewport.height),
    );
  }

  void _onGlideTick(Duration elapsed) {
    if (_transform.value != _glideSet && _glideSet != null) return _stopGlide();
    final dt = math.min((elapsed - _glideTime).inMicroseconds / 1e6, 0.1);
    _glideTime = elapsed;
    // A critically damped spring pulls the page the rest of the way: it
    // speeds up gently, slows down gently and never overshoots. Small steps
    // keep it steady when frames come unevenly.
    final w = ref.read(scrollSmoothnessProvider).stiffness;
    var moved = Offset.zero;
    var left = _glideLeft, v = _glideVelocity;
    for (var t = 0.0; t < dt; t += 1 / 480) {
      final h = math.min(1 / 480, dt - t);
      v += (left * (w * w) - v * (2 * w)) * h;
      final m = v * h;
      moved += m;
      left -= m;
    }
    final done = left.distance < 0.5 && v.distance < 30;
    if (done) moved += left;
    _glideLeft = done ? Offset.zero : left;
    _glideVelocity = v;
    _moveBy(moved);
    _glideSet = _transform.value;
    if (done) _stopGlide();
  }

  void _stopGlide() {
    _glide.stop();
    _glideLeft = Offset.zero;
    _glideVelocity = Offset.zero;
    _glideSet = null;
  }

  void _moveBy(Offset move) {
    final m = Matrix4.translationValues(move.dx, move.dy, 0)..multiply(_transform.value);
    _transform.value = _inSight(_clamped(m));
    _lightSeen();
  }

  /// After a pan by hand (a key or a drag) in guided view or a page part,
  /// widens the dimming hole to take in everything now on screen, so what
  /// the reader moved to look at is not left dark. The rest of the page
  /// stays dim; the next step aims the camera, and the hole with it, at
  /// its panel or part again.
  void _lightSeen() {
    final focus = _focus;
    if (focus == null || _camera.isAnimating || _content.isEmpty) return;
    final origin = _origin(ref.read(readerProvider).guided);
    final t = _transform.value.getTranslation();
    final scale = _scale;
    // The screen, as fractions of the shown pages.
    final seen = Rect.fromLTWH(
      (-t.x / scale - origin.dx) / _content.width,
      (-t.y / scale - origin.dy) / _content.height,
      _viewport.width / scale / _content.width,
      _viewport.height / scale / _content.height,
    ).intersect(const Rect.fromLTWH(0, 0, 1, 1));
    if (seen.width <= 0 || seen.height <= 0) return;
    final hole = focus.expandToInclude(seen);
    if (hole == focus) return;
    final all = hole.left <= 0 && hole.top <= 0 && hole.right >= 1 && hole.bottom >= 1;
    _panned = true;
    // A traced outline is the panel's; the wider hole is a plain rectangle.
    _dim.value = (hole: all ? null : hole, shape: null);
    _scheduleTiles();
  }

  /// Keeps the zoomed content covering the viewport, as dragging does.
  /// Guided view is free to look past the page edge around a panel.
  Matrix4 _clamped(Matrix4 m) {
    if (ref.read(readerProvider).guided) return m;
    final s = m.getMaxScaleOnAxis();
    final child = _childSize;
    final t = m.getTranslation();
    final tx = t.x.clamp(math.min(0.0, _viewport.width - child.width * s), 0.0).toDouble();
    final ty = t.y.clamp(math.min(0.0, _viewport.height - child.height * s), 0.0).toDouble();
    return Matrix4.diagonal3Values(s, s, 1)..setTranslationRaw(tx, ty, 0);
  }

  /// Keeps a quarter of the page on screen (of the screen, where the page
  /// is bigger) as a hand moves it in guided view, which has no edges to
  /// stop at: a drag or two could leave nothing but black.
  Matrix4 _inSight(Matrix4 m) {
    if (_content.isEmpty || _viewport.isEmpty) return m;
    final s = m.getMaxScaleOnAxis();
    final origin = _origin(ref.read(readerProvider).guided);
    final t = m.getTranslation();
    double kept(double t, double origin, double content, double viewport) {
      final least = math.min(content * s, viewport) / 4;
      return t.clamp(least - (origin + content) * s, viewport - least - origin * s).toDouble();
    }

    final x = kept(t.x, origin.dx, _content.width, _viewport.width);
    final y = kept(t.y, origin.dy, _content.height, _viewport.height);
    return x == t.x && y == t.y ? m : (Matrix4.diagonal3Values(s, s, 1)..setTranslationRaw(x, y, 0));
  }

  /// Asks for tiles once the view has been still for a moment, so a pinch
  /// or a camera glide decodes once, where it stops.
  void _scheduleTiles() {
    _tileTimer?.cancel();
    _tileTimer = Timer(const Duration(milliseconds: 150), () {
      if (mounted) _updateTiles();
    });
  }

  /// Where each shown page sits in the zoomable child, in display order.
  List<_ShownPage> _pageRects(ReaderState s) {
    final origin = _origin(s.guided);
    final top = origin.dy;
    var x = origin.dx;
    final h = _content.height;
    final out = <_ShownPage>[];
    final order = [for (var k = 0; k < _images.length && k < _shownUnit.length; k++) k];
    for (final k in s.rightToLeft ? order.reversed : order) {
      final image = _images[k], trim = _trimOf(s, k);
      final w = image.width * trim.width * h / (image.height * trim.height);
      out.add((page: _shownUnit[k], rect: Rect.fromLTWH(x, top, w, h), image: image, trim: trim));
      x += w;
    }
    return out;
  }

  /// Keeps a sharp tile over each page the view at [at] (now, by default)
  /// magnifies past its decoded size: what is on screen plus a margin for
  /// small pans, at screen resolution. In guided view only the panel in
  /// focus, since the rest is dimmed and the camera does not pan. Zoomed
  /// back out, the tiles go.
  void _updateTiles([Matrix4? at]) {
    final cache = _cache;
    if (cache == null || _images.isEmpty || _viewport == Size.zero || _content.isEmpty) return;
    final s = ref.read(readerProvider);
    final m = at ?? _transform.value;
    final focus = s.guided ? (_panned ? _focus : _cameraKey?.focus) : null;
    final keep = <int, Tile>{};
    final wanted = <_TileWish>[];
    for (final p in _pageRects(s)) {
      final wish = _wishFor(p, m, focus, cache, s);
      if (wish == null) continue;
      final have = _tiles[p.page];
      if (have != null &&
          _covers(have.region, wish.visible) &&
          have.image.width / have.region.width >= wish.fullWidth * 0.85) {
        keep[p.page] = have;
        continue;
      }
      wanted.add(wish);
      if (have != null) keep[p.page] = have; // Blurry beats nothing until the new one lands.
    }
    for (final e in _tiles.entries) {
      if (!keep.containsKey(e.key)) e.value.image.dispose();
    }
    if (_tiles.length != keep.length) setState(() => _tiles = keep);
    _tiles = keep;
    final generation = ++_tileGeneration;
    if (wanted.isEmpty) _warmNextTile(cache, s);
    for (final w in wanted) {
      cache
          .tile(w.page, w.fullWidth.ceil(), w.region, sharpen: s.cleanUp)
          .then(
            (tile) {
              if (!mounted ||
                  generation != _tileGeneration ||
                  !identical(cache, _cache) ||
                  !_shownUnit.contains(w.page)) {
                tile.image.dispose();
                return;
              }
              final old = _tiles[w.page];
              setState(() => _tiles = {..._tiles, w.page: tile});
              old?.image.dispose();
              _warmNextTile(cache, ref.read(readerProvider));
            },
            onError: (Object e) {
              if (e is! PageCacheClosed) debugPrint('Could not decode a sharp tile of page ${w.page + 1}: $e');
            },
          );
    }
  }

  /// The tile that makes the shown page [p] sharp with the view at [m], in
  /// guided view on the panel [focus] only; null when the view shows none
  /// of the page, or no more than its decoded pixels hold already.
  _TileWish? _wishFor(_ShownPage p, Matrix4 m, Rect? focus, PageCache cache, ReaderState s) {
    final scale = m.getMaxScaleOnAxis();
    final t = m.getTranslation();
    // The screen, in the child's coordinates.
    final seen = Rect.fromLTWH(-t.x / scale, -t.y / scale, _viewport.width / scale, _viewport.height / scale);
    var margin = Rect.fromLTRB(
      seen.left - seen.width * 0.1,
      seen.top - seen.height * 0.1,
      seen.right + seen.width * 0.1,
      seen.bottom + seen.height * 0.1,
    );
    if (focus != null) {
      // The panel, and a sliver around it for its border.
      final panel = Rect.fromLTWH(
        p.rect.left + focus.left * p.rect.width,
        p.rect.top + focus.top * p.rect.height,
        focus.width * p.rect.width,
        focus.height * p.rect.height,
      ).inflate(p.rect.shortestSide * 0.02);
      margin = margin.intersect(panel);
    }
    final visible = seen.intersect(margin).intersect(p.rect);
    if (visible.width <= 0 || visible.height <= 0) return null;
    // Pixels across the whole page, as the screen shows it now, but no
    // more than a stored image has, or twice that enlarged by clean-up.
    final fullWidth = math.min(
      p.rect.width * scale * MediaQuery.devicePixelRatioOf(context) / p.trim.width,
      (cache.storedWidth(p.page) ?? double.infinity) * (s.cleanUp ? PageCache.maxUpscale : 1),
    );
    if (fullWidth <= p.image.width * 1.2) return null;
    PageRegion toPage(Rect r) => (
      left: p.trim.left + (r.left - p.rect.left) / p.rect.width * p.trim.width,
      top: p.trim.top + (r.top - p.rect.top) / p.rect.height * p.trim.height,
      width: r.width / p.rect.width * p.trim.width,
      height: r.height / p.rect.height * p.trim.height,
    );
    return (
      page: p.page,
      fullWidth: math.min(fullWidth, 1 << 14).toDouble(),
      region: toPage(margin.intersect(p.rect)),
      visible: toPage(visible),
    );
  }

  /// In guided view, decodes the sharp tile of the panel after this one
  /// ahead, now that this one's is up, so the next step glides to a sharp
  /// panel rather than a blurred one: a tile takes a decode of the whole
  /// page at its full size, some tenths of a second for a big scan on a
  /// phone. Not in balloon mode, whose next step is mostly in this panel.
  void _warmNextTile(PageCache cache, ReaderState s) {
    if (!mounted || !s.guided || s.balloons || s.region != null || _panned || s.panel >= pageEnd) return;
    final stops = s.stopsOn(s.page), next = s.panelIndex + 1;
    if (next >= stops.length) return;
    final (:focus, :rect) = _panelRects(stops[next], _trimOf(s, 0), _origin(true));
    for (final p in _pageRects(s)) {
      final wish = p.page == s.page ? _wishFor(p, _cameraAt(rect), focus, cache, s) : null;
      if (wish != null) cache.prefetchTile(wish.page, wish.fullWidth.ceil(), wish.region, sharpen: s.cleanUp);
    }
  }

  /// Where panel [f] is: [focus] as fractions of the page as it is shown,
  /// [trim] cut off it, and [rect] in the child's coordinates, the page's
  /// corner at [origin].
  ({Rect focus, Rect rect}) _panelRects(Panel f, Trim trim, Offset origin) {
    // Panels are found on the whole page; the page on screen may be trimmed.
    final focus = Rect.fromLTWH(
      (f.x - trim.left) / trim.width,
      (f.y - trim.top) / trim.height,
      f.w / trim.width,
      f.h / trim.height,
    );
    return (
      focus: focus,
      rect: Rect.fromLTWH(
        origin.dx + focus.left * _content.width,
        origin.dy + focus.top * _content.height,
        focus.width * _content.width,
        focus.height * _content.height,
      ),
    );
  }

  /// The view with the camera on [rect].
  Matrix4 _cameraAt(Rect rect) {
    final cam = cameraOn(rect, _viewport);
    return Matrix4.identity()
      ..setTranslationRaw(cam.offset.dx, cam.offset.dy, 0)
      ..scaleByDouble(cam.scale, cam.scale, 1, 1);
  }

  /// The sharp tiles drawn now, by page number, for tests.
  @visibleForTesting
  Map<int, Tile> get tiles => _tiles;

  static bool _covers(PageRegion outer, PageRegion inner) {
    const slack = 1e-3;
    return outer.left <= inner.left + slack &&
        outer.top <= inner.top + slack &&
        outer.left + outer.width >= inner.left + inner.width - slack &&
        outer.top + outer.height >= inner.top + inner.height - slack;
  }

  /// The screen: the frame with its sides swapped on a quarter turn.
  Size get _screen => _turns.isOdd ? _viewport.flipped : _viewport;

  /// The fit in the turned frame: fitting a comic turned a quarter to the
  /// screen's width fits it to the frame's height.
  Fit get _frameFit => !_turns.isOdd
      ? _fit
      : switch (_fit) {
          Fit.width => Fit.height,
          Fit.height => Fit.width,
          Fit.page => Fit.page,
        };

  /// Where the page sits in the zoomable child when it is smaller than the
  /// screen: fitted to the width, at the top of the screen, else centred.
  Alignment _alignment(bool guided) => guided || _fit != Fit.width
      ? Alignment.center
      : switch (_turns) {
          1 => Alignment.centerLeft,
          2 => Alignment.bottomCenter,
          3 => Alignment.centerRight,
          _ => Alignment.topCenter,
        };

  /// The top-left corner of the laid-out pages in the zoomable child.
  Offset _origin(bool guided) {
    final child = _childSize;
    return _alignment(guided).alongOffset(Offset(child.width - _content.width, child.height - _content.height));
  }

  /// The view a new page, a new fit or a reset starts from: the page's top
  /// left as the screen shows it, which on a turned comic is another corner
  /// of the frame. Upright, no transform at all.
  Matrix4 _home() {
    final child = _childSize;
    final dx = math.min(0.0, _viewport.width - child.width), dy = math.min(0.0, _viewport.height - child.height);
    final (x, y) = switch (_turns) {
      1 => (0.0, dy),
      2 => (dx, dy),
      3 => (dx, 0.0),
      _ => (0.0, 0.0),
    };
    return Matrix4.translationValues(x, y, 0);
  }

  Size get _childSize => Size(math.max(_content.width, _viewport.width), math.max(_content.height, _viewport.height));

  /// Natural size of the unit laid side by side at a common height, then
  /// fitted to the viewport. Guided view always starts from the whole page.
  Size _fitted(List<Size> pages, {required bool guided}) {
    if (pages.isEmpty) return Size.zero;
    final h = pages.map((p) => p.height).reduce(math.max);
    final w = pages.fold<double>(0, (sum, p) => sum + p.width * h / p.height);
    final scale = switch (guided ? Fit.page : _frameFit) {
      Fit.page => math.min(_viewport.width / w, _viewport.height / h),
      Fit.width => _viewport.width / w,
      Fit.height => _viewport.height / h,
    };
    return Size(w * scale, h * scale);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(readerProvider);
    final still = MediaQuery.disableAnimationsOf(context);
    ref.read(readerProvider.notifier).reduceMotion = still;
    if (s.cue != _seenCue) {
      // Reduced motion: the status line's hint alone.
      if (_seenCue != null && s.cue > _seenCue! && !still) _pulse.forward(from: 0);
      // Held whole, also where the swipe itself had dragged the page aside.
      _cameraKey = null;
      _seenCue = s.cue;
    }
    final view = LayoutBuilder(
      builder: (context, constraints) {
        final turned = _turns != s.rotation;
        if (turned) {
          // A new turn starts the view over, from the page's top left as
          // the screen now shows it, or from the panel in guided view.
          _turns = s.rotation;
          _cameraKey = null;
        }
        final viewport = constraints.biggest;
        if (viewport != _viewport) {
          // Measured against the old size and layout, before they change.
          _resized(_viewport, s, keepView: !turned);
          _viewport = viewport;
        }
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _sync(ref.read(readerProvider));
        });
        if (_images.isEmpty) return const Center(child: CircularProgressIndicator());
        if (s.trim || s.cleanUp) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _measureShown(ref.read(readerProvider));
          });
        }
        final shown = [
          for (var k = 0; k < _images.length; k++) (image: _images[k], trim: _trimOf(s, k), levels: _levelsOf(s, k)),
        ];
        final sizes = [for (final p in shown) Size(p.image.width * p.trim.width, p.image.height * p.trim.height)];
        _content = _fitted(sizes, guided: s.guided);
        _aimCamera(s);
        if (_restore case final r? when _shownUnit.contains(s.page)) {
          // After the camera's own post-frame cut, which resets the view.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || !identical(_restore, r)) return;
            _restore = null;
            if (!ref.read(readerProvider).guided) _applyRestore(r);
          });
        }
        final ordered = s.rightToLeft ? shown.reversed.toList() : shown;
        final h = _content.height;
        final numbers = s.rightToLeft ? _shownUnit.reversed.toList() : _shownUnit;
        Widget pages = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (k, p) in ordered.indexed)
              Semantics(
                // Its own node, so the page's label is not merged into the
                // status line's.
                container: true,
                image: true,
                label: k < numbers.length ? 'Page ${numbers[k] + 1} of ${s.pageCount}' : null,
                child: CustomPaint(
                  key: const Key('page-image'),
                  size: Size(p.image.width * p.trim.width * h / (p.image.height * p.trim.height), h),
                  painter: PagePainter(p.image, p.trim, p.levels, k < numbers.length ? _tiles[numbers[k]] : null),
                ),
              ),
          ],
        );
        pages = ValueListenableBuilder(
          valueListenable: _dim,
          // On its own layer, so the dimming can move without the page under
          // it being drawn again.
          child: RepaintBoundary(child: pages),
          builder: (context, dim, page) => Stack(
            children: [
              page!,
              if (dim.hole case final hole?)
                Positioned.fill(
                  child: CustomPaint(key: const Key('guided-dim'), painter: DimPainter(hole, dim.shape)),
                ),
            ],
          ),
        );
        pages = AnimatedBuilder(
          animation: _pulse,
          child: pages,
          // Out to 88% and back, easing at both ends.
          builder: (context, child) => _pulse.isAnimating
              ? Transform.scale(scale: 1 - 0.12 * math.sin(math.pi * _pulse.value), child: child)
              : child!,
        );
        if (s.night) {
          pages = ColorFiltered(colorFilter: const ColorFilter.matrix(nightMatrix), child: pages);
        }
        final child = _childSize;
        return InteractiveViewer(
          key: ValueKey(_viewerGeneration),
          transformationController: _transform,
          constrained: false,
          minScale: s.guided ? 0.5 : 1,
          // One finger pans, in guided view too (snonux, 2026-10-10: on a
          // phone two fingers to scroll was one too many); there a flick is
          // the swipe to the next panel (ReaderTouch). Guided view's drags
          // have next to no inertia, which would fight the camera's glide.
          interactionEndFrictionCoefficient: s.guided ? _noInertia : 0.0000135,
          // A drag lights what it brings on screen, as a key pan does.
          onInteractionUpdate: (d) {
            if (s.guided) _transform.value = _inSight(_transform.value);
            if (d.pointerCount == 1) _lightSeen();
          },
          maxScale: 8,
          boundaryMargin: s.guided ? const EdgeInsets.all(double.infinity) : EdgeInsets.zero,
          child: SizedBox(
            width: child.width,
            height: child.height,
            child: Align(alignment: _alignment(s.guided), child: pages),
          ),
        );
      },
    );
    // Upright or turned, the view is laid out in its own frame (see the class).
    return RotatedBox(quarterTurns: s.rotation, child: view);
  }
}

/// A page on screen and where it sits in the zoomable child.
typedef _ShownPage = ({int page, Rect rect, ui.Image image, Trim trim});

/// A sharp tile to decode: [region] of [page] at the scale the whole page
/// has [fullWidth] pixels across; [visible] is the part of it on screen.
typedef _TileWish = ({int page, double fullWidth, PageRegion region, PageRegion visible});
