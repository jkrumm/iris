import { describe, expect, it } from "bun:test";
import { imageSize, sniffImageType } from "./sniff.js";
import { drawImage, WEBP } from "./test-support.js";

describe("sniffImageType", () => {
  it("names a PNG, a JPEG and a WebP by their first bytes", () => {
    expect(sniffImageType(drawImage({ format: "png", width: 8, height: 8 }))).toBe("image/png");
    expect(sniffImageType(drawImage({ format: "jpg", width: 8, height: 8 }))).toBe("image/jpeg");
    expect(sniffImageType(WEBP)).toBe("image/webp");
  });

  it("refuses text, an empty body, a RIFF file that is not WebP and a truncated signature", () => {
    const text = new TextEncoder();
    expect(sniffImageType(text.encode("<svg xmlns='http://www.w3.org/2000/svg'/>"))).toBeNull();
    expect(sniffImageType(text.encode("GIF89a"))).toBeNull();
    expect(sniffImageType(new Uint8Array())).toBeNull();
    expect(sniffImageType(text.encode("RIFF\0\0\0\0WAVEfmt "))).toBeNull();
    expect(sniffImageType(Uint8Array.from([0x89, 0x50, 0x4e]))).toBeNull();
  });
});

describe("imageSize", () => {
  it("reads the size from a PNG and a JPEG header", () => {
    expect(imageSize(drawImage({ format: "png", width: 120, height: 45 }), "image/png")).toEqual({
      width: 120,
      height: 45,
    });
    expect(imageSize(drawImage({ format: "jpg", width: 31, height: 77 }), "image/jpeg")).toEqual({
      width: 31,
      height: 77,
    });
  });

  it("is null for bytes without a header of that type", () => {
    expect(imageSize(new Uint8Array([0xff, 0xd8]), "image/jpeg")).toBeNull();
    expect(imageSize(new Uint8Array(10), "image/png")).toBeNull();
  });
});
