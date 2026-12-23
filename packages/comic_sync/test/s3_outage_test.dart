import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:comic_sync/comic_sync.dart';
import 'package:test/test.dart';

void main() {
  late HttpServer server;
  late S3Store store;
  var status = 502;
  var xml = false;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      await request.drain<void>();
      request.response.statusCode = status;
      request.response.headers.contentType = xml ? ContentType('application', 'xml') : ContentType.html;
      request.response.write(
        xml
            ? '<Error><Code>ServiceUnavailable</Code><Message>Try later</Message></Error>'
            : '<html><body>Bad Gateway</body></html>',
      );
      await request.response.close();
    });
    store = S3Store(
      S3Config(
        endpoint: Uri.parse('http://127.0.0.1:${server.port}'),
        bucket: 'comics',
        accessKey: 'test',
        secretKey: 'test',
      ),
    );
  });
  tearDown(() async {
    store.close();
    await server.close(force: true);
  });

  for (final code in [500, 502, 503, 504]) {
    test('HTTP $code pauses sync for listings, reads, writes and removals', () async {
      status = code;
      for (final asXml in [false, true]) {
        xml = asXml;
        final unavailable = isA<RemoteException>().having((e) => e.failure, 'failure', RemoteFailure.unreachable);
        await expectLater(store.list('Comics/').toList(), throwsA(unavailable));
        await expectLater(store.head('comic.cbz'), throwsA(unavailable));
        await expectLater(store.get('comic.cbz'), throwsA(unavailable));
        await expectLater(store.put('sidecar.crdb', Stream.value(Uint8List(1)), size: 1), throwsA(unavailable));
        await expectLater(store.delete('sidecar.crdb'), throwsA(unavailable));
      }
    });
  }

  test('a server that goes quiet in the middle of a transfer is given up on', () async {
    final quiet = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final held = <Socket>[];
    quiet.listen((s) {
      held.add(s);
      var answered = false;
      // Half of the comic, then nothing; what is sent here is not read to
      // the end either.
      late final StreamSubscription<Uint8List> sub;
      sub = s.listen((data) {
        if (answered) return;
        answered = true;
        if (String.fromCharCodes(data).startsWith('GET')) {
          s.write('HTTP/1.1 200 OK\r\nContent-Length: 1000\r\nETag: "e"\r\n\r\n${'x' * 500}');
        } else {
          sub.pause();
        }
      }, onError: (_) {});
    });
    final slow = S3Store(
      S3Config(
        endpoint: Uri.parse('http://127.0.0.1:${quiet.port}'),
        bucket: 'comics',
        accessKey: 'test',
        secretKey: 'test',
        region: 'garage',
      ),
      callTimeout: const Duration(milliseconds: 300),
      stalledUpload: const Duration(milliseconds: 300),
    );
    addTearDown(() async {
      slow.close();
      for (final s in held) {
        s.destroy();
      }
      await quiet.close();
    });
    final unreachable = isA<RemoteException>().having((e) => e.failure, 'failure', RemoteFailure.unreachable);
    final tmp = Directory.systemTemp.createTempSync('s3_outage_test');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final sink = File('${tmp.path}/comic.cbz').openWrite();
    addTearDown(sink.close);
    await expectLater(slow.get('comic.cbz'), throwsA(unreachable));
    await expectLater(slow.download('comic.cbz', sink), throwsA(unreachable));
    final big = Uint8List(1 << 20);
    await expectLater(
      slow.put('comic.cbz', Stream.fromIterable([for (var i = 0; i < 4; i++) big]), size: 4 << 20),
      throwsA(unreachable),
    );
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('HTTP 403 remains a key refusal', () async {
    status = 403;
    xml = true;
    await expectLater(
      store.head('comic.cbz'),
      throwsA(isA<RemoteException>().having((e) => e.failure, 'failure', RemoteFailure.denied)),
    );
  });
}
