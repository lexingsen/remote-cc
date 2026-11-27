import { image } from '@kit.ImageKit';

/** 跨页面传递待预览的图片（PixelMap 无法通过路由参数传递）。 */
export class PreviewStore {
  pm: image.PixelMap | null = null;
}

export const previewStore: PreviewStore = new PreviewStore();
