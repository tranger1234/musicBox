import 'package:flutter_test/flutter_test.dart';
import 'package:music_box/zh_simplify.dart';

void main() {
  group('繁体转简体', () {
    test('歌词高频字逐字转换', () {
      expect(
        toSimplifiedChinese(
          '愛夢淚離聽說這裡麼們為國風雲誰還沒過來時間點開關門見長樂歡'
          '傷懷記憶遠邊臉頭髮聲響靜默獨擁抱親吻緣份淺深濃淡',
        ),
        '爱梦泪离听说这里么们为国风云谁还没过来时间点开关门见长乐欢'
        '伤怀记忆远边脸头发声响静默独拥抱亲吻缘份浅深浓淡',
      );
    });

    test('繁体歌词句转简体', () {
      expect(
        toSimplifiedChinese('我愛你愛得那麼深，淚水模糊了眼睛，這份緣份讓我無法忘記'),
        '我爱你爱得那么深，泪水模糊了眼睛，这份缘份让我无法忘记',
      );
      expect(
        toSimplifiedChinese('聽著你的聲音，想著你的臉，夢裡我們還在一起'),
        '听着你的声音，想着你的脸，梦里我们还在一起',
      );
      expect(
        toSimplifiedChinese('風吹過雲端，誰還記得那年我們許下的承諾'),
        '风吹过云端，谁还记得那年我们许下的承诺',
      );
    });

    test('歧义词组：著/瞭/乾', () {
      // 著 作 zhe 转着，著名/著作等保护不转
      expect(toSimplifiedChinese('看著你'), '看着你');
      expect(toSimplifiedChinese('著名歌手的新著作'), '著名歌手的新著作');
      expect(toSimplifiedChinese('顯著的變化'), '显著的变化');
      // 瞭解→了解，明瞭→明了，瞭望保留
      expect(toSimplifiedChinese('我瞭解你的心'), '我了解你的心');
      expect(toSimplifiedChinese('心裡明瞭'), '心里明了');
      expect(toSimplifiedChinese('登高瞭望'), '登高瞭望');
      // 乾杯→干杯，乾坤/乾隆保护
      expect(toSimplifiedChinese('乾杯吧朋友'), '干杯吧朋友');
      expect(toSimplifiedChinese('乾坤大挪移'), '乾坤大挪移');
      // 藉口→借口
      expect(toSimplifiedChinese('別找藉口'), '别找借口');
    });

    test('简体与非中文原样保留', () {
      expect(toSimplifiedChinese('我爱你 123 abc'), '我爱你 123 abc');
      expect(toSimplifiedChinese(''), '');
      expect(toSimplifiedChinese('Hello World'), 'Hello World');
    });

    test('假名检测（自动语言防误转日文）', () {
      expect(containsKana('桜の花が咲く'), isTrue);
      expect(containsKana('カタカナ'), isTrue);
      expect(containsKana('我愛你'), isFalse);
      expect(containsKana('hello'), isFalse);
    });
  });
}
