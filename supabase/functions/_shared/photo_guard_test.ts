// Unit tests for the photo metadata/dimension guard (F-27):
// GPS EXIF and every other metadata container is stripped
// server-side, dimensions are capped, and only the exact
// property-photo reference shape parses.
import { assertEquals, assertTrue } from "./test_helpers.ts";
import { guardPhotoBytes, parsePropertyPhotoRef } from "./photo_guard.ts";
import { jpegWithExif, pngWithText, webpWithExif } from "./photo_fixtures.ts";

function contains(bytes: Uint8Array, text: string): boolean {
  return new TextDecoder("latin1").decode(bytes).includes(text);
}

Deno.test("JPEG EXIF and comments are stripped, scan kept", () => {
  const guarded = guardPhotoBytes(jpegWithExif(), "jpeg");
  assertTrue(guarded !== null, "valid jpeg passes");
  assertEquals(guarded!.width, 2, "width from SOF");
  assertEquals(guarded!.height, 3, "height from SOF");
  assertTrue(!contains(guarded!.bytes, "GPS"), "no GPS payload");
  assertTrue(!contains(guarded!.bytes, "Exif"), "no EXIF header");
  assertTrue(!contains(guarded!.bytes, "comment"), "no comment");
  assertEquals(
    guarded!.bytes[guarded!.bytes.length - 1],
    0xd9,
    "ends at EOI, trailing junk dropped",
  );
});

Deno.test("PNG text and EXIF chunks are stripped", () => {
  const guarded = guardPhotoBytes(pngWithText(), "png");
  assertTrue(guarded !== null, "valid png passes");
  assertEquals(guarded!.width, 4, "width from IHDR");
  assertEquals(guarded!.height, 5, "height from IHDR");
  assertTrue(!contains(guarded!.bytes, "secret"), "no text chunk");
  assertTrue(!contains(guarded!.bytes, "eXIf"), "no eXIf chunk");
  assertTrue(contains(guarded!.bytes, "IDAT"), "image data kept");
});

Deno.test("WebP EXIF/XMP chunks and flags are stripped", () => {
  const guarded = guardPhotoBytes(webpWithExif(), "webp");
  assertTrue(guarded !== null, "valid webp passes");
  assertEquals(guarded!.width, 10, "width from VP8X");
  assertEquals(guarded!.height, 20, "height from VP8X");
  assertTrue(!contains(guarded!.bytes, "GPSSECRET"), "no EXIF chunk");
  assertTrue(!contains(guarded!.bytes, "xmpmeta"), "no XMP chunk");
  // VP8X flags byte (offset 20) has EXIF/XMP bits cleared.
  assertEquals(guarded!.bytes[20] & 0x0c, 0, "feature flags cleared");
  const riffSize = guarded!.bytes[4] | (guarded!.bytes[5] << 8);
  assertEquals(riffSize, guarded!.bytes.length - 8, "RIFF size fixed");
});

Deno.test("malformed containers and bomb dimensions are rejected", () => {
  assertEquals(
    guardPhotoBytes(new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 1, 2]), "jpeg"),
    null,
    "truncated jpeg",
  );
  assertEquals(
    guardPhotoBytes(new Uint8Array([0x89, 0x50, 1, 2]), "png"),
    null,
    "truncated png",
  );
  // PNG declaring 20000x20000 in a tiny file.
  const bomb = pngWithText().slice();
  bomb[16] = 0x00;
  bomb[17] = 0x00;
  bomb[18] = 0x4e;
  bomb[19] = 0x20; // width 20000
  assertEquals(guardPhotoBytes(bomb, "png"), null, "dimension cap");
});

Deno.test("parsePropertyPhotoRef accepts only the exact shape", () => {
  const good = parsePropertyPhotoRef(
    "property-photos/22222222-2222-4222-8222-222222222222/" +
      "33333333-3333-4333-8333-333333333333.jpg",
  );
  assertTrue(good !== null, "exact shape parses");
  assertEquals(
    good!.propertyId,
    "22222222-2222-4222-8222-222222222222",
    "property id",
  );
  for (
    const bad of [
      "property-photos/photo.jpg",
      "property-photos/22222222-2222-4222-8222-222222222222/photo.jpg",
      "property-photos/../secret.jpg",
      "other-bucket/22222222-2222-4222-8222-222222222222/" +
      "33333333-3333-4333-8333-333333333333.jpg",
      "property-photos/22222222-2222-4222-8222-222222222222/" +
      "33333333-3333-4333-8333-333333333333.jpg/extra",
      "property-photos/22222222-2222-4222-8222-222222222222/" +
      "33333333-3333-4333-8333-333333333333.gif",
    ]
  ) {
    assertEquals(parsePropertyPhotoRef(bad), null, `rejects ${bad}`);
  }
});
