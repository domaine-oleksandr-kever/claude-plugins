// Types of the spans entry, CONTRACT.md §5c.
export interface Span { start: number; end: number; kind: 'json' | 'jsonl' | 'log' | 'html' }

export function spans(text: string, opts?: { min?: number }): Span[];
export function jsonBlobs(text: string, min?: number): { blobs: { start: number; end: number }[]; openAt: number; bailed: boolean };
export const MIN: number;
