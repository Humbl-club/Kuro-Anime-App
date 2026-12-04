import { assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { hasValidImportSecret, timingSafeEqual } from "./secret_auth.ts";

Deno.test("timingSafeEqual accepts exact match and rejects mismatch or different lengths", () => {
  assertEquals(timingSafeEqual("abc123", "abc123"), true);
  assertEquals(timingSafeEqual("abc123", "abc124"), false);
  assertEquals(timingSafeEqual("abc123", "abc1234"), false);
  assertEquals(timingSafeEqual("", ""), true);
});

Deno.test("hasValidImportSecret validates header cleanly without throwing", () => {
  const okReq = new Request("https://example.test", {
    headers: { "x-import-secret": "s3cr3t" },
  });
  const badReq = new Request("https://example.test", {
    headers: { "x-import-secret": "wrong" },
  });
  const emptyReq = new Request("https://example.test");

  assertEquals(hasValidImportSecret(okReq, "s3cr3t"), true);
  assertEquals(hasValidImportSecret(badReq, "s3cr3t"), false);
  assertEquals(hasValidImportSecret(emptyReq, "s3cr3t"), false);
  assertEquals(hasValidImportSecret(okReq, undefined), false);
  assertEquals(hasValidImportSecret(okReq, ""), false);
});
