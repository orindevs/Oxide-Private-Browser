import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/p2_features.dart';
import 'package:oxide_browser/models/settings_model.dart';
void main(){
 test('rss parse',(){ final items=parseFeed('<rss><channel><item><title>A &amp; B</title><link>https://example.com/a</link></item><item><title>Bad</title><link>javascript:x</link></item></channel></rss>'); expect(items.length,1); expect(items.first.title,'A & B'); });
 test('atom parse',(){ final items=parseFeed('<feed><entry><title>T</title><link href="https://example.com/t"/></entry></feed>'); expect(items.single.link,'https://example.com/t'); });
 test('media json gate',(){ expect(MediaItem.fromJson({'title':'x','url':'file:///etc'}), isNull); expect(MediaItem.fromJson({'title':'x','url':'https://e.com/v.mp4'})!.title,'x'); });
 test('split state',(){ expect(const SplitViewState(primaryId:'a',secondaryId:'b').active,isTrue); expect(const SplitViewState(primaryId:'a',secondaryId:'a').active,isFalse); });
 test('defaults',(){ const s=SettingsState(); expect(s.liteMode,isFalse); });
}
