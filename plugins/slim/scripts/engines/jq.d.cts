// Types of the jq entry, CONTRACT.md §5b.
type Segment = string | null;

export interface Expr { terms: { segs: Segment[]; ops: ('keys' | 'length' | Segment[])[] }[]; identity: boolean }
export type Narrowed =
  | { decision: 'narrowed'; text: string; value: unknown; diags: string[] }
  | { decision: 'whole' }
  | { decision: 'refused'; reason: 'jq-unsupported' | 'jq-not-json' | 'number-precision' | 'jq-miss'; message: string };

export function narrow(text: string, src: string): Narrowed;
export function parse(src: string): Expr | { bad: string };
export function whole(expr: Expr | { bad: string }): boolean;
export function evaluate(root: unknown, expr: Expr): { ok: boolean; value: unknown; diags: string[] };
export const GRAMMAR: string;
