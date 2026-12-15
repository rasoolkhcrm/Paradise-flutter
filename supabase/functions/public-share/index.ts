// public-share Edge Function (Paradise-Flutter, D-031, P-01).
//
// The public customer read path for one shared property file
// (old R-046): the customer opens it WITHOUT an account, in any
// browser, and sees only public information and chosen photos.
// This function has verify_jwt FALSE on purpose — it is the public
// read path. The token in the URL is the only credential: it is a
// random 32-character secret, and the property id alone opens
// nothing.
//
// This function returns JSON ONLY (P-01). It used to return a
// full HTML page, but Supabase rewrites text/html responses to
// text/plain unless the project has a custom domain, so customers
// saw raw tags instead of a page. The page itself lives as a
// static file in the repo (docs/share/index.html, served by
// GitHub Pages): it reads the token from the URL, fetches this
// JSON, and renders it with textContent (never innerHTML). The
// JSON carries no markup, so nothing from the database can
// inject any.
//
// Visibility rules (old R-046, old R-120): the page shows the
// property type, purpose, title, province, city, area, rooms,
// floor, prices and description, plus the photos the manager chose
// for this link. Since R-346 (owner order 2026-12-14: the link
// page must look like the in-app property view) it also shows
// the status badge (فعال / فروخته‌شده / ...) as a structured
// field. It NEVER shows the owner, the file code, the
// street address or the coordinates. The
// coordinates (with an OpenStreetMap link) are included ONLY when
// the link's allow_location is true.
//
// Behaviour:
// - GET ?token=<token>. A missing, disabled or expired token, or a
//   link whose property is gone, returns the same JSON 404 for
//   every failure, so a stranger cannot tell which part failed.
// - Photos are served as signed URLs (15 minutes, audit Low
//   batch 11: a revoked link's already-issued photo URLs die
//   within 15 minutes, not an hour) created here with
//   the service_role key; the bucket stays private.
// - Money is shown in Toman, truncated toward zero, never rounded
//   (D-004): the Rial amounts are divided by 10 and the remainder
//   is dropped.
// - CORS is limited to the static page origin
//   (https://rasoolkhcrm.github.io). Referrer-Policy:
//   no-referrer keeps the token out of the Referer header when
//   the page links out (for example to OpenStreetMap).

import { clientSourceKey, deviceAuthClient } from "../_shared/device_auth.ts";
import { serveFunction } from "../_shared/http.ts";
import { parsePropertyPhotoRef } from "../_shared/photo_guard.ts";

const BUCKET = "property-photos";

/// The only origin allowed to read this JSON in a browser: the
/// GitHub Pages site that serves docs/share/index.html.
const SHARE_PAGE_ORIGIN = "https://rasoolkhcrm.github.io";

type JsonObject = Record<string, unknown>;

/// Toman display (D-004): Rial divided by 10, truncated toward
/// zero, never rounded; Persian digits, thousands separated.
function formatToman(rial: number | null | undefined): string {
  if (rial === null || rial === undefined) return "";
  // A negative stored price is corrupt data, never a price
  // (audit Low, batch 11): show nothing instead of the old
  // absolute value, which displayed it as a positive price.
  if (!Number.isFinite(rial) || rial < 0) return "";
  const toman = Math.trunc(rial / 10);
  const fa = "۰۱۲۳۴۵۶۷۸۹";
  return toman.toString().replace(/\B(?=(\d{3})+(?!\d))/g, "٬")
    .split("").map((c) => (c >= "0" && c <= "9" ? fa[Number(c)] : c)).join("") +
    " تومان";
}

function jsonHeaders(): Record<string, string> {
  return {
    "Content-Type": "application/json; charset=utf-8",
    "Access-Control-Allow-Origin": SHARE_PAGE_ORIGIN,
    "Referrer-Policy": "no-referrer",
    "X-Robots-Tag": "noindex, nofollow",
    "Cache-Control": "private, no-store",
  };
}

