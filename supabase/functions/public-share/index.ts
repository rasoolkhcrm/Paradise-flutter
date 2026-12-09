// public-share Edge Function (Paradise-Flutter, D-031).
//
// The public customer page for one shared property file (old
// R-046): the customer opens it WITHOUT an account, in any
// browser, and sees only public information and chosen photos.
// This function has verify_jwt FALSE on purpose — it is the public
// read path. The token in the URL is the only credential: it is a
// random 32-character secret, and the property id alone opens
// nothing.
//
// Visibility rules (old R-046, old R-120): the page shows the
// property type, purpose, title, province, city, area, rooms,
// floor, prices and description, plus the photos the manager chose
// for this link. It NEVER shows the owner, the file code, the
// street address, the coordinates or the internal status. The
// coordinates (with an OpenStreetMap link) appear ONLY when the
// link's allow_location is true.
//
// Behaviour:
// - GET ?token=<token>. A missing, disabled or expired token, or a
//   link whose property is gone, returns a plain 404 page (the
//   same page for every failure, so a stranger cannot tell which
//   part failed).
// - Photos are served as signed URLs (one hour) created here with
//   the service_role key; the bucket stays private.
// - Money is shown in Toman, truncated toward zero, never rounded
//   (D-004): the Rial amounts are divided by 10 and the remainder
//   is dropped.
// - All text from the database is HTML-escaped before it is
//   rendered, so a property description can never inject markup.

import { serve } from "https://deno.land/std@0.224.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const BUCKET = "property-photos";

type JsonObject = Record<string, unknown>;

function escapeHtml(value: unknown): string {
  return String(value ?? "")
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

/// Toman display (D-004): Rial divided by 10, truncated toward
/// zero, never rounded; Persian digits, thousands separated.
function formatToman(rial: number | null | undefined): string {
  if (rial === null || rial === undefined) return "";
  const toman = Math.trunc(rial / 10);
  const fa = "۰۱۲۳۴۵۶۷۸۹";
  return Math.abs(toman).toString().replace(/\B(?=(\d{3})+(?!\d))/g, "٬")
    .split("").map((c) => (c >= "0" && c <= "9" ? fa[Number(c)] : c)).join("") +
    " تومان";
}

function notFoundPage(): Response {
  const html = `<!DOCTYPE html><html lang="fa" dir="rtl"><head><meta charset="utf-8"><title>Paradise</title></head><body style="font-family: sans-serif; text-align: center; padding: 48px;"><h1>این لینک در دسترس نیست</h1><p>ممکن است لینک غیرفعال یا منقضی شده باشد.</p></body></html>`;
  return new Response(html, {
    status: 404,
    headers: { "Content-Type": "text/html; charset=utf-8" },
  });
}

serve(async (req: Request) => {
  if (req.method !== "GET") {
    return new Response("only GET is allowed", { status: 405 });
  }

  const url = new URL(req.url);
  const token = url.searchParams.get("token");
  if (!token) {
    return notFoundPage();
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !serviceRoleKey) {
    return new Response("server is not configured", { status: 500 });
  }

  const supabase = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  const { data: link, error: linkError } = await supabase
    .from("share_links")
    .select("*")
    .eq("token", token)
    .maybeSingle();
  if (linkError || !link) {
    return notFoundPage();
  }
  if (link.enabled !== true) {
    return notFoundPage();
  }
  if (link.expires_at !== null && Date.parse(link.expires_at as string) <= Date.now()) {
    return notFoundPage();
  }

  const { data: property, error: propertyError } = await supabase
    .from("properties")
    .select("*")
    .eq("id", link.property_id as string)
    .maybeSingle();
  if (propertyError || !property) {
    return notFoundPage();
  }

  const photoPaths = (link.photo_paths as string[]) ?? [];
  const photoUrls: string[] = [];
  for (const ref of photoPaths) {
    if (typeof ref !== "string" || !ref.startsWith(`${BUCKET}/`)) continue;
    const { data } = await supabase.storage
      .from(BUCKET)
      .createSignedUrl(ref.slice(BUCKET.length + 1), 3600);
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
  const rows: Array<[string, string]> = [
    ["نوع ملک", typeLabels[p.type as string] ?? String(p.type ?? "")],
    ["فروش / اجاره", purpose],
    ["شهر", `${p.city ?? ""}، ${p.province ?? ""}`],
  ];
  if (typeof p.area_sqm === "number") rows.push(["متراژ", `${p.area_sqm} متر مربع`]);
  if (typeof p.rooms === "number") rows.push(["اتاق", String(p.rooms)]);
  if (typeof p.floor === "number") rows.push(["طبقه", String(p.floor)]);
  if (typeof p.total_price_rial === "number") {
    rows.push(["قیمت", formatToman(p.total_price_rial as number)]);
  }
  if (typeof p.price_per_metre_rial === "number") {
    rows.push(["قیمت هر متر", formatToman(p.price_per_metre_rial as number)]);
  }
  if (typeof p.rent_deposit_rial === "number") {
    rows.push(["ودیعه", formatToman(p.rent_deposit_rial as number)]);
  }
  if (typeof p.monthly_rent_rial === "number") {
    rows.push(["اجاره ماهانه", formatToman(p.monthly_rent_rial as number)]);
  }
  const description = (p.description as string) || "";
  const showLocation = link.allow_location === true &&
    typeof p.latitude === "number" && typeof p.longitude === "number";
  const locationRow = showLocation
    ? `<tr><td>موقعیت</td><td><a href="https://www.openstreetmap.org/?mlat=${p.latitude}&mlon=${p.longitude}#map=16/${p.latitude}/${p.longitude}">مشاهده روی نقشه</a></td></tr>`
    : "";

  const photosHtml = photoUrls.map((photoUrl) =>
    `<img src="${escapeHtml(photoUrl)}" alt="" style="width: 100%; max-width: 640px; border-radius: 12px; margin-bottom: 12px;">`
  ).join("");
  const rowsHtml = rows.map(([label, value]) =>
    `<tr><td style="color: #666;">${escapeHtml(label)}</td><td>${escapeHtml(value)}</td></tr>`
  ).join("");

  const html = `<!DOCTYPE html><html lang="fa" dir="rtl"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>${escapeHtml(title)} — Paradise</title></head><body style="font-family: sans-serif; max-width: 680px; margin: 0 auto; padding: 24px; line-height: 1.8;"><h1>${escapeHtml(title)}</h1>${photosHtml}<table style="width: 100%; border-collapse: collapse;">${rowsHtml}${locationRow}</table>${description ? `<p>${escapeHtml(description)}</p>` : ""}<hr><p style="color: #888; font-size: 13px;">Paradise</p></body></html>`;
  return new Response(html, {
    status: 200,
    headers: { "Content-Type": "text/html; charset=utf-8" },
  });
});
