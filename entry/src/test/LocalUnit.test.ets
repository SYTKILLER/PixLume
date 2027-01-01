import { describe, it, expect } from '@ohos/hypium';
import { ColorUtils } from '../main/ets/common/utils/ColorUtils';
import { UrlUtils } from '../main/ets/common/utils/UrlUtils';
import { extractJsonStringField, extractRawNovelBody } from '../main/ets/services/NovelExportService';
import { buildSafeDownloadFileName, truncateUtf8Bytes } from '../main/ets/viewmodel/DownloadsViewModel';
import { Column } from '../main/ets/common/utils/database/decorator/Decorators';
import ColumnInfo from '../main/ets/common/utils/database/ColumnInfo';
import { FlowScrollSlot, IFlowScroller } from '../main/ets/common/utils/FlowScrollUtil';
import 'reflect-metadata';

class MockFlowScroller implements IFlowScroller {
  calls: number[] = [];
  lastSmooth: boolean | undefined = undefined;
  lastAlign: ScrollAlign | undefined = undefined;
  mounted: boolean = true;

  scrollToIndex(value: number, smooth?: boolean, align?: ScrollAlign): void {
    this.calls.push(value);
    this.lastSmooth = smooth;
    this.lastAlign = align;
  }

  currentOffset(): OffsetResult | undefined {
    return this.mounted ? { xOffset: 0, yOffset: 0 } : undefined;
  }
}

class BaseTestEntity {
  @Column({ name: 'id', type: 'INTEGER', isPrimaryKey: true })
  id: number = 0;
}

class ChildTestEntity extends BaseTestEntity {
  @Column({ name: 'extra', type: 'REAL' })
  extra: number = 0;
}