function notFound(): Response {
  // One identical answer for every failure: a stranger cannot
  // tell a bad token from a disabled link or a missing property.
  return new Response(JSON.stringify({ error: "not found" }), {
    status: 404,
    headers: jsonHeaders(),
  });
}

/**
 * The public-share handler, exported for unit tests with a
 * mocked Supabase client (R-341). A GET carries no body to
 * cap; the token is length-capped instead.
 */
export async function handleRequest(
  req: Request,
  // deno-lint-ignore no-explicit-any
  supabase: any,
): Promise<Response> {
  if (req.method === "OPTIONS") {
    return new Response(null, {
      status: 204,
      headers: {
        ...jsonHeaders(),
        "Access-Control-Allow-Methods": "GET",
        "Access-Control-Max-Age": "86400",
      },
    });
  }
  if (req.method !== "GET") {
    return new Response(JSON.stringify({ error: "only GET is allowed" }), {
      status: 405,
      headers: jsonHeaders(),
    });
  }

  const url = new URL(req.url);
  const token = url.searchParams.get("token");
  // Real tokens are 32 hex chars; anything far longer is not a
  // token and gets the same generic 404 as a wrong one.
  if (!token || token.length > 128) {
    return notFound();
  }

  if (supabase === null) {
    return new Response(JSON.stringify({ error: "server is not configured" }), {
      status: 500,
      headers: jsonHeaders(),
    });
  }

  // Rate limit (audit Low, batch 11): this is the one
  // unauthenticated endpoint, so token guessing / scraping is
  // capped per source (120/minute) through the same atomic
  // rate_events RPC the authenticated functions use. A
  // missing RPC (pre-migration server) allows and logs —
  // deploy order is migration first — any other failure
  // fails closed with the generic 404 shape's sibling, 429.
  try {
    const { data: allowed, error: rateError } = await supabase.rpc(
      "check_and_record_rate",
      {
        p_kind: "public_share",
        p_key: clientSourceKey(req),
        p_limit: 120,
        p_window_seconds: 60,
      },
    );
    if (rateError) {
      if (rateError.code !== "PGRST202" && rateError.code !== "42883") {
        return new Response(JSON.stringify({ error: "too many requests" }), {
          status: 429,
          headers: { ...jsonHeaders(), "Retry-After": "60" },
        });
      }
      console.error("check_and_record_rate missing (pre-migration)");
    } else if (allowed !== true) {
      return new Response(JSON.stringify({ error: "too many requests" }), {
        status: 429,
        headers: { ...jsonHeaders(), "Retry-After": "60" },
      });
    }
  } catch (_) {
    return new Response(JSON.stringify({ error: "too many requests" }), {
      status: 429,
      headers: { ...jsonHeaders(), "Retry-After": "60" },
    });
  }

  // Tokens are hashed at rest (F-37): look up by SHA-256,
  // with a legacy plaintext fallback for rows created before
  // the migration / by an old function in the deploy window.
  const digest = await crypto.subtle.digest(
    "SHA-256",
    new TextEncoder().encode(token),
  );
  const hash = [...new Uint8Array(digest)]
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
  let { data: link, error: linkError } = await supabase
    .from("share_links")
    .select("*")
    .eq("token_hash", hash)
    .maybeSingle();
  if (!link && !linkError) {
    ({ data: link, error: linkError } = await supabase
      .from("share_links")
      .select("*")
      .eq("token", token)
      .maybeSingle());
  }
  if (linkError || !link) {
    return notFound();
  }
  if (link.enabled !== true) {
    return notFound();
  }
  if (
    link.expires_at !== null &&
    Date.parse(link.expires_at as string) <= Date.now()
  ) {
    return notFound();
  }

  const { data: property, error: propertyError } = await supabase
    .from("properties")
    .select("*")
    .eq("id", link.property_id as string)
    .maybeSingle();
  if (propertyError || !property) {
    return notFound();
  }

  const photoPaths = (link.photo_paths as string[]) ?? [];
  const photoUrls: string[] = [];
  for (const ref of photoPaths) {
    // Defence in depth (R-341): even a stored path must be a
    // plain object path inside THIS link's property folder —
    // no `..`, no backslash, no other property's photos — or
    // it is skipped, exactly like a malformed ref always was.
    if (typeof ref !== "string") continue;
    // F-27: exact property-photo shape, this link's property,
    // and still listed on the property — a photo the owner
    // removed disappears from the share page too. Order is
    // the link's photo order (the gallery order).
    const parsed = parsePropertyPhotoRef(ref);
    if (parsed === null) continue;
    if (parsed.propertyId !== String(link.property_id).toLowerCase()) {
      continue;
    }
    const listed = Array.isArray(property.photo_urls) &&
      property.photo_urls.includes(ref);
    if (!listed) continue;
    const objectPath = parsed.objectPath;
    const { data } = await supabase.storage
      .from(BUCKET)
      .createSignedUrl(objectPath, 900);
    if (data) photoUrls.push(data.signedUrl);
  }

  const typeLabels: Record<string, string> = {
    apartment: "آپارتمان",
    house: "خانه / ویلا",
    land: "زمین",
    shop: "مغازه",
    office: "دفتر",
    garden: "باغ",
    other: "سایر",
  };
  const p = property as JsonObject;
  const title = (p.title as string) || typeLabels[p.type as string] || "";
  const purpose = p.purpose === "rent" ? "اجاره" : "فروش";
  const rows: Array<{ label: string; value: string }> = [
    {
      label: "نوع ملک",
      value: typeLabels[p.type as string] ?? String(p.type ?? ""),
    },
    { label: "فروش / اجاره", value: purpose },
    { label: "شهر", value: `${p.city ?? ""}، ${p.province ?? ""}` },
  ];
  if (typeof p.area_sqm === "number") {
    rows.push({ label: "متراژ", value: `${p.area_sqm} متر مربع` });
  }
  if (typeof p.rooms === "number") {
    rows.push({ label: "اتاق", value: String(p.rooms) });
  }
  if (typeof p.floor === "number") {
    rows.push({ label: "طبقه", value: String(p.floor) });
  }
  if (
    typeof p.total_price_rial === "number" && (p.total_price_rial as number) > 0
  ) {
    rows.push({
      label: "قیمت",
      value: formatToman(p.total_price_rial as number),
    });
  }
  if (
    typeof p.price_per_metre_rial === "number" &&
    (p.price_per_metre_rial as number) > 0
  ) {
    rows.push({
      label: "قیمت هر متر",
      value: formatToman(p.price_per_metre_rial as number),
    });
  }
  if (
    typeof p.rent_deposit_rial === "number" &&
    (p.rent_deposit_rial as number) > 0
  ) {
    rows.push({
      label: "ودیعه",
      value: formatToman(p.rent_deposit_rial as number),
    });
  }
  if (
    typeof p.monthly_rent_rial === "number" &&
    (p.monthly_rent_rial as number) > 0
  ) {
    rows.push({
      label: "اجاره ماهانه",
      value: formatToman(p.monthly_rent_rial as number),
    });
  }
  const description = (p.description as string) || "";
  const location = link.allow_location === true &&
      typeof p.latitude === "number" && typeof p.longitude === "number"
    ? { latitude: p.latitude as number, longitude: p.longitude as number }
    : null;

  const statusLabels: Record<string, string> = {
    available: "فعال",
    archived: "بایگانی",
    sold: "فروخته‌شده",
    rented: "اجاره‌داده‌شده",
  };
  return new Response(
    JSON.stringify({
      title,
      // Structured header fields for the redesigned share page
      // (R-346): city line and the purpose/status badges. The
      // rows below stay for the specs card and for older pages.
      city: `${p.city ?? ""}، ${p.province ?? ""}`,
      purpose,
      status: statusLabels[p.status as string] ?? "",
      rows,
      description,
      photos: photoUrls,
      location,
    }),
    {
      status: 200,
      headers: jsonHeaders(),
    },
  );
}

serveFunction((req: Request) => handleRequest(req, deviceAuthClient()));
