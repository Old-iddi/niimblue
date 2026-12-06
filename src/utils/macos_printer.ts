import {
  ConnectEvent, ConnectResult, DisconnectEvent, modelsLibrary,
  NiimbotAbstractClient, RawPacketSentEvent, Utils,
} from "@mmote/niimbluelib";
import type { ExportedLabelTemplate } from "$/types";

declare global {
  interface Window {
    webkit?: { messageHandlers?: { niimPrinter?: {
      postMessage(message: { action: "fontFaces"; family: string }): Promise<{
        name: string; weight: string; style: string; url?: string;
      }[]>;
      postMessage(message: { action: "fontFamilies" | "importSvgIcons" }): Promise<string[]>;
      postMessage(message: Record<string, unknown>): Promise<string>;
    } } };
    niimPrinterEvent?: (event: string, data: number[]) => void;
    niimDocument?: {
      read(): ExportedLabelTemplate;
      dirty(): boolean;
      saved(snapshot: string): void;
      newLabel(): Promise<void>;
      snapshot(): string;
      history(command: "undo" | "redo"): Promise<void>;
      saveLibrary(): boolean;
      open(json: string): Promise<void>;
    };
  }
}

export const macPrinter = window.webkit?.messageHandlers?.niimPrinter;

export class MacPrinterClient extends NiimbotAbstractClient {
  private connected = false;

  getType() { return "bluetooth" as const; }
  isConnected() { return this.connected; }

  async connect() {
    window.niimPrinterEvent = (event, bytes) => {
      if (event === "data") this.processRawPacket(Uint8Array.from(bytes));
      if (event === "disconnect") this.didDisconnect();
    };
    try {
      const name = await macPrinter!.postMessage({
        action: "connect", prefixes: [...new Set(modelsLibrary.map((model) => model.model[0]))],
      });
      this.connected = true;
      await this.negotiateAndGetPrinterInfo();
      if (!this.connected) throw new Error("Printer disconnected");
      const info = { deviceName: name, result: this.printerInfo.connectResult ?? ConnectResult.FirmwareErrors };
      this.emit("connect", new ConnectEvent(info));
      return info;
    } catch (error) {
      await this.disconnect();
      throw error;
    }
  }

  private didDisconnect() {
    this.stopHeartbeat();
    delete window.niimPrinterEvent;
    if (this.connected) {
      this.connected = false;
      this.emit("disconnect", new DisconnectEvent());
    }
  }

  async disconnect() {
    try {
      await macPrinter!.postMessage({ action: "disconnect" });
    } finally {
      this.didDisconnect();
    }
  }

  async sendRaw(data: Uint8Array, force?: boolean) {
    const send = async () => {
      await Utils.sleep(this.packetIntervalMs);
      if (!this.connected) throw new Error("Printer disconnected");
      await macPrinter!.postMessage({ action: "write", bytes: Array.from(data) });
      this.emit("rawpacketsent", new RawPacketSentEvent(data));
    };
    if (force) await send();
    else await this.mutex.runExclusive(send);
  }
}
