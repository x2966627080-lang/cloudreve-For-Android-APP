import 'package:flutter_test/flutter_test.dart';

import 'package:cloudpavilion/util/LocalAudioFilter.dart';

void main() {
  group('LocalAudioFilter', () {
    test('按文件后缀识别 OGG（大小写不敏感）', () {
      expect(LocalAudioFilter.isOggName('song.ogg'), isTrue);
      expect(LocalAudioFilter.isOggName('SONG.OGG'), isTrue);
      expect(LocalAudioFilter.isOggName('track.oga'), isTrue);
      expect(LocalAudioFilter.isOggName('voice.OGX'), isTrue);
      expect(LocalAudioFilter.isOggName('带空格 的歌.ogg'), isTrue);
    });

    test('非 OGG 后缀不误伤', () {
      expect(LocalAudioFilter.isOggName('song.mp3'), isFalse);
      expect(LocalAudioFilter.isOggName('song.flac'), isFalse);
      expect(LocalAudioFilter.isOggName('song.opus'), isFalse);
      expect(LocalAudioFilter.isOggName('song.m4a'), isFalse);
      expect(LocalAudioFilter.isOggName('ogg'), isFalse, reason: '没有后缀不算');
      expect(LocalAudioFilter.isOggName('song.ogg.bak'), isFalse);
      expect(LocalAudioFilter.isOggName(''), isFalse);
      expect(LocalAudioFilter.isOggName(null), isFalse);
    });

    test('按 MIME 识别 OGG 容器', () {
      expect(LocalAudioFilter.isOggMime('audio/ogg'), isTrue);
      expect(LocalAudioFilter.isOggMime('audio/x-vorbis+ogg'), isTrue);
      expect(LocalAudioFilter.isOggMime('application/ogg'), isTrue);
      expect(LocalAudioFilter.isOggMime('audio/vorbis'), isTrue);
      expect(LocalAudioFilter.isOggMime('AUDIO/OGG'), isTrue);
    });

    test('非 OGG MIME 不误伤', () {
      expect(LocalAudioFilter.isOggMime('audio/mpeg'), isFalse);
      expect(LocalAudioFilter.isOggMime('audio/flac'), isFalse);
      expect(LocalAudioFilter.isOggMime('audio/mp4'), isFalse);
      expect(LocalAudioFilter.isOggMime('audio/x-wav'), isFalse);
      expect(LocalAudioFilter.isOggMime(''), isFalse);
      expect(LocalAudioFilter.isOggMime(null), isFalse);
    });

    test('后缀或 MIME 任一命中就隐藏', () {
      // 标题没后缀但 MIME 是 audio/ogg
      expect(
        LocalAudioFilter.shouldHide(name: '未知音频', mimeType: 'audio/ogg'),
        isTrue,
      );
      // MIME 缺失但文件名是 .ogg
      expect(
        LocalAudioFilter.shouldHide(name: 'ringtone.ogg', mimeType: null),
        isTrue,
      );
      // 普通 MP3 保留
      expect(
        LocalAudioFilter.shouldHide(name: 'Daisy.mp3', mimeType: 'audio/mpeg'),
        isFalse,
      );
      // 空信息保留（宁可显示也不错杀）
      expect(LocalAudioFilter.shouldHide(), isFalse);
    });
  });
}
