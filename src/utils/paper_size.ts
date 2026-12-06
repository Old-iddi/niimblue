import { ResolutionClass, type CombinedRfidInfo, type PrintDirection, type PrinterInfo, type PrinterModelMeta } from "@mmote/niimbluelib";

export function printerDotsPerMm(info?: PrinterInfo, model?: PrinterModelMeta): number {
  if (info?.resolutionClass === ResolutionClass.DPI203) return 8;
  if (info?.resolutionClass === ResolutionClass.DPI300) return 11.81;
  const dpi = info?.capabilities?.printheadDpi || model?.dpi;
  return dpi === 300 ? 11.81 : 8;
}

function paperDots(pixels: number | undefined, mm: number | undefined, dpmm: number): number {
  if (pixels !== undefined && pixels > 0 && Number.isInteger(pixels)) return pixels;
  return mm !== undefined && Number.isFinite(mm) ? Math.round(mm * dpmm) : 0;
}

export function paperRasterSize(rfid?: CombinedRfidInfo, info?: PrinterInfo, model?: PrinterModelMeta) {
  const paper = rfid?.paperInfo;
  if (!paper?.valid) return;
  const dpmm = printerDotsPerMm(info, model);
  const across = paperDots(paper.paperWidthPixel, paper.paperWidth, dpmm);
  const along = paperDots(paper.paperHeightPixel, paper.paperHeight, dpmm);
  const headWidth = [info?.printheadWidth, info?.capabilities?.printheadWidth, model?.printheadPixels]
    .find((value) => value !== undefined && value > 0);
  const printableWidth = Math.min(across, headWidth ?? across);
  const headDots = printableWidth - printableWidth % 8;
  if (headDots < 8 || along < 1) return;
  return { headDots, feedDots: along, printDirection: model?.printDirection, headMm: paper.paperWidth, feedMm: paper.paperHeight };
}

export type DetectedPaper = NonNullable<ReturnType<typeof paperRasterSize>>;

export function orientPaper(paper: DetectedPaper, direction: PrintDirection) {
  return direction === "left"
    ? { width: paper.feedDots, height: paper.headDots, widthMm: paper.feedMm, heightMm: paper.headMm }
    : { width: paper.headDots, height: paper.feedDots, widthMm: paper.headMm, heightMm: paper.feedMm };
}
