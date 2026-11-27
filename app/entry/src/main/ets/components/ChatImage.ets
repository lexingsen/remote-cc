import { image } from '@kit.ImageKit';
import { router } from '@kit.ArkUI';
import { api } from '../common/Api';
import { previewStore } from '../model/PreviewStore';

const imageCache: Map<string, image.PixelMap> = new Map();

/** 按需加载的历史图片：先用占位骨架，拿到 PixelMap 后按原始比例展示，点击交给上层看大图。 */
@Component
export struct ChatImage {
  @Prop sessionId: string = '';
  @Prop msgId: string = '';
  @Prop index: number = 0;
  @State private pm: image.PixelMap | null = null;
  @State private imgW: number = 150;
  @State private imgH: number = 100;
  @State private failed: boolean = false;

  aboutToAppear(): void {
    this.load();
  }

  private apply(pm: image.PixelMap): void {
    try {
      const info = pm.getImageInfoSync();
      const ratio: number = info.size.height / info.size.width;
      this.imgW = 200;
      this.imgH = Math.max(70, 200 * ratio);
      if (this.imgH > 320) {
        this.imgH = 320;
        this.imgW = Math.round(320 / ratio);
      }
    } catch (e) {
      // 取尺寸失败时用默认比例
    }
    this.pm = pm;
  }

  private async load(): Promise<void> {
    const key: string = `${this.sessionId}|${this.msgId}|${this.index}`;
    const cached: image.PixelMap | undefined = imageCache.get(key);
    if (cached !== undefined) {
      this.apply(cached);
      return;
    }
    try {
      const buf: ArrayBuffer = await api.imageBytes(this.sessionId, this.msgId, this.index);
      const src: image.ImageSource = image.createImageSource(buf);
      const pm: image.PixelMap = await src.createPixelMap();
      imageCache.set(key, pm);
      this.apply(pm);
    } catch (e) {
      this.failed = true;
    }
  }

  build() {
    if (this.pm !== null) {
      Image(this.pm)
        .width(this.imgW)
        .height(this.imgH)
        .objectFit(ImageFit.Contain)
        .borderRadius(12)
        .backgroundColor('#E9EBEF')
        .onClick(() => {
          previewStore.pm = this.pm;
          router.pushUrl({ url: 'pages/Preview' }).catch((e: Error) => {
            // 页面跳转失败时忽略
          });
        })
    } else {
      Row({ space: 6 }) {
        if (this.failed) {
          SymbolGlyph($r('sys.symbol.exclamationmark_triangle'))
            .fontSize(14)
            .fontColor(['#8B949E'])
          Text('图片加载失败')
            .fontSize(12)
            .fontColor('#8B949E')
        } else {
          LoadingProgress()
            .width(16)
            .height(16)
            .color('#8B949E')
          Text('图片加载中')
            .fontSize(12)
            .fontColor('#8B949E')
        }
      }
      .width(150)
      .height(70)
      .justifyContent(FlexAlign.Center)
      .backgroundColor('#F2F3F5')
      .borderRadius(12)
      .onClick(() => {
        if (this.failed) {
          this.failed = false;
          this.load();
        }
      })
    }
  }
}
