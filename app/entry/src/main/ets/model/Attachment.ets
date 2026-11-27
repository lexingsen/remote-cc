import { image } from '@kit.ImageKit';
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { ImageInput } from './Types';

@Observed
export class Attachment {
  id: string = '';
  thumb: image.PixelMap | null = null;
  mediaType: string = 'image/jpeg';
  data: string = '';

  toInput(): ImageInput {
    const input: ImageInput = { media_type: this.mediaType, data: this.data };
    return input;
  }
}

/** 从相册选一张图，压到最长边 1400 的 JPEG 并转 base64。 */
export async function pickImage(): Promise<Attachment | null> {
  const options = new photoAccessHelper.PhotoSelectOptions();
  options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
  options.maxSelectNumber = 1;
  const picker = new photoAccessHelper.PhotoViewPicker();
  const result = await picker.select(options);
  if (result.photoUris.length === 0) {
    return null;
  }
  const uri: string = result.photoUris[0];
  const file = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
  try {
    const source = image.createImageSource(file.fd);
    const info = await source.getImageInfo();
    const maxSide: number = 1400;
    const longSide: number = Math.max(info.size.width, info.size.height);
    const scale: number = longSide > maxSide ? maxSide / longSide : 1;
    const width: number = Math.max(1, Math.round(info.size.width * scale));
    const height: number = Math.max(1, Math.round(info.size.height * scale));
    const pixelMap = await source.createPixelMap({
      desiredSize: { width: width, height: height },
      desiredPixelFormat: image.PixelMapFormat.RGBA_8888
    });
    const packer = image.createImagePacker();
    const buffer = await packer.packing(pixelMap, { format: 'image/jpeg', quality: 80 });
    packer.release();
    source.release();

    const attachment = new Attachment();
    attachment.id = `img_${Date.now()}`;
    attachment.thumb = pixelMap;
    attachment.mediaType = 'image/jpeg';
    attachment.data = new util.Base64Helper().encodeToStringSync(new Uint8Array(buffer));
    return attachment;
  } finally {
    fileIo.closeSync(file);
  }
}
