// Unit tests for photo-delete (F-27/F-30): orphans only,
// exact reference shape, idempotent.
import {
  assertEquals,
  assertTrue,
  FakeDb,
  postRequest,
  proofHeaders,
  responseJson,
} from "../_shared/test_helpers.ts";
import { PHOTO_DELETE_PATH } from "../_shared/device_auth.ts";

Deno.env.set("PARADISE_EDGE_TEST_MODE", "1");
const { handleRequest } = await import("./index.ts");

const PROPERTY_ID = "22222222-2222-4222-8222-222222222222";
const REF = `property-photos/${PROPERTY_ID}/` +
  "33333333-3333-4333-8333-333333333333.jpg";
const OBJECT_PATH = REF.slice("property-photos/".length);

async function deleteRef(
  db: FakeDb,
  ref: string,
): Promise<{ status: number; json: Record<string, unknown> }> {
  const body = JSON.stringify({ ref });
  const headers = await proofHeaders(PHOTO_DELETE_PATH, body);
  const response = await handleRequest(
    postRequest(PHOTO_DELETE_PATH, body, headers),
    db,
  );
  return { status: response.status, json: await responseJson(response) };
}

Deno.test("an orphaned object is deleted", async () => {
  const db = new FakeDb();
  db.seed("properties", [{ id: PROPERTY_ID, photo_urls: [] }]);
  db.storageObjects.add(OBJECT_PATH);
  const { status } = await deleteRef(db, REF);
  assertEquals(status, 200, "delete succeeds");
  assertTrue(!db.storageObjects.has(OBJECT_PATH), "object gone");
});

Deno.test("a still-listed photo is refused with 409", async () => {
  const db = new FakeDb();
  db.seed("properties", [{ id: PROPERTY_ID, photo_urls: [REF] }]);
  db.storageObjects.add(OBJECT_PATH);
  const { status } = await deleteRef(db, REF);
  assertEquals(status, 409, "listed photo refused");
  assertTrue(db.storageObjects.has(OBJECT_PATH), "object kept");
});

Deno.test("a deleted property's orphan is deletable; missing is idempotent", async () => {
  const db = new FakeDb();
  const { status } = await deleteRef(db, REF);
  assertEquals(status, 200, "missing object still succeeds");
});

Deno.test("a crafted path is rejected", async () => {
  const db = new FakeDb();
  db.storageObjects.add("secret.jpg");
  const { status } = await deleteRef(db, "property-photos/secret.jpg");
  assertEquals(status, 400, "non-shaped ref is 400");
  assertTrue(db.storageObjects.has("secret.jpg"), "object kept");
});
