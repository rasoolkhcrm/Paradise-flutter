// Shared HTTP hardening helpers for the Edge Functions
// (R-341): request body size limits, generic client errors with
// the detail kept in the server log, and safe storage paths.
//
// Every function reads its request body through
// readBodyWithLimit instead of req.text(): an unbounded body is
// a memory-exhaustion vector, and the device proof is computed
// over the raw body, so the limit must be enforced while
// reading, before the proof check hashes anything. A body over
// the limit is rejected with 413 and the nonce is never claimed,
// so a legitimate retry with a smaller body still works.

/**
 * Reads the request body as UTF-8 text, refusing more than
 * [maxBytes] bytes. The Content-Length header is checked first
 * (a declared oversize body is rejected without reading it),
 * then the stream is read chunk by chunk and aborted as soon
 * as the limit is exceeded, so a lying or missing
 * Content-Length cannot grow memory without bound. Returns
 * null when the body is over the limit.
 */
export async function readBodyWithLimit(
  req: Request,
  maxBytes: number,
): Promise<string | null> {
  const declared = req.headers.get("content-length");
  if (declared !== null) {
    const declaredBytes = Number(declared);
    if (Number.isFinite(declaredBytes) && declaredBytes > maxBytes) {
      return null;
    }
  }
  if (req.body === null) {
    return "";
  }
  const reader = req.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > maxBytes) {
      await reader.cancel().catch(() => {});
      return null;
    }
    chunks.push(value);
  }
  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  // The same UTF-8 decoding req.text() performs, so the device
  // proof (computed over the client's exact body text) still
  // verifies byte for byte on every well-formed request.
  return new TextDecoder().decode(bytes);
}

/**
 * Logs a database/storage error detail on the server only
 * (R-341): clients get a generic message, never raw database
 * error text (table names, constraint names, SQL fragments).
 * The context names the failed step; the error's own message
 * and code go to the function log, where the owner can read
 * them in the Supabase dashboard.
 */
export function logServerError(context: string, error: unknown): void {
  let detail = "unknown error";
  if (error instanceof Error) {
    detail = error.message;
  } else if (
    typeof error === "object" && error !== null && "message" in error
  ) {
    const message = (error as { message: unknown }).message;
    const rawCode = "code" in error
      ? (error as { code: unknown }).code
      : undefined;
    const code = typeof rawCode === "string" && rawCode.length > 0
      ? rawCode
      : "";
    detail = code.length > 0 ? `${code}: ${String(message)}` : String(message);
  } else if (typeof error === "string") {
    detail = error;
  }
  console.error(`${context}: ${detail}`);
}

/**
 * True when [path] is a plain storage object path: no `..`
 * traversal segment, no backslash (a Windows separator must
 * never reach the storage API), no empty segment (leading,
 * trailing or doubled slash), and no control characters. The
 * `..` check rejects the substring anywhere, exactly like
 * photo-url always did, so a crafted ref can never escape its
 * bucket or folder.
 */
export function isSafeObjectPath(path: string): boolean {
  if (path.length === 0 || path.length > 1024) return false;
  if (path.includes("..") || path.includes("\\")) return false;
  // deno-lint-ignore no-control-regex
  if (/[\u0000-\u001f\u007f]/.test(path)) return false;
  return path.split("/").every((segment) => segment.length > 0);
}

/**
 * Starts the function's HTTP server, except in unit tests.
 * Each function exports its handler (handleRequest) so tests
 * can import it with a mocked Supabase client; importing must
 * not bind a port, so the tests set PARADISE_EDGE_TEST_MODE=1
 * before importing. That variable must NEVER be set on the
 * deployed project: with it set, the function would not serve.
 * In production it is unset and Deno.serve runs as before.
 */
export function serveFunction(
  handler: (req: Request) => Promise<Response>,
): void {
  let testMode = false;
  try {
    testMode = Deno.env.get("PARADISE_EDGE_TEST_MODE") === "1";
  } catch (_) {
    // No env access: serve, the production behaviour.
    testMode = false;
  }
  if (!testMode) {
    Deno.serve(handler);
  }
}

/**
 * Stronger Authorization check (F-39): the gateway's JWT
 * verification is config-dependent, so handlers verify the
 * credential SHAPE themselves instead of "Bearer + length".
 * Accepted: a Supabase anon/authenticated JWT (three
 * base64url parts, alg HS256, role anon|authenticated, exp
 * in the future when present) or a new-style publishable key
 * (sb_publishable_...). The signature itself is still the
 * gateway's job (verify_jwt) — this layer only refuses
 * credentials that cannot be a project key at all, and a
 * service_role JWT is refused outright: it must never arrive
 * from a client.
 */
export function hasValidAuthorization(req: Request): boolean {
  const auth = req.headers.get("Authorization");
  if (auth === null || !auth.startsWith("Bearer ")) return false;
  const token = auth.slice("Bearer ".length).trim();
  if (/^sb_publishable_[A-Za-z0-9_-]{16,}$/.test(token)) return true;
  const parts = token.split(".");
  if (parts.length !== 3) return false;
  const decode = (part: string): Record<string, unknown> | null => {
    try {
      const base64 = part.replace(/-/g, "+").replace(/_/g, "/");
      const padded = base64 + "=".repeat((4 - base64.length % 4) % 4);
      const parsed: unknown = JSON.parse(atob(padded));
      return typeof parsed === "object" && parsed !== null
        ? parsed as Record<string, unknown>
        : null;
    } catch (_) {
      return null;
    }
  };
  const header = decode(parts[0]);
  const payload = decode(parts[1]);
  if (header === null || payload === null) return false;
  if (header.alg !== "HS256") return false;
  if (payload.role !== "anon" && payload.role !== "authenticated") {
    return false;
  }
  if (
    typeof payload.exp === "number" &&
    payload.exp * 1000 <= Date.now()
  ) {
    return false;
  }
  return /^[A-Za-z0-9_-]+$/.test(parts[2]) && parts[2].length >= 8;
}
