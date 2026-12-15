// Unit tests for share-links, public-share and photo-url
// path safety (R-341): `..` and backslash photo paths are
// rejected at link creation, skipped at public read, and
// rejected at photo-url — the same rule everywhere. Errors
// are generic. The Supabase client is faked.
import {
  assertEquals,
  assertNotIncludes,
  assertTrue,
  FakeDb,
  postRequest,
  proofHeaders,
  responseJson,
  type Row,
} from "../_shared/test_helpers.ts";
import { PHOTO_URL_PATH, SHARE_LINKS_PATH } from "../_shared/device_auth.ts";

Deno.env.set("PARADISE_EDGE_TEST_MODE", "1");
const shareLinks = await import("./index.ts");
const publicShare = await import("../public-share/index.ts");
const photoUrl = await import("../photo-url/index.ts");

const PROPERTY_ID = "22222222-2222-4222-8222-222222222222";
const OTHER_PROPERTY_ID = "33333333-3333-4333-8333-333333333333";
const GOOD_FILE = "44444444-4444-4444-8444-444444444444.jpg";
const GOOD_PATH = `property-photos/${PROPERTY_ID}/${GOOD_FILE}`;

function seededDb(): FakeDb {
  const db = new FakeDb();
  db.seed("properties", [{ id: PROPERTY_ID, photo_urls: [GOOD_PATH] }]);
  db.storageObjects.add(`${PROPERTY_ID}/${GOOD_FILE}`);
  return db;
}

async function createLink(
  db: FakeDb,
  photoPaths: string[],
): Promise<{ status: number; json: Record<string, unknown> }> {
  const body = JSON.stringify({
    action: "create",
    property_id: PROPERTY_ID,
    expires_at: null,
    allow_location: false,
    photo_paths: photoPaths,
  });
  const headers = await proofHeaders(SHARE_LINKS_PATH, body);
  const response = await shareLinks.handleRequest(
    postRequest(SHARE_LINKS_PATH, body, headers),
    db,
  );
  return { status: response.status, json: await responseJson(response) };
}

Deno.test("share-links create accepts the property's own photo path", async () => {
  const db = seededDb();
  const { status, json } = await createLink(db, [GOOD_PATH]);
  assertEquals(status, 200, "create succeeds");
  assertTrue(json.link !== undefined, "a link is returned");
  assertEquals(db.rows("share_links").length, 1, "link stored");
});

Deno.test("share-links create rejects .. and backslash photo paths", async () => {
  for (
    const badPath of [
      `property-photos/${PROPERTY_ID}/../${OTHER_PROPERTY_ID}/photo.jpg`,
      `property-photos/${PROPERTY_ID}/..\\secret.jpg`,
      `property-photos/${PROPERTY_ID}\\photo.jpg`,
      `property-photos/${OTHER_PROPERTY_ID}/photo.jpg`,
      `property-photos/${PROPERTY_ID}//photo.jpg`,
    ]
  ) {
    const db = seededDb();
    const { status } = await createLink(db, [badPath]);
    assertEquals(status, 400, `${badPath} is rejected`);
    assertEquals(db.rows("share_links").length, 0, "no link was stored");
  }
});

Deno.test("share-links create caps the photo_paths count", async () => {
  const db = seededDb();
  const paths = Array.from(
    { length: 101 },
    (_, i) => `property-photos/${PROPERTY_ID}/photo-${i}.jpg`,
  );
  const { status } = await createLink(db, paths);
  assertEquals(status, 400, "101 photo paths is 400");
  assertEquals(db.rows("share_links").length, 0, "no link was stored");
});

Deno.test("share-links failures are generic, with no database text", async () => {
  const db = seededDb();
  db.failNext({
    table: "share_links",
    op: "insert",
    message: "duplicate key value violates share_links_token_key",
  });
  const { status, json } = await createLink(db, [GOOD_PATH]);
  assertEquals(status, 500, "insert failure is 500");
  assertNotIncludes(
    JSON.stringify(json),
    "share_links_token_key",
    "raw database error text never reaches the client",
  );
});

