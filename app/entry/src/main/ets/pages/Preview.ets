import { router } from '@kit.ArkUI';
import { image } from '@kit.ImageKit';
import { previewStore } from '../model/PreviewStore';

/** 全屏查看图片：点任意处或右上关闭返回。 */
@Entry
@Component
struct Preview {
  @State private pm: image.PixelMap | null = null;

  aboutToAppear(): void {
    this.pm = previewStore.pm;
  }

  build() {
    Stack({ alignContent: Alignment.TopEnd }) {
      if (this.pm !== null) {
        Image(this.pm as image.PixelMap)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
      }

      Row() {
        SymbolGlyph($r('sys.symbol.xmark'))
          .fontSize(18)
          .fontColor([Color.White])
      }
      .width(36)
      .height(36)
      .justifyContent(FlexAlign.Center)
      .borderRadius(18)
      .backgroundColor('#66000000')
      .margin({ top: 52, right: 16 })
      .onClick(() => {
        router.back();
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Black)
  }
}
