/// <reference types="node" />
// Types of the media planning entry, CONTRACT.md §5a.
export type ImageFormat = 'png' | 'jpeg' | 'gif' | 'webp';
export type VideoFormat = 'mp4' | 'mov' | 'webm' | 'mkv' | 'avi';
export type MediaKind = { kind: 'image'; format: ImageFormat } | { kind: 'video'; format: VideoFormat };
export interface Size { w: number; h: number }

export interface TargetFacts { kind: 'image' | 'video'; name: string; ext?: string }
export interface Facts extends TargetFacts {
  format: ImageFormat | VideoFormat;
  width: number;
  height: number;
  durationS?: number;
  rotation?: number;
  bytes?: number;
}
export interface PlanOptions { longEdge?: number; everyS?: number; maxFrames?: number; scene?: boolean; maxBytes?: number }

export interface ImagePlan {
  kind: 'image';
  outputs: { rel: string }[];
  source: Size;
  scale: Size;
  resized: boolean;
  same: boolean;
  steps: { longEdge: number; w: number; h: number; resized: boolean }[];
  quality: number;
  maxBytes: number;
}
export interface VideoPlan {
  kind: 'video';
  dir: string;
  outputs: { rel: string; t: number | null }[];
  source: Size;
  scale: Size;
  resized: boolean;
  interval: number | null;
  scene: boolean;
}

export function kindOf(head: Buffer): MediaKind | null;
export function target(facts: TargetFacts, opts?: { longEdge?: number }): string | null;
export function plan(facts: Facts, opts?: PlanOptions): ImagePlan | VideoPlan | { refused: 'not-media' | 'no-probe' | 'copy-unfit' };
export function figureLine(bytesIn: number, bytesOut: number, frames: number): string;
export function shrinkFigure(bytesIn: number, bytesOut: number, longEdge: number, backend?: string | null): string;
export function imageLine(name: string, bytesIn: number, bytesOut: number, longEdge: number, backend?: string | null): string;
export function sameLine(name: string, bytesIn: number, longEdge: number): string;
export const LONG_EDGE: number;
export const EVERY_S: number;
export const MAX_FRAMES: number;
export const MAX_BYTES: number;
export const QUALITY: number;