Deno.test("public-share signs only safe paths inside the link's property", async () => {
  const db = new FakeDb(false);
  db.seed("properties", [{
    id: PROPERTY_ID,
    type: "apartment",
    purpose: "sale",
    title: "Sample",
    province: "اردبیل",
    city: "سرعین",
    status: "available",
    photo_urls: [GOOD_PATH],
  }]);
  db.seed("share_links", [{
    id: "link-1",
    property_id: PROPERTY_ID,
    token: "a".repeat(32),
    enabled: true,
    expires_at: null,
    allow_location: false,
    photo_paths: [
      GOOD_PATH,
      `property-photos/${PROPERTY_ID}/../${OTHER_PROPERTY_ID}/photo.jpg`,
      `property-photos/${PROPERTY_ID}\\photo.jpg`,
      `property-photos/${OTHER_PROPERTY_ID}/photo.jpg`,
    ],
  }]);
  db.storageObjects.add(`${PROPERTY_ID}/${GOOD_FILE}`);
  db.storageObjects.add(`${OTHER_PROPERTY_ID}/photo.jpg`);
  const response = await publicShare.handleRequest(
    new Request(
      `https://example.com/functions/v1/public-share?token=${"a".repeat(32)}`,
    ),
    db,
  );
  assertEquals(response.status, 200, "public share succeeds");
  const json = await responseJson(response);
  const photos = json.photos as string[];
  assertEquals(photos.length, 1, "only the one safe photo is signed");
  assertTrue(
    photos[0].includes(`${PROPERTY_ID}/${GOOD_FILE}`),
    "the signed photo is the property's own",
  );
  // R-346: structured header fields for the redesigned page.
  assertEquals(json.city, "سرعین، اردبیل", "city line is structured");
  assertEquals(json.purpose, "فروش", "purpose badge is structured");
  assertEquals(json.status, "فعال", "status badge is structured");
});

Deno.test("public-share answers the same 404 for an overlong token", async () => {
  const db = new FakeDb(false);
  const response = await publicShare.handleRequest(
    new Request(
      `https://example.com/functions/v1/public-share?token=${"a".repeat(500)}`,
    ),
    db,
  );
  assertEquals(response.status, 404, "overlong token is the generic 404");
});

Deno.test("photo-url rejects traversal refs and signs plain refs", async () => {
  const db = seededDb();
  async function sign(ref: string): Promise<number> {
    const body = JSON.stringify({ ref });
    const headers = await proofHeaders(PHOTO_URL_PATH, body);
    const response = await photoUrl.handleRequest(
      postRequest(PHOTO_URL_PATH, body, headers),
      db,
    );
    return response.status;
  }
  assertEquals(await sign(GOOD_PATH), 200, "plain ref signs");
  assertEquals(
    await sign(`property-photos/${PROPERTY_ID}/../secret.jpg`),
    400,
    ".. ref is 400",
  );
  assertEquals(
    await sign(`property-photos/${PROPERTY_ID}\\photo.jpg`),
    400,
    "backslash ref is 400",
  );
  const rows: Row[] = db.rows("properties");
  assertEquals(rows.length, 1, "seed untouched");
});

Deno.test("share-links create without expires_at defaults to 7 days (R-357)", async () => {
  const db = seededDb();
  const before = Date.now();
  const body = JSON.stringify({
    action: "create",
    property_id: PROPERTY_ID,
    allow_location: false,
    photo_paths: [],
  });
  const headers = await proofHeaders(SHARE_LINKS_PATH, body);
  const response = await shareLinks.handleRequest(
    postRequest(SHARE_LINKS_PATH, body, headers),
    db,
  );
  assertEquals(response.status, 200, "create succeeds");
  const row = db.rows("share_links")[0];
  const expires = Date.parse(row.expires_at as string);
  const sevenDays = 7 * 24 * 60 * 60 * 1000;
  assertTrue(
    expires >= before + sevenDays && expires <= Date.now() + sevenDays,
    "absent expiry defaults to 7 days, never never-expiring",
  );
});

