// Unit tests for supabase/functions/_shared/http.ts (R-341):
// body size limits and safe storage paths. No network, no
// database.
import { isSafeObjectPath, readBodyWithLimit } from "./http.ts";
import { assertEquals, assertTrue } from "./test_helpers.ts";

Deno.test("readBodyWithLimit returns a body at the limit", async () => {
  const req = new Request("https://example.com/", {
    method: "POST",
    body: "x".repeat(100),
  });
  assertEquals(
    await readBodyWithLimit(req, 100),
    "x".repeat(100),
    "body exactly at the limit is accepted",
  );
});

Deno.test("readBodyWithLimit rejects an oversize body while reading", async () => {
  const req = new Request("https://example.com/", {
    method: "POST",
    body: "x".repeat(101),
  });
  assertEquals(
    await readBodyWithLimit(req, 100),
    null,
    "body one byte over the limit is rejected",
  );
});

Deno.test("readBodyWithLimit rejects a declared oversize Content-Length", async () => {
  const req = new Request("https://example.com/", {
    method: "POST",
    headers: { "Content-Length": "999999" },
    body: "{}",
  });
  assertEquals(
    await readBodyWithLimit(req, 100),
    null,
    "declared oversize is rejected without trusting the body",
  );
});

Deno.test("readBodyWithLimit preserves UTF-8 text exactly", async () => {
  const body = JSON.stringify({ title: "ملک نمونه" });
  const req = new Request("https://example.com/", {
    method: "POST",
    body,
  });
  assertEquals(
    await readBodyWithLimit(req, 1024),
    body,
    "the raw body text round-trips for the device proof",
  );
});

Deno.test("isSafeObjectPath accepts plain object paths", () => {
  assertTrue(
    isSafeObjectPath("11111111-1111-4111-8111-111111111111/photo.jpg"),
    "uuid folder + file is safe",
  );
  assertTrue(isSafeObjectPath("photo.jpg"), "bare file name is safe");
});

Deno.test("isSafeObjectPath rejects traversal and backslashes", () => {
  for (
    const path of [
      "../secret.jpg",
      "uuid/../../secret.jpg",
      "uuid/..\\secret.jpg",
      "uuid\\photo.jpg",
      "/photo.jpg",
      "uuid//photo.jpg",
      "uuid/",
      "",
      "uuid/photo..jpg",
    ]
  ) {
    assertEquals(
      isSafeObjectPath(path),
      false,
      `path ${JSON.stringify(path)} is rejected`,
    );
  }
});
