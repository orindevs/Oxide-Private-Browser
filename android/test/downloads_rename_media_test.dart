// Made in Love with Pineapple 🍍
// © 2026 Orin Developers
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/download_item.dart';

void main() {
  group('rename name building', () {
    test('keeps extension, trims, drops separators', () {
      expect(renamedDownloadName('clip.mp4', '  My Video  '), 'My Video.mp4');
      expect(renamedDownloadName('clip.mp4', 'a/b\\c'), 'a_b_c.mp4');
      expect(renamedDownloadName('clip.mp4', 'name.mp4'), 'name.mp4');
      expect(renamedDownloadName('README', 'notes'), 'notes');
    });
    test('empty base refused', () {
      expect(renamedDownloadName('clip.mp4', '   '), isNull);
      expect(renamedDownloadName('clip.mp4', '...'), isNull);
    });
    test('base name for dialog', () {
      expect(downloadBaseName('my.clip.mp4'), 'my.clip');
      expect(downloadBaseName('README'), 'README');
    });
  });
  group('media kinds', () {
    test('audio detected as media', () {
      expect(downloadKindFor('song.MP3'), DownloadKind.audio);
      expect(downloadKindIcon(DownloadKind.audio), 'music');
      const item = DownloadItem(
        fileName: 'song.mp3', savedUri: 'content://x/1', url: '',
        viaTor: false, sizeBytes: 10, completedAtMs: 0,
      );
      expect(item.isMedia, isTrue);
      expect(item.copyWith(fileName: 'new.mp3').fileName, 'new.mp3');
      expect(item.copyWith(fileName: 'new.mp3').savedUri, 'content://x/1');
    });
  });
}
