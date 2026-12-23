/**
 * ImageService：PhotoViewPicker 取图（不申请相册权限）→ 解码 → 最长边 ≤2048px → JPEG q=85
 * → 重新编码天然移除 EXIF/GPS → 限制 ≤4 张、单张 ≤4MiB、合计 ≤8MiB（方案 §6.5 / §10.1）。
 * 图片不写入系统相册，不落盘缓存；仅在内存中持有压缩后的字节。
 */
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { image } from '@kit.ImageKit';
import { fileIo } from '@kit.CoreFileKit';
import { AppError, errorCodeOf } from '../common/Errors';
import { Limits } from '../common/Limits';
import { base64Encode } from '../model/Protocol';
import { PickedImage } from '../model/ImageDraft';

export interface ImageBatch {
  images: PickedImage[];
  totalBytes: number;
}

export class ImageService {
  /** 系统 PhotoViewPicker 选图；不申请相册读取权限。 */
  static async pickImageUris(maxCount: number = 4): Promise<string[]> {
    const picker: photoAccessHelper.PhotoViewPicker = new photoAccessHelper.PhotoViewPicker();
    const options: photoAccessHelper.PhotoSelectOptions = new photoAccessHelper.PhotoSelectOptions();
    options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
    options.maxSelectNumber = Math.min(maxCount, Limits.MAX_IMAGES);
    const result: photoAccessHelper.PhotoSelectResult = await picker.select(options);
    return result.photoUris;
  }

  /** 0.3.0 stats/feedback: feedback attachments (max 3, each <=5MB, server-side pixel limits). */
  static async pickFeedbackImages(existingCount: number): Promise<PickedImage[]> {
    const remaining: number = Math.max(0, 3 - existingCount);
    if (remaining === 0) { return []; }
    const uris: string[] = await ImageService.pickImageUris(remaining);
    const images: PickedImage[] = [];
    for (let i: number = 0; i < uris.length && images.length < remaining; i++) {
      const img: PickedImage = await ImageService.compressFromUriWithLimits(uris[i], 4000, 5 * 1024 * 1024);
      images.push(img);
    }
    return images;
  }

  /** 读取系统选择器返回的 URI 并压缩为 JPEG；不写入相册/磁盘。 */
  static async compressFromUri(uri: string): Promise<PickedImage> {
    return ImageService.compressFromUriWithLimits(uri, Limits.IMAGE_MAX_EDGE, Limits.MAX_IMAGE_BYTES);
  }

  /** Shared compressor: longest edge <= maxEdge, JPEG q=85 down to 50, output <= maxBytes. */
  private static async compressFromUriWithLimits(uri: string, maxEdge: number, maxBytes: number): Promise<PickedImage> {
    let bytes: ArrayBuffer;
    let fd: number = -1;
    try {
      const file: fileIo.File = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
      fd = file.fd;
      const stat: fileIo.Stat = fileIo.statSync(fd);
      const buffer: ArrayBuffer = new ArrayBuffer(stat.size);
      fileIo.readSync(fd, buffer);
      bytes = buffer;
    } catch (e) {
      throw new AppError('invalid_argument', 'image read failed');
    } finally {
      if (fd >= 0) {
        try { fileIo.closeSync(fd); } catch (e) { /* ignore */ }
      }
    }
    // EXIF 方向：ImageSource 解码 PixelMap 后再编码为 JPEG，像素已按显示方向处理，且新 JPEG 不携带原 EXIF/GPS。
    const source: image.ImageSource = image.createImageSource(bytes);
    try {
      const info: image.ImageInfo = await source.getImageInfo();
      let edge: number = Math.max(info.size.width, info.size.height);
      let targetEdge: number = Math.min(edge, maxEdge);
      let quality: number = Limits.IMAGE_JPEG_QUALITY;
      let packed: ArrayBuffer | undefined;
      let outWidth: number = info.size.width;
      let outHeight: number = info.size.height;
      for (let attempt = 0; attempt < 4; attempt++) {
        const scale: number = targetEdge / edge;
        const ds: image.Size = {
          width: Math.max(1, Math.round(info.size.width * scale)),
          height: Math.max(1, Math.round(info.size.height * scale))
        };
        const pixelMap: image.PixelMap = await source.createPixelMap({ desiredSize: ds });
        const packer: image.ImagePacker = image.createImagePacker();
        try {
          const opt: image.PackingOption = { format: 'image/jpeg', quality: quality };
          packed = await packer.packToData(pixelMap, opt);
          outWidth = ds.width;
          outHeight = ds.height;
        } finally {
          // 每轮迭代都释放 PixelMap 与 ImagePacker，避免大图多次解码/编码的内存峰值堆积
          try { await packer.release(); } catch (e) { /* ignore */ }
          try { pixelMap.release(); } catch (e) { /* ignore */ }
        }
        if (packed.byteLength <= maxBytes) { break; }
        quality = Math.max(50, quality - 10);
        targetEdge = Math.max(1024, Math.floor(targetEdge * 0.85));
      }
      if (packed === undefined || packed.byteLength > maxBytes) {
        throw new AppError('too_large', 'image exceeds size limit');
      }
      const compressed: Uint8Array = new Uint8Array(packed);
      return {
        name: 'image.jpg',
        mediaType: 'image/jpeg',
        base64: base64Encode(compressed),
        byteLength: compressed.length,
        width: outWidth,
        height: outHeight
      };
    } catch (e) {
      if (errorCodeOf(e, '').length > 0) { throw e as Error; }
      throw new AppError('invalid_argument', 'image decode failed');
    } finally {
      try { source.release(); } catch (e) { /* ignore */ }
    }
  }

  /** 批量取图并执行数量/大小限制（最多 4 张，单张 ≤4MiB，合计 ≤8MiB）。 */
  static async pickAndCompress(maxCount: number = Limits.MAX_IMAGES): Promise<ImageBatch> {
    const uris: string[] = await ImageService.pickImageUris(maxCount);
    const images: PickedImage[] = [];
    let total: number = 0;
    for (let i = 0; i < uris.length; i++) {
      if (images.length >= Limits.MAX_IMAGES) { break; }
      const img: PickedImage = await ImageService.compressFromUri(uris[i]);
      if (total + img.byteLength > Limits.MAX_TOTAL_IMAGE_BYTES) {
        throw new AppError('too_large', 'total image size exceeds 8MiB');
      }
      total += img.byteLength;
      images.push(img);
    }
    return { images: images, totalBytes: total };
  }
}
