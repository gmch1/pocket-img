export type GalleryRange = "today" | "7d" | "30d" | "all";

export interface ImageItem {
  id: string;
  media_type: `image/${string}` | "video/mp4";
  width: number;
  height: number;
  byte_size: number;
  thumbnail_size: number;
  animated: boolean;
  created_at: string;
  url: string;
  display_url?: string;
  thumbnail_url: string;
}

export interface ClientSetupDownload {
  url: string;
  filename: string;
  version: string;
  sha256: string;
  architecture: string;
  minimum_macos: string;
  size_bytes: number;
}

export interface ClientSetup {
  mode: "fnos";
  app_version: string;
  management_url: string;
  service_url: string;
  token_configured: boolean;
  user: {
    space_id: string;
    display_name: string;
    is_admin: boolean;
  };
  download?: ClientSetupDownload;
}

export interface AccountInfo {
  space_id: string;
  is_admin: boolean;
  quota_bytes: number;
  used_bytes: number;
  image_count: number;
  retention_days: number;
  enabled: boolean;
  created_at?: string;
}

export interface GalleryResponse {
  images: ImageItem[];
  account: AccountInfo;
}

export interface CreatedUser {
  user: AccountInfo;
  token: string;
}

export type UploadState = "queued" | "optimizing" | "uploading" | "processing" | "done";

export interface UploadTask {
  id: string;
  progress: number;
  state: UploadState;
}
