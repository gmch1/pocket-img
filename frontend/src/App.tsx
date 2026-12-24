import { useCallback, useEffect, useMemo, useRef, useState, type DragEvent as ReactDragEvent, type PointerEvent as ReactPointerEvent } from "react";
import { APIError, absoluteImageURL, createSession, deleteImages, deleteSession, getClientSetup, listImages, subscribeGalleryChanges, uploadImage } from "./api";
import { copyText } from "./clipboard";
import { prepareImageForUpload } from "./image-compression";
import { ImageCard } from "./components/ImageCard";
import { ImagePreview } from "./components/ImagePreview";
import { AdminPanel } from "./components/AdminPanel";
import { TokenPanel } from "./components/TokenPanel";
import { GlobalUploadProgress } from "./components/GlobalUploadProgress";
import { ClientSetupGuide } from "./components/ClientSetupGuide";
import { AlertIcon, ImageIcon, KeyIcon, LaptopIcon, LogoutIcon, TrashIcon, UsersIcon } from "./icons";
import type { AccountInfo, ClientSetup, GalleryRange, ImageItem, UploadTask } from "./types";

type AuthState = "checking" | "required" | "authenticated";
type Toast = { id: number; message: string; error: boolean };
type SelectionBox = { left: number; top: number; width: number; height: number };
type CachedCardRect = { id: string; left: number; top: number; right: number; bottom: number };
type MarqueeGesture = {
  pointerId: number;
  originX: number;
  originY: number;
  originScrollX: number;
  originScrollY: number;
  cardRects: CachedCardRect[];
  initialSelection: Set<string>;
  additive: boolean;
  active: boolean;
};

const RANGE_OPTIONS: ReadonlyArray<{ value: GalleryRange; label: string }> = [
  { value: "7d", label: "7 天" },
  { value: "all", label: "全部" },
];

const MAX_PASTE_FILES = 20;
const MAX_FILE_BYTES = 25 * 1024 * 1024;
const MARQUEE_DRAG_THRESHOLD = 5;
const TIMELINE_TIME_ZONE = "Asia/Shanghai";
const CLIENT_SETUP_SEEN_PREFIX = "pocketimg:fnos-client-setup-seen:";
const TIMELINE_DATE_KEY = new Intl.DateTimeFormat("en-CA", {
  timeZone: TIMELINE_TIME_ZONE,
  year: "numeric",
  month: "2-digit",
  day: "2-digit",
});
const TIMELINE_MONTH_DAY_LABEL = new Intl.DateTimeFormat("zh-CN", {
  timeZone: TIMELINE_TIME_ZONE,
  month: "numeric",
  day: "numeric",
});
const TIMELINE_WEEKDAY_LABEL = new Intl.DateTimeFormat("zh-CN", {
  timeZone: TIMELINE_TIME_ZONE,
  weekday: "short",
});

interface TimelineGroup {
  key: string;
  label: string;
  images: ImageItem[];
}

const SUPPORTED_EXTENSIONS = /\.(png|jpe?g|gif|webp|mp4)$/i;
const IS_APPLE_PLATFORM = typeof navigator !== "undefined" && /Mac|iPhone|iPad|iPod/i.test(navigator.platform || navigator.userAgent);

function isSupportedPastedMedia(type: string, fileName = ""): boolean {
  const normalized = type.toLowerCase();
  if (normalized.startsWith("image/") || normalized === "video/mp4") return true;
  return normalized === "" && SUPPORTED_EXTENSIONS.test(fileName);
}

function isMP4File(file: File): boolean {
  const normalized = file.type.toLowerCase();
  return normalized === "video/mp4" || (normalized === "" && /\.mp4$/i.test(file.name));
}

function timelineDateLabel(createdAt: Date): string {
  const parts = TIMELINE_MONTH_DAY_LABEL.formatToParts(createdAt);
  const month = parts.find((part) => part.type === "month")?.value ?? "";
  const day = parts.find((part) => part.type === "day")?.value ?? "";
  return `${month}月${day}日 ${TIMELINE_WEEKDAY_LABEL.format(createdAt)}`;
}

