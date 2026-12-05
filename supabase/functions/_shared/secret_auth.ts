/** Constant-time string comparison in UTF-8 bytes (replaces !== on shared secrets). */
export function timingSafeEqual(a: string, b: string): boolean {
  const enc = new TextEncoder();
  const ab = enc.encode(a);
  const bb = enc.encode(b);
  const len = Math.max(ab.length, bb.length);
  let diff = ab.length ^ bb.length;
  for (let i = 0; i < len; i++) {
    diff |= (ab[i] ?? 0) ^ (bb[i] ?? 0);
  }
  return diff === 0;
}

/** Verifies the `x-import-secret` request header in constant time when a non-empty secret is configured. */
export function hasValidImportSecret(
  req: Request,
  expectedSecret: string | undefined | null,
): boolean {
  if (!expectedSecret) return false;
  const presented = req.headers.get("x-import-secret");
  if (!presented) return false;
  return timingSafeEqual(presented, expectedSecret);
}
