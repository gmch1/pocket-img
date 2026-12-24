/// <reference lib="webworker" />

interface CompressionRequest {
  source: ArrayBuffer;
  mimeType: string;
  quality: number;
}

interface CompressionResponse {
  blob?: Blob;
  error?: string;
}

const MAX_CANVAS_PIXELS = 16_000_000;
const MAX_CANVAS_DIMENSION = 16_384;

const workerScope = self as unknown as DedicatedWorkerGlobalScope;

workerScope.onmessage = async (event: MessageEvent<CompressionRequest>) => {
  let bitmap: ImageBitmap | undefined;
  try {
    const source = new Blob([event.data.source], { type: event.data.mimeType });
    bitmap = await createImageBitmap(source);
    if (
      bitmap.width <= 0
      || bitmap.height <= 0
      || bitmap.width > MAX_CANVAS_DIMENSION
      || bitmap.height > MAX_CANVAS_DIMENSION
      || bitmap.width * bitmap.height > MAX_CANVAS_PIXELS
    ) {
      throw new Error("image dimensions exceed safe canvas limit");
    }
    const canvas = new OffscreenCanvas(bitmap.width, bitmap.height);
    const context = canvas.getContext("2d", { alpha: true });
    if (!context) throw new Error("2D canvas unavailable");
    context.drawImage(bitmap, 0, 0);
    const blob = await canvas.convertToBlob({ type: "image/webp", quality: event.data.quality });
    workerScope.postMessage({ blob } satisfies CompressionResponse);
  } catch (reason) {
    const error = reason instanceof Error ? reason.message : "browser image compression failed";
    workerScope.postMessage({ error } satisfies CompressionResponse);
  } finally {
    bitmap?.close();
  }
};