function timelineGroups(images: ImageItem[]): TimelineGroup[] {
  const groups = new Map<string, TimelineGroup>();
  for (const image of images) {
    const createdAt = new Date(image.created_at);
    const key = TIMELINE_DATE_KEY.format(createdAt);
    let group = groups.get(key);
    if (!group) {
      group = {
        key,
        label: timelineDateLabel(createdAt),
        images: [],
      };
      groups.set(key, group);
    }
    group.images.push(image);
  }
  return Array.from(groups.values());
}

function selectionBoxBetween(originX: number, originY: number, currentX: number, currentY: number): SelectionBox {
  return {
    left: Math.min(originX, currentX),
    top: Math.min(originY, currentY),
    width: Math.abs(currentX - originX),
    height: Math.abs(currentY - originY),
  };
}

function intersectsSelectionBox(rect: { left: number; top: number; right: number; bottom: number }, box: SelectionBox): boolean {
  return rect.right > box.left
    && rect.left < box.left + box.width
    && rect.bottom > box.top
    && rect.top < box.top + box.height;
}

function shouldOpenClientSetup(spaceID: string): boolean {
  const key = `${CLIENT_SETUP_SEEN_PREFIX}${spaceID}`;
  try {
    if (window.localStorage.getItem(key) === "1") return false;
    window.localStorage.setItem(key, "1");
  } catch {
    // Storage may be unavailable in a restricted browser; the guide can still open.
  }
  return true;
}

