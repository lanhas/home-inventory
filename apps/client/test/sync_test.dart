import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:home_inventory/sync.dart';
import 'package:home_inventory/sync_loop.dart';
import 'package:home_inventory/data/store.dart';

void main() {
  testWidgets('同步失败自动退避，进入后台暂停，返回前台立刻同步', (tester) async {
    var calls = 0;
    final loop = SyncLoop(() async {
      calls++;
      return calls >= 3;
    });
    await loop.request();
    expect(calls, 1);
    await tester.pump(const Duration(seconds: 4));
    expect(calls, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(calls, 2);
    await tester.pump(const Duration(seconds: 9));
    expect(calls, 2);
    await tester.pump(const Duration(seconds: 1));
    expect(calls, 3);
    await tester.pump(const Duration(seconds: 24));
    expect(calls, 3);
    await tester.pump(const Duration(seconds: 1));
    expect(calls, 4);
    loop.pause();
    await tester.pump(const Duration(minutes: 3));
    expect(calls, 4);
    await loop.resume();
    expect(calls, 5);
    loop.close();
  });
  testWidgets('上传期间连续新增，只排队补跑一轮，不并发上传', (tester) async {
    final release = Completer<void>();
    var calls = 0;
    final loop = SyncLoop(() async {
      calls++;
      await release.future;
      return true;
    });
    final first = loop.request();
    await Future.wait([loop.request(), loop.request(), loop.request()]);
    expect(calls, 1);
    release.complete();
    await first;
    await tester.pump(Duration.zero);
    expect(calls, 2);
    loop.close();
    await tester.pump(const Duration(minutes: 2));
    expect(calls, 2);
  });
  test('无效的配对码和其他家庭不会改变本地队列', () async {
    final root = await Directory.systemTemp.createTemp('home-pair-');
    final store = await ItemStore.open(root);
    addTearDown(() async {
      await store.close();
      await root.delete(recursive: true);
    });
    await store.add(
      name: '奶粉',
      category: '食品饮料',
      subcategory: '乳品',
      location: '厨房',
      tags: [],
      purchasedOn: '',
    );
    store.bind('family-1', 'v1');
    final sync = HouseholdSync(store);
    final original = store.pending().single.opId;
    for (final url in [
      'http://127.0.0.1',
      'https://test:x@server.local',
      'https://server.local/path',
      'https://server.local',
    ]) {
      final data = {
        'url': url,
        'pin': '0' * 64,
        'family_id': 'family-2',
        'invite': 'test',
      };
      final text = 'jia1.${base64Url.encode(utf8.encode(jsonEncode(data)))}';
      await expectLater(sync.pair(text, 'iPhone'), throwsA(isA<SyncFailure>()));
    }
    await expectLater(
      sync.pair('invalid', 'iPhone'),
      throwsA(isA<SyncFailure>()),
    );
    expect(store.pending().single.opId, original);
    expect(store.familyId, 'family-1');
  });
}
