// Unit tests for photo-url (F-27): only an exact
// property-photo reference still listed on its property can
// be signed; orphans and crafted paths cannot.
import {
  assertEquals,
  FakeDb,
  postRequest,
  proofHeaders,
  responseJson,
} from "../_shared/test_helpers.ts";
import { PHOTO_URL_PATH } from "../_shared/device_auth.ts";

Deno.env.set("PARADISE_EDGE_TEST_MODE", "1");
const { handleRequest } = await import("./index.ts");

const PROPERTY_ID = "22222222-2222-4222-8222-222222222222";
const REF = `property-photos/${PROPERTY_ID}/` +
  "33333333-3333-4333-8333-333333333333.jpg";
const OBJECT_PATH = REF.slice("property-photos/".length);

async function sign(
  db: FakeDb,
  ref: string,
): Promise<{ status: number; json: Record<string, unknown> }> {
  const body = JSON.stringify({ ref });
  const headers = await proofHeaders(PHOTO_URL_PATH, body);
  const response = await handleRequest(
    postRequest(PHOTO_URL_PATH, body, headers),
    db,
  );
  return { status: response.status, json: await responseJson(response) };
}

Deno.test("a listed photo signs", async () => {
  const db = new FakeDb();
  db.seed("properties", [{ id: PROPERTY_ID, photo_urls: [REF] }]);
  db.storageObjects.add(OBJECT_PATH);
  const { status, json } = await sign(db, REF);
  assertEquals(status, 200, "sign succeeds");
  assertEquals(typeof json.url, "string", "url returned");
});

Deno.test("an orphaned photo does not sign (removed or deleted property)", async () => {
  const removed = new FakeDb();
  removed.seed("properties", [{ id: PROPERTY_ID, photo_urls: [] }]);
  removed.storageObjects.add(OBJECT_PATH);
  assertEquals(
    (await sign(removed, REF)).status,
    404,
    "removed photo is 404",
  );

  const deleted = new FakeDb();
  deleted.storageObjects.add(OBJECT_PATH);
  assertEquals(
    (await sign(deleted, REF)).status,
    404,
    "deleted property photo is 404",
  );
});

Deno.test("any other object path cannot be signed", async () => {
  const db = new FakeDb();
  db.seed("properties", [{ id: PROPERTY_ID, photo_urls: [REF] }]);
  db.storageObjects.add("secret.jpg");
  for (
    const bad of [
      "property-photos/secret.jpg",
      `property-photos/${PROPERTY_ID}/photo.jpg`,
      "property-photos/../secret.jpg",
    ]
  ) {
    assertEquals((await sign(db, bad)).status, 400, `rejects ${bad}`);
  }
});
