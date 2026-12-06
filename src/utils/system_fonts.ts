import { cache } from "fabric";
import { get } from "svelte/store";
import { OBJECT_DEFAULTS_TEXT } from "$/defaults";
import { userFonts } from "$/stores/app";
import { macPrinter } from "$/utils/macos_printer";
import type { FabricJson } from "$/types";

const families = new Map<string, Promise<void>>();

async function registerFamily(family: string) {
  const faces = await macPrinter!.postMessage({ action: "fontFaces", family });
  if (!faces.length) {
    families.delete(family);
    return;
  }
  const loaded = await Promise.all(faces.map(async ({ name, url, style, weight }) => {
    const local = `local(${CSS.escape(name)})`;
    const source = url ? `url("${url}"), ${local}` : local;
    // WebKit keeps CSS identifier escapes in the registered family name.
    const face = new FontFace(family, source, { style, weight });
    try {
      return await face.load();
    } catch (error) {
      if (url) throw error;
      // WebKit resolves some platform faces directly but disallows them as local() sources.
    }
  }));
  for (const face of loaded) {
    if (face) document.fonts.add(face);
  }
  cache.clearFontCache(family);
}

export function ensureSystemFont(family: string): Promise<void> | undefined {
  if (!macPrinter || !family || family === OBJECT_DEFAULTS_TEXT.fontFamily || family === "Material Icons") return;
  if (get(userFonts).some(font => font.family === family)) return;
  let pending = families.get(family);
  if (!pending) {
    pending = registerFamily(family).catch(error => {
      families.delete(family);
      throw error;
    });
    families.set(family, pending);
  }
  return pending;
}

export async function prepareCanvasFonts(canvas: FabricJson) {
  if (!macPrinter) return;
  const names = new Set<string>();
  function collect(node: unknown) {
    if (!node || typeof node !== "object") return;
    if ("fontFamily" in node && typeof node.fontFamily === "string") names.add(node.fontFamily);
    for (const value of Object.values(node)) {
      if (value && typeof value === "object") collect(value);
    }
  }
  collect(canvas.objects);
  // Keep an existing label usable if a font has since been removed or deactivated.
  await Promise.all(Array.from(names, async family => {
    try {
      await ensureSystemFont(family);
    } catch (error) {
      console.warn(`Unable to load installed font "${family}"`, error);
    }
  }));
}