export default function localUnitTest() {
  describe('PixLumeCoreUnitTests', () => {
    it('ColorUtils_alphaOverflowFixed', 0, () => {
      // alphaPercent = 0, 50, 90, 100 必须全部输出合法 8 位无符号 ARGB 串，不带负号
      expect(ColorUtils.getColorWithAlphaString('#123456', 0)).assertEqual('#00123456');
      expect(ColorUtils.getColorWithAlphaString('#123456', 50)).assertEqual('#80123456');
      expect(ColorUtils.getColorWithAlphaString('#123456', 90)).assertEqual('#e6123456');
      expect(ColorUtils.getColorWithAlphaString('#123456', 100)).assertEqual('#ff123456');
      // 数值接口同样为无符号正整数
      const num90 = ColorUtils.getColorWithAlpha('#123456', 230);
      expect(num90 > 0).assertTrue();
      expect(num90).assertEqual(0xe6123456);
    });

    it('UrlUtils_encodeQueryArrayRepeatedKeys', 0, () => {
      const encoded = UrlUtils.encodeQuery({
        illust_id: 1001,
        restrict: 'public',
        'tags[]': ['风景', 'R-18'],
        empty: undefined,
        nil: null
      });
      expect(encoded).assertContain('illust_id=1001');
      expect(encoded).assertContain('restrict=public');
      expect(encoded).assertContain(`tags%5B%5D=${encodeURIComponent('风景')}&tags%5B%5D=R-18`);
      expect(encoded.includes('empty')).assertFalse();
      expect(encoded.includes('nil')).assertFalse();
    });

    it('NovelExport_escapeAwareTextExtraction', 0, () => {
      // 正文包含转义引号紧跟逗号与花括号时不得被截断
      const sampleJsonHtml = `<script>var novel = {"id":"123","text":"他说：\\"你好\\", 然后笑着说\\"再见\\"}。\\n第二行","other":1};</script>`;
      const extracted = extractJsonStringField(sampleJsonHtml, 'text');
      expect(extracted).assertEqual('他说："你好", 然后笑着说"再见"}。\n第二行');

      const body = extractRawNovelBody(sampleJsonHtml);
      expect(body).assertContain('他说："你好", 然后笑着说"再见"}。');
      expect(body).assertContain('第二行');

      // 回退路径不得泄漏 <script> / <style> 内容
      const fallbackHtml = '<html><head><style>.a{color:red}</style><script>alert(1)</script></head><body><p>正文内容</p></body></html>';
      const fallbackBody = extractRawNovelBody(fallbackHtml);
      expect(fallbackBody).assertEqual('正文内容');
    });

    it('Downloads_safeFileNameAndUtf8Truncate', 0, () => {
      // 剥离 URL query/hash 与二次清洗非法路径字符及 ..
      const name1 = buildSafeDownloadFileName(
        123456,
        '测试/标题:含*?非法..字符',
        999,
        '画师\\名',
        'https://i.pximg.net/img-original/img/123456_p3.png?v=1#hash',
        '../../{illust_id}:p{part}/{title}_{user_name}'
      );
      expect(name1.endsWith('.png')).assertTrue();
      expect(name1.includes('/')).assertFalse();
      expect(name1.includes('\\')).assertFalse();
      expect(name1.includes('..')).assertFalse();
      expect(name1.includes('?')).assertFalse();
      expect(name1.includes(':')).assertFalse();
      expect(name1).assertContain('123456');
      expect(name1).assertContain('p3');

      // 超长中文标题按 UTF-8 字节安全截断（<= 205 字节）
      const longTitle = '汉'.repeat(120);
      const name2 = buildSafeDownloadFileName(
        888,
        longTitle,
        1,
        'author',
        'https://i.pximg.net/img-original/img/888_p0.jpg',
        '{illust_id}_{title}'
      );
      expect(name2.endsWith('.jpg')).assertTrue();
      expect(name2.length < 100).assertTrue();
      expect(truncateUtf8Bytes('你好世界', 6)).assertEqual('你好');
    });

    it('Decorators_columnMetadataIsolatedAcrossInheritance', 0, () => {
      const baseCols: ColumnInfo[] = Reflect.getOwnMetadata('columns', BaseTestEntity) || [];
      const childCols: ColumnInfo[] = Reflect.getOwnMetadata('columns', ChildTestEntity) || [];
      expect(baseCols.length).assertEqual(1);
      expect(baseCols[0].propertyKey).assertEqual('id');
      expect(childCols.length).assertEqual(1);
      expect(childCols[0].propertyKey).assertEqual('extra');
      expect(childCols[0].type).assertEqual('REAL');
    });

    it('FlowScrollSlot_preAlignedShadowSync', 0, () => {
      const mock = new MockFlowScroller();
      const slot = new FlowScrollSlot(mock);
      slot.onAttach();
      slot.recordVisibleRange(2, 8);

      // 1. 可视区内跳过
      expect(slot.alignToIndex(5)).assertFalse();
      expect(mock.calls.length).assertEqual(0);

      // 2. 屏幕外已挂载：同步无动画居中对齐
      let beforeCalled = false;
      expect(slot.alignToIndex(20, () => { beforeCalled = true; })).assertTrue();
      expect(beforeCalled).assertTrue();
      expect(mock.calls.length).assertEqual(1);
      expect(mock.calls[0]).assertEqual(20);
      expect(mock.lastSmooth).assertFalse();
      expect(mock.lastAlign).assertEqual(ScrollAlign.CENTER);

      // 3. 未挂载时挂起，onAttach 同步消费
      slot.onDetach();
      mock.mounted = false;
      expect(slot.alignToIndex(35)).assertTrue();
      expect(mock.calls.length).assertEqual(1);
      mock.mounted = true;
      slot.onAttach();
      expect(mock.calls.length).assertEqual(2);
      expect(mock.calls[1]).assertEqual(35);
      expect(mock.lastSmooth).assertFalse();

      // 4. 用户落指作废未消费的挂起定位
      slot.onDetach();
      mock.mounted = false;
      expect(slot.alignToIndex(42)).assertTrue();
      slot.cancelPendingByUser();
      mock.mounted = true;
      slot.onAttach();
      expect(mock.calls.length).assertEqual(2);
    });
  });
}
