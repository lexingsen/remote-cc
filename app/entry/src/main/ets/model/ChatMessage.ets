import { image } from '@kit.ImageKit';
import { ToolItem } from './ToolItem';

/** 历史消息中的图片块引用，按需从服务端懒加载原图。 */
export class ImageRef {
  msgId: string = '';
  index: number = 0;
  mediaType: string = '';
}

@Observed
export class ChatMessage {
  id: string = '';
  role: string = 'assistant';
  text: string = '';
  ts: string = '';
  thinking: string = '';
  tools: ToolItem[] = [];
  images: ImageRef[] = [];
  streaming: boolean = false;
  hideAvatar: boolean = false;
  hideTime: boolean = false;
  error: boolean = false;
  cost: number = 0;
  thumb: image.PixelMap | null = null;
}
