/// <reference types="node" />
// Types of the main entry, CONTRACT.md §1, §2 and §4. tests/slim-engines.mjs pins them to index.cjs.
export { spans, jsonBlobs } from './spans.cjs';

export type EngineId = 'json' | 'jsonl' | 'log' | 'html' | 'figma' | 'figma-nodes' | 'adf' | 'text' | 'a11y' | 'lint' | 'listing' | 'csv' | 'xml';
export type SniffEngine = EngineId | 'binary' | 'none';

export interface Hint {
  mime?: string;
  filename?: string;
  source?: string;
  variables?: object;
  focus?: string;
}

export interface Input {
  /** Bytes go in as a Buffer: a plain Uint8Array is serialized as an object. */
  data: string | Buffer | object;
  hint?: Hint;
}

/** Leave an option out rather than pass `undefined`: an explicit `undefined` is refused as `bad-option`. */
export interface Options {
  budgetBytes?: number | null;
  maxMs?: number;
  engines?: readonly EngineId[] | null;
  engine?: EngineId | null;
  profile?: 'default';
  plainBytes?: number;
  spillDir?: string;
  spillNames?: { original?: string; rows?: string; ids?: string };
  trace?: boolean;
  targetBytes?: number | null;
  maxInputBytes?: number;
  marker?: 'handle' | 'ccr';
}

export interface Stats { bytesIn: number; bytesOut: number; pct: number; ms: number; stages: string[] }
export interface Spill { kind: 'original'; payload: string; suggestedName: string }
export interface Part { kind: 'rows' | 'ids'; payload: string; suggestedName: string }
export interface Window { lines_total: number; lines_hidden: number; bytes_hidden: number }
export interface FigmaNodesMeta { nodes: number; hidden: number; folded: number }
export interface DiffMeta {
  hunks: { file: string; hunks: number; from: number; to: number }[];
  headers: { lines: number; from: number; to: number } | null;
}
export interface A11yMeta { format: 'playwright' | 'devtools'; nodes: number; folds: number; folded: number; imgs: number; cut: number }

export interface Result {
  v: 1;
  engine: SniffEngine;
  decision: 'compressed' | 'passthrough' | 'refused';
  reason?: string;
  format?: string;
  text: string;
  stats: Stats;
  spill?: Spill;
  parts?: Part[];
  window?: Window;
  meta?: FigmaNodesMeta | DiffMeta | A11yMeta;
  warnings: string[];
}

export interface Sniff { engine: SniffEngine; confidence: number; reason: string }
export interface EngineFlags { ext: '.json' | '.txt'; fit: boolean; stub: boolean; mcp: boolean }

export function compress(input: Input, options?: Options | null): Result;
export function sniff(input: Input): Sniff;
export function peek(text: string): { format: string; hint: string };
export const VERSION: 1;
export const ENGINES: EngineId[];
export const REGISTRY: Record<EngineId, EngineFlags>;