export default function App() {
  const [auth, setAuth] = useState<AuthState>("checking");
  const [range, setRange] = useState<GalleryRange>("7d");
  const [images, setImages] = useState<ImageItem[]>([]);
  const [loading, setLoading] = useState(true);
  const [galleryError, setGalleryError] = useState("");
  const [settingsOpen, setSettingsOpen] = useState(false);
  const [adminOpen, setAdminOpen] = useState(false);
  const [clientSetup, setClientSetup] = useState<ClientSetup | null>(null);
  const [clientSetupOpen, setClientSetupOpen] = useState(false);
  const [account, setAccount] = useState<AccountInfo | null>(null);
  const [preview, setPreview] = useState<ImageItem | null>(null);
  const [selected, setSelected] = useState<Set<string>>(() => new Set());
  const [selectionBox, setSelectionBox] = useState<SelectionBox | null>(null);
  const [uploadTasks, setUploadTasks] = useState<UploadTask[]>([]);
  const [dragOver, setDragOver] = useState(false);
  const [toast, setToast] = useState<Toast | null>(null);
  const authRef = useRef<AuthState>(auth);
  const uploadQueue = useRef<Promise<void>>(Promise.resolve());
  const uploadInput = useRef<HTMLInputElement | null>(null);
  const taskSequence = useRef(0);
  const toastTimer = useRef<number | undefined>(undefined);
  const dragDepth = useRef(0);
  const gallerySelectionSurface = useRef<HTMLElement | null>(null);
  const marqueeGesture = useRef<MarqueeGesture | null>(null);
  const groupedImages = useMemo(() => timelineGroups(images), [images]);
  const previewIndex = preview ? images.findIndex((image) => image.id === preview.id) : -1;
  authRef.current = auth;

  const notify = useCallback((message: string, error = false) => {
    if (toastTimer.current !== undefined) window.clearTimeout(toastTimer.current);
    setToast({ id: Date.now(), message, error });
    toastTimer.current = window.setTimeout(() => setToast(null), 2800);
  }, []);

  useEffect(() => () => {
    if (toastTimer.current !== undefined) window.clearTimeout(toastTimer.current);
  }, []);

  useEffect(() => {
    const preventDefaultContextMenu = (event: MouseEvent) => {
      const target = event.target instanceof Element ? event.target : null;
      if (target?.closest("input, textarea, [contenteditable='true'], code")) return;
      event.preventDefault();
    };
    document.addEventListener("contextmenu", preventDefaultContextMenu);
    return () => document.removeEventListener("contextmenu", preventDefaultContextMenu);
  }, []);

  const expireSession = useCallback(() => {
    setAuth("required");
    setImages([]);
    setSelected(new Set());
    setPreview(null);
    setSettingsOpen(false);
    setAdminOpen(false);
    setClientSetup(null);
    setClientSetupOpen(false);
    setAccount(null);
  }, []);

  const refresh = useCallback(async (
    nextRange: GalleryRange,
    signal?: AbortSignal,
    background = false,
  ): Promise<boolean> => {
    if (!background) {
      setLoading(true);
      setGalleryError("");
    }
    try {
      const result = await listImages(nextRange, signal);
      setImages(result.images);
      setAccount(result.account);
      setAuth("authenticated");
      setGalleryError("");
      setSelected((current) => background
        ? new Set([...current].filter((id) => result.images.some((image) => image.id === id)))
        : new Set());
      setPreview((current) => current
        ? result.images.find((image) => image.id === current.id) ?? null
        : null);
      return true;
    } catch (reason) {
      if (signal?.aborted) return false;
      if (reason instanceof APIError && reason.status === 401) {
        expireSession();
      } else if (!background) {
        setGalleryError(reason instanceof Error ? reason.message : "图库加载失败");
      }
      return false;
    } finally {
      if (!background && !signal?.aborted) setLoading(false);
    }
  }, [expireSession]);

  useEffect(() => {
    const controller = new AbortController();
    void refresh(range, controller.signal);
    return () => controller.abort();
  }, [range, refresh]);

  useEffect(() => {
    if (auth !== "authenticated") return;

    let controller: AbortController | undefined;
    let refreshTimer: number | undefined;
    const requestBackgroundRefresh = () => {
      if (document.visibilityState === "hidden") return;
      if (refreshTimer !== undefined) window.clearTimeout(refreshTimer);
      refreshTimer = window.setTimeout(() => {
        controller?.abort();
        controller = new AbortController();
        void refresh(range, controller.signal, true);
      }, 250);
    };
    const unsubscribe = subscribeGalleryChanges(requestBackgroundRefresh, requestBackgroundRefresh);
    const pollingTimer = window.setInterval(requestBackgroundRefresh, 2 * 60 * 1000);

    return () => {
      unsubscribe();
      window.clearInterval(pollingTimer);
      if (refreshTimer !== undefined) window.clearTimeout(refreshTimer);
      controller?.abort();
    };
  }, [auth, range, refresh]);

  useEffect(() => {
    if (auth !== "authenticated") return;
    let active = true;
    void getClientSetup()
      .then((setup) => {
        if (!active) return;
        setClientSetup(setup);
        if (shouldOpenClientSetup(setup.user.space_id)) setClientSetupOpen(true);
      })
      .catch((reason) => {
        if (!active) return;
        if (reason instanceof APIError && reason.status === 401) expireSession();
        else if (!(reason instanceof APIError && (reason.status === 403 || reason.status === 404))) {
          notify(reason instanceof Error ? reason.message : "客户端设置加载失败", true);
        }
      });
    return () => { active = false; };
  }, [auth, expireSession, notify]);

  useEffect(() => {
    let wasHidden = document.visibilityState === "hidden";
    let controller: AbortController | undefined;
    const handleVisibilityChange = () => {
      if (document.visibilityState === "hidden") {
        wasHidden = true;
        return;
      }
      if (!wasHidden) return;
      wasHidden = false;
      if (authRef.current !== "authenticated") return;
      controller?.abort();
      controller = new AbortController();
      void refresh(range, controller.signal, true);
    };

    document.addEventListener("visibilitychange", handleVisibilityChange);
    return () => {
      document.removeEventListener("visibilitychange", handleVisibilityChange);
      controller?.abort();
    };
  }, [range, refresh]);

  const authenticate = useCallback(async (token: string) => {
    await createSession(token);
    const loaded = await refresh(range);
    if (!loaded) throw new Error("会话已建立，但图库加载失败");
    setSettingsOpen(false);
  }, [range, refresh]);

  const updateTask = useCallback((id: string, patch: Partial<UploadTask>) => {
    setUploadTasks((current) => {
      const task = current.find((item) => item.id === id);
      if (!task) return current;
      return current.map((item) => item.id === id ? { ...task, ...patch } : item);
    });
  }, []);

  const finishTask = useCallback((id: string) => {
    setUploadTasks((current) => current.filter((item) => item.id !== id));
  }, []);

  const enqueueFiles = useCallback((incoming: File[]) => {
    if (authRef.current !== "authenticated") {
      notify("请先输入 Token", true);
      return;
    }
    if (incoming.length === 0) return;
    const supported = incoming.filter((file) => isSupportedPastedMedia(file.type, file.name));
    if (supported.length === 0) {
      notify("仅支持图片或 MP4 视频", true);
      return;
    }
    const files = supported.slice(0, MAX_PASTE_FILES);
    if (supported.length > MAX_PASTE_FILES) notify(`一次最多上传 ${MAX_PASTE_FILES} 个文件`, true);

    const jobs = files.map((file) => {
      const id = `upload-${Date.now()}-${taskSequence.current++}`;
      return { id, file };
    });
    const uploadable = jobs.filter(({ file }) => file.size <= MAX_FILE_BYTES);
    const rejectedCount = jobs.length - uploadable.length;
    if (rejectedCount > 0) notify(rejectedCount === 1 ? "文件超过 25 MiB" : `${rejectedCount} 个文件超过 25 MiB`, true);
    if (uploadable.length === 0) return;
    setUploadTasks((current) => [
      ...current,
      ...uploadable.map(({ id }): UploadTask => ({ id, progress: 0, state: "queued" })),
    ]);

    uploadQueue.current = uploadQueue.current.then(async () => {
      const successful: ImageItem[] = [];
      const failures: string[] = [];
      const prepareJob = (job: { id: string; file: File }): Promise<File> => {
        if (isMP4File(job.file)) return Promise.resolve(job.file);
        updateTask(job.id, { state: "optimizing", progress: 0 });
        return prepareImageForUpload(job.file);
      };

      let nextPrepared: Promise<File> | null = uploadable.length > 0 ? prepareJob(uploadable[0]) : null;
      for (let index = 0; index < uploadable.length; index++) {
        const { id } = uploadable[index];
        try {
          const prepared = await nextPrepared!;
          // Pipeline precompression of the next file while uploading the current one.
          nextPrepared = index + 1 < uploadable.length ? prepareJob(uploadable[index + 1]) : null;
          updateTask(id, { state: "uploading", progress: 0 });
          const image = await uploadImage(
            prepared,
            (progress) => updateTask(id, { progress }),
            () => updateTask(id, { state: "processing", progress: 100 }),
          );
          setImages((current) => [image, ...current.filter((item) => item.id !== image.id)]);
          successful.push(image);
          updateTask(id, { state: "done", progress: 100 });
        } catch (reason) {
          const message = reason instanceof Error ? reason.message : "上传失败";
          failures.push(message);
          finishTask(id);
          if (reason instanceof APIError && reason.status === 401) {
            expireSession();
            break;
          }
          if (index + 1 < uploadable.length && !nextPrepared) {
            nextPrepared = prepareJob(uploadable[index + 1]);
          }
        }
      }

      const batchIDs = new Set(uploadable.map(({ id }) => id));
      setUploadTasks((current) => current.filter((task) => !batchIDs.has(task.id)));

      if (failures.length > 0) {
        const message = failures.length === 1 && successful.length === 0 && rejectedCount === 0
          ? failures[0]
          : `${successful.length} 个文件上传完成，${failures.length + rejectedCount} 个失败`;
        notify(message, true);
      } else if (rejectedCount > 0) {
        if (successful.length > 0) notify(`${successful.length} 个文件上传完成，${rejectedCount} 个失败`, true);
      } else if (files.length === 1 && successful.length === 1) {
        try {
          await copyText(absoluteImageURL(successful[0].url));
          notify("链接已复制");
        } catch {
          notify("上传完成，自动复制失败", true);
        }
      } else if (successful.length > 0) {
        notify(`${successful.length} 个文件上传完成`);
      }
    });
  }, [expireSession, finishTask, notify, updateTask]);

  useEffect(() => {
    const handlePaste = (event: ClipboardEvent) => {
      const files = Array.from(event.clipboardData?.items ?? [])
        .filter((item) => item.kind === "file" && isSupportedPastedMedia(item.type))
        .map((item) => item.getAsFile())
        .filter((file): file is File => file !== null);
      if (files.length === 0) return;
      event.preventDefault();
      enqueueFiles(files);
    };
    window.addEventListener("paste", handlePaste);
    return () => window.removeEventListener("paste", handlePaste);
  }, [enqueueFiles]);

  const copyImage = useCallback(async (image: ImageItem) => {
    try {
      await copyText(absoluteImageURL(image.url));
      notify("链接已复制");
    } catch (reason) {
      notify(reason instanceof Error ? reason.message : "复制失败", true);
    }
  }, [notify]);

  const removeImages = useCallback(async (ids: string[]) => {
    if (ids.length === 0 || !window.confirm(ids.length === 1 ? "永久删除这项媒体？" : `永久删除选中的 ${ids.length} 项媒体？`)) return;
    try {
      const deleted = await deleteImages(ids);
      if (deleted === ids.length) {
        const deletedSet = new Set(ids);
        setImages((current) => current.filter((image) => !deletedSet.has(image.id)));
      } else {
        await refresh(range);
      }
      setSelected(new Set());
      setPreview((current) => current && ids.includes(current.id) ? null : current);
      notify(deleted > 0 ? `已永久删除 ${deleted} 项媒体` : "媒体不存在或不属于当前空间", deleted === 0);
    } catch (reason) {
      if (reason instanceof APIError && reason.status === 401) expireSession();
      else notify(reason instanceof Error ? reason.message : "删除失败", true);
    }
  }, [expireSession, notify, range, refresh]);

  const removeSingleImage = useCallback((id: string) => {
    void removeImages([id]);
  }, [removeImages]);

  const longSelectImage = useCallback((id: string) => {
    setSelected((current) => new Set(current).add(id));
  }, []);

  const toggleSelected = useCallback((id: string) => {
    setSelected((current) => {
      const next = new Set(current);
      if (next.has(id)) next.delete(id);
      else next.add(id);
      return next;
    });
  }, []);

  function handleDragEnter(event: ReactDragEvent<HTMLElement>) {
    if (!event.dataTransfer.types.includes("Files")) return;
    event.preventDefault();
    dragDepth.current += 1;
    setDragOver(true);
  }

  function handleDragOver(event: ReactDragEvent<HTMLElement>) {
    if (!event.dataTransfer.types.includes("Files")) return;
    event.preventDefault();
    event.dataTransfer.dropEffect = "copy";
  }

  function handleDragLeave(event: ReactDragEvent<HTMLElement>) {
    if (!event.dataTransfer.types.includes("Files")) return;
    event.preventDefault();
    dragDepth.current = Math.max(0, dragDepth.current - 1);
    if (dragDepth.current === 0) setDragOver(false);
  }

  function handleDrop(event: ReactDragEvent<HTMLElement>) {
    if (!event.dataTransfer.types.includes("Files")) return;
    event.preventDefault();
    dragDepth.current = 0;
    setDragOver(false);
    const files = Array.from(event.dataTransfer.files ?? []);
    if (files.length > 0) enqueueFiles(files);
  }

  function beginMarqueeSelection(event: ReactPointerEvent<HTMLElement>) {
    if (event.button !== 0 || event.pointerType === "touch") return;
    const target = event.target as Element;
    if (target.closest(".image-card, button, a, input, textarea, select, [contenteditable='true']")) return;

    event.preventDefault();
    const cardRects: CachedCardRect[] = [];
    gallerySelectionSurface.current?.querySelectorAll<HTMLElement>(".image-card[data-image-id]").forEach((card) => {
      const id = card.dataset.imageId;
      if (!id) return;
      const rect = card.getBoundingClientRect();
      cardRects.push({ id, left: rect.left, top: rect.top, right: rect.right, bottom: rect.bottom });
    });
    marqueeGesture.current = {
      pointerId: event.pointerId,
      originX: event.clientX,
      originY: event.clientY,
      originScrollX: window.scrollX,
      originScrollY: window.scrollY,
      cardRects,
      initialSelection: new Set(selected),
      additive: event.metaKey || event.ctrlKey || event.shiftKey,
      active: false,
    };
    event.currentTarget.setPointerCapture?.(event.pointerId);
  }

  function updateMarqueeSelection(event: ReactPointerEvent<HTMLElement>) {
    const gesture = marqueeGesture.current;
    if (!gesture || gesture.pointerId !== event.pointerId) return;
    const scrollDeltaX = window.scrollX - gesture.originScrollX;
    const scrollDeltaY = window.scrollY - gesture.originScrollY;
    const adjustedOriginX = gesture.originX - scrollDeltaX;
    const adjustedOriginY = gesture.originY - scrollDeltaY;
    if (!gesture.active
      && Math.hypot(event.clientX - adjustedOriginX, event.clientY - adjustedOriginY) < MARQUEE_DRAG_THRESHOLD) return;

    gesture.active = true;
    event.preventDefault();
    const box = selectionBoxBetween(adjustedOriginX, adjustedOriginY, event.clientX, event.clientY);
    const next = gesture.additive ? new Set(gesture.initialSelection) : new Set<string>();
    for (const card of gesture.cardRects) {
      const shifted = scrollDeltaX === 0 && scrollDeltaY === 0
        ? card
        : {
          left: card.left - scrollDeltaX,
          top: card.top - scrollDeltaY,
          right: card.right - scrollDeltaX,
          bottom: card.bottom - scrollDeltaY,
        };
      if (intersectsSelectionBox(shifted, box)) next.add(card.id);
    }
    setSelectionBox(box);
    setSelected(next);
  }

  function finishMarqueeSelection(event: ReactPointerEvent<HTMLElement>, cancelled = false) {
    const gesture = marqueeGesture.current;
    if (!gesture || gesture.pointerId !== event.pointerId) return;

    if (cancelled && gesture.active) setSelected(new Set(gesture.initialSelection));
    else if (!gesture.active && !gesture.additive) setSelected(new Set());
    marqueeGesture.current = null;
    setSelectionBox(null);
    if (event.currentTarget.hasPointerCapture?.(event.pointerId)) {
      event.currentTarget.releasePointerCapture(event.pointerId);
    }
  }

  async function logout() {
    try {
      await deleteSession();
    } finally {
      expireSession();
    }
  }

  if (auth === "checking") {
    return <main className="loading-screen"><span className="spinner" aria-label="正在加载" /></main>;
  }
  if (auth === "required") {
    return <TokenPanel onAuthenticate={authenticate} />;
  }

  return (
    <div className={`app-shell${selected.size > 0 ? " app-shell--selecting" : ""}`}>
      <GlobalUploadProgress tasks={uploadTasks} />
      <header className="topbar">
        <div className="brand"><ImageIcon /><span>PocketIMG</span></div>
        <nav className="range-switch" aria-label="时间范围">
          {RANGE_OPTIONS.map((option) => (
            <button key={option.value} type="button" className={range === option.value ? "is-active" : ""} onClick={() => setRange(option.value)}>
              {option.label}
            </button>
          ))}
        </nav>
        <div className="topbar__actions">
          {account?.is_admin ? <button className="icon-button" type="button" aria-label="用户管理" onClick={() => setAdminOpen(true)}><UsersIcon /></button> : null}
          {clientSetup ? (
            <button
              className={`client-setup-trigger${clientSetup.token_configured ? "" : " needs-credential"}`}
              type="button"
              aria-label="连接 Mac 客户端"
              onClick={() => setClientSetupOpen(true)}
            >
              <LaptopIcon />
              <span>连接 Mac</span>
              {!clientSetup.token_configured ? <small>尚未生成凭证</small> : null}
            </button>
          ) : null}
          {!clientSetup ? (
            <>
              <button className="icon-button" type="button" aria-label="设置 Token" onClick={() => setSettingsOpen(true)}><KeyIcon /></button>
              <button className="icon-button" type="button" aria-label="退出会话" onClick={() => void logout()}><LogoutIcon /></button>
            </>
          ) : null}
        </div>
      </header>

      <main
        className={`gallery-shell${dragOver ? " gallery-shell--drag-over" : ""}`}
        onDragEnter={handleDragEnter}
        onDragOver={handleDragOver}
        onDragLeave={handleDragLeave}
        onDrop={handleDrop}
      >
        <div className="paste-line">
          <kbd>{IS_APPLE_PLATFORM ? "⌘" : "Ctrl"}</kbd><span>+</span><kbd>V</kbd>
          <span>粘贴、拖拽图片或 MP4 视频，或</span>
          <button className="paste-line__upload" type="button" onClick={() => uploadInput.current?.click()}>选择文件</button>
        </div>
        <div className="mobile-upload">
          <button className="primary-button" type="button" onClick={() => uploadInput.current?.click()}>点击上传</button>
          <input
            ref={uploadInput}
            type="file"
            accept="image/*,video/mp4"
            multiple
            hidden
            aria-label="选择上传的图片或 MP4 视频"
            onChange={(event) => {
              const files = Array.from(event.currentTarget.files ?? []);
              event.currentTarget.value = "";
              enqueueFiles(files);
            }}
          />
        </div>
        {galleryError ? (
          <div className="state-panel state-panel--error" role="alert">
            <span className="state-panel__mark"><AlertIcon /></span>
            <div className="state-panel__copy">
              <h1>暂时无法加载</h1>
              <p>图库连接遇到问题，请稍后重试。</p>
              <small>{galleryError}</small>
            </div>
            <button className="primary-button state-panel__retry" type="button" onClick={() => void refresh(range)}>重新加载</button>
          </div>
        ) : null}
        {!galleryError && loading && images.length === 0 ? <div className="gallery-loading"><span className="spinner" /></div> : null}
        {!galleryError && loading && images.length > 0 ? (
          <div className="gallery-refreshing" role="status" aria-label="正在刷新图库"><span className="spinner" /></div>
        ) : null}
        {!galleryError && !loading && images.length === 0 ? (
          <div className="empty-gallery"><ImageIcon /><p>粘贴第一张图片或视频</p></div>
        ) : null}
        {images.length > 0 ? (
          <section
            ref={gallerySelectionSurface}
            className={`image-timeline${loading ? " image-timeline--loading" : ""}${selectionBox ? " image-timeline--selecting" : ""}`}
            aria-label="图库"
            onPointerDown={beginMarqueeSelection}
            onPointerMove={updateMarqueeSelection}
            onPointerUp={(event) => finishMarqueeSelection(event)}
            onPointerCancel={(event) => finishMarqueeSelection(event, true)}
          >
            {groupedImages.map((group) => (
              <div className="timeline-group" key={group.key}>
                <header className="timeline-group__label">
                  <strong>{group.label}</strong>
                  <span>{group.images.length} 项</span>
                </header>
                <div className="image-grid">
                  {group.images.map((image) => (
                    <ImageCard
                      key={image.id}
                      image={image}
                      selected={selected.has(image.id)}
                      selectionMode={selected.size > 0}
                      onOpen={setPreview}
                      onCopy={copyImage}
                      onDelete={removeSingleImage}
                      onLongSelect={longSelectImage}
                      onToggleSelect={toggleSelected}
                    />
                  ))}
                </div>
              </div>
            ))}
            {selectionBox ? (
              <div
                className="marquee-selection"
                aria-hidden="true"
                style={{
                  left: selectionBox.left,
                  top: selectionBox.top,
                  width: selectionBox.width,
                  height: selectionBox.height,
                }}
              />
            ) : null}
          </section>
        ) : null}
        {images.length >= 100 ? <p className="list-limit">当前显示最近 100 项</p> : null}
      </main>

      {selected.size > 0 ? (
        <div className="selection-toolbar" role="toolbar" aria-label="批量操作">
          <strong aria-label={`已选择 ${selected.size} 项媒体`}>已选 {selected.size} 项</strong>
          <span className="selection-toolbar__divider" aria-hidden="true" />
          <button type="button" disabled={selected.size === images.length} onClick={() => setSelected(new Set(images.map((image) => image.id)))}>全选</button>
          <button className="selection-toolbar__danger" type="button" onClick={() => void removeImages(Array.from(selected))}><TrashIcon />删除</button>
          <button type="button" onClick={() => setSelected(new Set())}>完成</button>
        </div>
      ) : null}

      {preview ? (
        <ImagePreview
          image={preview}
          onClose={() => setPreview(null)}
          onCopy={() => void copyImage(preview)}
          onDelete={() => void removeImages([preview.id])}
          onPrevious={previewIndex > 0 ? () => setPreview(images[previewIndex - 1]) : undefined}
          onNext={previewIndex >= 0 && previewIndex < images.length - 1 ? () => setPreview(images[previewIndex + 1]) : undefined}
        />
      ) : null}
      {!clientSetup && settingsOpen ? <TokenPanel modal onClose={() => setSettingsOpen(false)} onAuthenticate={authenticate} /> : null}
      {adminOpen ? <AdminPanel onClose={() => setAdminOpen(false)} onSessionExpired={expireSession} onNotify={notify} /> : null}
      {clientSetup && clientSetupOpen ? (
        <ClientSetupGuide
          setup={clientSetup}
          onClose={() => setClientSetupOpen(false)}
          onTokenConfigured={(configured) => setClientSetup((current) => current ? { ...current, token_configured: configured } : null)}
          onSessionExpired={expireSession}
          onNotify={notify}
        />
      ) : null}
      {toast ? <div key={toast.id} className={`toast${toast.error ? " toast--error" : ""}`} role="status">{toast.message}</div> : null}
    </div>
  );
}