Deno.test("share-links explicit null expiry stays never-expiring (owner choice)", async () => {
  const db = seededDb();
  const { status } = await createLink(db, [GOOD_PATH]);
  assertEquals(status, 200, "create succeeds");
  assertEquals(
    db.rows("share_links")[0].expires_at,
    null,
    "explicit null is the owner's never-expiring choice",
  );
});

Deno.test("share-links finite expiry over one year is rejected (Low)", async () => {
  const db = seededDb();
  const body = JSON.stringify({
    action: "create",
    property_id: PROPERTY_ID,
    expires_at: new Date(Date.now() + 400 * 86400000).toISOString(),
    allow_location: false,
    photo_paths: [],
  });
  const headers = await proofHeaders(SHARE_LINKS_PATH, body);
  const response = await shareLinks.handleRequest(
    postRequest(SHARE_LINKS_PATH, body, headers),
    db,
  );
  assertEquals(response.status, 400, "over-cap expiry rejected");
  assertEquals(db.rows("share_links").length, 0, "nothing stored");
});

Deno.test("share-links create returns a fragment-token URL (Low)", async () => {
  const db = seededDb();
  const { status, json } = await createLink(db, [GOOD_PATH]);
  assertEquals(status, 200, "create succeeds");
  const link = json.link as Record<string, unknown>;
  const url = link.url as string;
  assertTrue(url.includes("/share/#token="), "token rides in the fragment");
  assertTrue(!url.includes("?token="), "token never in the query");
});

Deno.test("share-links list is bounded by limit/offset (Low)", async () => {
  const db = seededDb();
  for (let i = 0; i < 3; i++) await createLink(db, []);
  const body = JSON.stringify({
    action: "list",
    property_id: PROPERTY_ID,
    limit: 2,
    offset: 0,
  });
  const headers = await proofHeaders(SHARE_LINKS_PATH, body);
  const response = await shareLinks.handleRequest(
    postRequest(SHARE_LINKS_PATH, body, headers),
    db,
  );
  assertEquals(response.status, 200, "list succeeds");
  const links = (await responseJson(response)).links as unknown[];
  assertEquals(links.length, 2, "limit bounds the page");
});

Deno.test("public-share rate limit answers 429 (Low)", async () => {
  const db = new FakeDb(false);
  db.seed(
    "rate_events",
    Array.from({ length: 120 }, () => ({
      kind: "public_share",
      rate_key: "unknown",
      created_at: new Date().toISOString(),
    })),
  );
  const response = await publicShare.handleRequest(
    new Request(
      `https://example.com/functions/v1/public-share?token=${"a".repeat(32)}`,
    ),
    db,
  );
  assertEquals(response.status, 429, "over the per-source limit");
  assertEquals(response.headers.get("Retry-After"), "60", "retry hint");
});

Deno.test("public-share never displays a negative stored price (Low)", async () => {
  const db = new FakeDb(false);
  db.seed("properties", [{
    id: PROPERTY_ID,
    type: "apartment",
    purpose: "sale",
    title: "Sample",
    province: "اردبیل",
    city: "سرعین",
    status: "available",
    total_price_rial: -500000000,
    photo_urls: [],
  }]);
  db.seed("share_links", [{
    id: "link-neg",
    property_id: PROPERTY_ID,
    token: "b".repeat(32),
    enabled: true,
    expires_at: null,
    allow_location: false,
    photo_paths: [],
  }]);
  const response = await publicShare.handleRequest(
    new Request(
      `https://example.com/functions/v1/public-share?token=${"b".repeat(32)}`,
    ),
    db,
  );
  assertEquals(response.status, 200, "share opens");
  const json = await responseJson(response);
  const text = JSON.stringify(json);
  assertNotIncludes(text, "۵۰٬۰۰۰٬۰۰۰", "no absolute-value price shown");
});
