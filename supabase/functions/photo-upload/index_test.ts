// Unit tests for photo-upload (R-341): the decoded size is
// rejected from the base64 length before decoding, malformed
// base64 is refused, and the magic bytes must match the
// filename extension. The Supabase client is faked.
import {
  assertEquals,
  assertTrue,
  FakeDb,
  postRequest,
  proofHeaders,
  responseJson,
} from "../_shared/test_helpers.ts";
import { PHOTO_UPLOAD_PATH } from "../_shared/device_auth.ts";

Deno.env.set("PARADISE_EDGE_TEST_MODE", "1");
const { handleRequest, decodedBase64Size, detectImageKind } = await import(
  "./index.ts"
);

const PROPERTY_ID = "22222222-2222-4222-8222-222222222222";

const JPEG_BYTES = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3, 4]);
const PNG_BYTES = new Uint8Array([
  0x89,
  0x50,
  0x4e,
  0x47,
  0x0d,
  0x0a,
  0x1a,
  0x0a,
  1,
  2,
]);
const WEBP_BYTES = new Uint8Array([
  0x52,
  0x49,
  0x46,
  0x46,
  0,
  0,
  0,
  0,
  0x57,
  0x45,
  0x42,
  0x50,
]);

function toBase64(bytes: Uint8Array): string {
  return btoa(String.fromCharCode(...bytes));
}

async function upload(
  db: FakeDb,
  filename: string,
  contentBase64: string,
): Promise<{ status: number; json: Record<string, unknown> }> {
  const body = JSON.stringify({
    property_id: PROPERTY_ID,
    filename,
    content_base64: contentBase64,
  });
  const headers = await proofHeaders(PHOTO_UPLOAD_PATH, body);
  const response = await handleRequest(
    postRequest(PHOTO_UPLOAD_PATH, body, headers),
    db,
  );
  return { status: response.status, json: await responseJson(response) };
}

function seededDb(): FakeDb {
  const db = new FakeDb();
  db.seed("properties", [{ id: PROPERTY_ID }]);
  return db;
}

Deno.test("decodedBase64Size computes the size without decoding", () => {
  assertEquals(decodedBase64Size(toBase64(JPEG_BYTES)), 8, "jpeg size");
  assertEquals(decodedBase64Size("QQ=="), 1, "double padding");
  assertEquals(decodedBase64Size("QUE="), 2, "single padding");
  assertEquals(decodedBase64Size("QUFB"), 3, "no padding");
  for (
    const bad of ["", "QQ", "Q Q=", "QQ==QQ==", "QQ==\n", "****", "QQ="]
  ) {
    assertEquals(
      decodedBase64Size(bad),
      null,
      `${JSON.stringify(bad)} is not well-formed base64`,
    );
  }
});

Deno.test("detectImageKind reads the magic bytes", () => {
  assertEquals(detectImageKind(JPEG_BYTES), "jpeg", "jpeg magic");
  assertEquals(detectImageKind(PNG_BYTES), "png", "png magic");
  assertEquals(detectImageKind(WEBP_BYTES), "webp", "webp magic");
  assertEquals(
    detectImageKind(new Uint8Array([1, 2, 3])),
    null,
    "unknown magic",
  );
});

Deno.test("a JPEG named .jpg uploads under a random name", async () => {
  const db = seededDb();
  const { status, json } = await upload(
    db,
    "photo.jpg",
    toBase64(JPEG_BYTES),
  );
  assertEquals(status, 200, "upload succeeds");
  const ref = json.ref as string;
  assertTrue(
    ref.startsWith(`property-photos/${PROPERTY_ID}/`) &&
      ref.endsWith(".jpg"),
    "ref is inside the property folder with the jpg extension",
  );
  assertEquals(db.storageUploads[0].contentType, "image/jpeg", "jpeg type");
});

Deno.test("a PNG named .jpg is rejected: content must match the extension", async () => {
  const db = seededDb();
  const { status } = await upload(db, "photo.jpg", toBase64(PNG_BYTES));
  assertEquals(status, 400, "mismatched content is 400");
  assertEquals(db.storageObjects.size, 0, "nothing was stored");
});

Deno.test("a WebP named .webp uploads; named .png it is rejected", async () => {
  const db = seededDb();
  const good = await upload(db, "photo.webp", toBase64(WEBP_BYTES));
  assertEquals(good.status, 200, "webp in .webp succeeds");
  const bad = await upload(db, "photo.png", toBase64(WEBP_BYTES));
  assertEquals(bad.status, 400, "webp in .png is 400");
});

Deno.test("an oversize photo is rejected from the base64 length", async () => {
  const db = seededDb();
  // 5 MiB + 3 bytes of base64 text: the handler must reject
  // it by length, before decoding (the content is not a real
  // image, so a decode-first check would fail differently).
  const oversize = "QUFB".repeat(Math.ceil((5 * 1024 * 1024 + 3) / 3));
  const { status, json } = await upload(db, "photo.jpg", oversize);
  assertEquals(status, 400, "oversize photo is 400");
  assertEquals(
    (json.errors as string[])[0],
    "photo must be at most 5 MB",
    "the size error fires, not the image-kind error",
  );
  assertEquals(db.storageObjects.size, 0, "nothing was stored");
});

Deno.test("malformed base64 is rejected", async () => {
  const db = seededDb();
  const { status } = await upload(db, "photo.jpg", "not base64!!");
  assertEquals(status, 400, "malformed base64 is 400");
  assertEquals(db.storageObjects.size, 0, "nothing was stored");
});

Deno.test("an unknown property is a 404 and stores nothing", async () => {
  const db = new FakeDb();
  const { status } = await upload(db, "photo.jpg", toBase64(JPEG_BYTES));
  assertEquals(status, 404, "unknown property is 404");
  assertEquals(db.storageObjects.size, 0, "nothing was stored");
});

Deno.test("photo upload is refused with 409 during a wipe (F-24)", async () => {
  const db = seededDb();
  db.seed("wipe_operations", [{
    id: "op-wipe",
    device_id: "device",
    state: "pending",
    updated_at: new Date().toISOString(),
  }]);
  const { status } = await upload(db, "photo.jpg", toBase64(JPEG_BYTES));
  assertEquals(status, 409, "wipe guard refuses the upload");
  assertEquals(db.storageObjects.size, 0, "no object stored");
});
