import { memo, useEffect, useRef, useState, type KeyboardEvent, type PointerEvent } from "react";
import { CheckIcon, CopyIcon, TrashIcon } from "../icons";
import type { ImageItem } from "../types";

interface ImageCardProps {
  image: ImageItem;
  selected: boolean;
  selectionMode: boolean;
  onOpen: (image: ImageItem) => void;
  onCopy: (image: ImageItem) => void;
  onDelete: (id: string) => void;
  onLongSelect: (id: string) => void;
  onToggleSelect: (id: string) => void;
}

export const ImageCard = memo(function ImageCard({ image, selected, selectionMode, onOpen, onCopy, onDelete, onLongSelect, onToggleSelect }: ImageCardProps) {
  const timer = useRef<number | undefined>(undefined);
  const cardRef = useRef<HTMLElement | null>(null);
  const origin = useRef({ x: 0, y: 0 });
  const suppressClick = useRef(false);
  const isVideo = image.media_type === "video/mp4";
  const displayURL = image.display_url ?? image.url;
  const [videoVisible, setVideoVisible] = useState(
    () => !isVideo || typeof IntersectionObserver === "undefined",
  );

  function cancelLongPress() {
    if (timer.current !== undefined) window.clearTimeout(timer.current);
    timer.current = undefined;
  }

  useEffect(() => cancelLongPress, []);

  useEffect(() => {
    if (!isVideo || videoVisible || typeof IntersectionObserver === "undefined") return;
    const node = cardRef.current;
    if (!node) return;
    const observer = new IntersectionObserver(
      (entries) => {
        if (entries.some((entry) => entry.isIntersecting)) {
          setVideoVisible(true);
          observer.disconnect();
        }
      },
      { rootMargin: "200px" },
    );
    observer.observe(node);
    return () => observer.disconnect();
  }, [isVideo, videoVisible]);

  function pointerDown(event: PointerEvent<HTMLElement>) {
    if (event.button !== 0) return;
    origin.current = { x: event.clientX, y: event.clientY };
    suppressClick.current = false;
    timer.current = window.setTimeout(() => {
      suppressClick.current = true;
      onLongSelect(image.id);
    }, 500);
  }

  function pointerMove(event: PointerEvent<HTMLElement>) {
    if (Math.abs(event.clientX - origin.current.x) > 8 || Math.abs(event.clientY - origin.current.y) > 8) cancelLongPress();
  }

  function activate() {
    if (suppressClick.current) {
      suppressClick.current = false;
      return;
    }
    if (selectionMode) onToggleSelect(image.id);
    else onOpen(image);
  }

  function keyDown(event: KeyboardEvent<HTMLElement>) {
    if (event.key === "Enter" || event.key === " ") {
      event.preventDefault();
      activate();
    }
  }

  return (
    <article
      ref={cardRef}
      className={`image-card${selected ? " image-card--selected" : ""}`}
      data-image-id={image.id}
      tabIndex={0}
      role="button"
      aria-pressed={selectionMode ? selected : undefined}
      onPointerDown={pointerDown}
      onPointerMove={pointerMove}
      onPointerUp={cancelLongPress}
      onPointerCancel={cancelLongPress}
      onClick={activate}
      onKeyDown={keyDown}
    >
      <div className="image-card__media">
        {isVideo ? (
          <video
            src={videoVisible ? displayURL : undefined}
            poster={image.thumbnail_url !== displayURL ? image.thumbnail_url : undefined}
            muted
            preload={videoVisible ? "metadata" : "none"}
            playsInline
            draggable={false}
          />
        ) : <img src={image.thumbnail_url} alt="" loading="lazy" draggable={false} />}
        {selected ? <span className="selection-mark"><CheckIcon /></span> : null}
        {isVideo
          ? <span className="media-type-mark">视频</span>
          : image.animated ? <span className="media-type-mark">GIF</span> : null}
        {!selectionMode ? (
          <div className="image-card__actions" onClick={(event) => event.stopPropagation()} onPointerDown={(event) => event.stopPropagation()}>
            <button className="icon-button" type="button" aria-label="复制媒体链接" onClick={() => onCopy(image)}><CopyIcon /></button>
            <button className="icon-button icon-button--danger" type="button" aria-label="永久删除媒体" onClick={() => onDelete(image.id)}><TrashIcon /></button>
          </div>
        ) : null}
      </div>
    </article>
  );
});
