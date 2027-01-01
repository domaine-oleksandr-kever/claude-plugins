/// <reference types="node" />
// Types of the media backend entry, CONTRACT.md §5a.
import type { ImageFormat, PlanOptions, Size, VideoFormat } from './media.cjs';

type Env = Record<string, string | undefined>;
export type Backend =
  | { name: 'ffmpeg'; ffmpeg: string; ffprobe: string }
  | { name: 'sips'; sips: string }
  | { name: 'magick'; magick: string }
  | { name: 'js' };

export interface NormalizeOptions extends PlanOptions {
  /** The one path the caller permits: the first output, `target()` of the media entry. Anything else is refused as `write-denied`. */
  allowedOut: string;
  /** PATH finds the programs, SLIM_MEDIA_BACKEND forces one; default `process.env`. */
  env?: Env;
  timeoutMs?: number;
  reuse?: boolean;
  outDir?: string;
  outName?: string;
}

export interface Done {
  decision: 'compressed' | 'passthrough' | 'cached';
  figure: string;
  text: string;
  kind: 'image' | 'video';
  format: ImageFormat | VideoFormat;
  backend: Backend['name'];
  bytesIn: number;
  bytesOut: number;
  frames: number;
  outputs: { path: string; bytes: number; t?: number }[];
  source?: Size;
  scale?: Size;
}
export interface Refused {
  decision: 'refused';
  reason: string;
  figure: string;
  text: string;
  kind?: 'image' | 'video';
  format?: ImageFormat | VideoFormat;
  backend?: Backend['name'];
  bytesIn: number;
  bytesOut: 0;
  frames: 0;
  outputs: [];
}

export function normalize(file: string, opts: NormalizeOptions): Done | Refused;
export function backend(env: Env): Backend | null;
export function probe(be: Backend, file: string, env: Env, timeoutMs?: number): { width: number; height: number; durationS?: number; rotation?: number } | null;
export function headOf(file: string): Buffer | null;
export const NO_BACKEND: string;
export const FRAMES_MARK: string;
