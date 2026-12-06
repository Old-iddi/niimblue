import WebKit
import UniformTypeIdentifiers

extension EditorHost {
    @MainActor func verifyDocumentFiles(in view: WKWebView) async throws {
        for _ in 0..<200 where !documentCommandsEnabled {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        guard documentCommandsEnabled else { throw CocoaError(.featureUnsupported) }
        let check = { @MainActor (js: String) async throws in
            _ = try await view.callAsyncJavaScript(js, in: nil, contentWorld: .page)
        }
        guard UTType.niimBlueLabel.preferredFilenameExtension == "niimblue" else { throw CocoaError(.fileWriteUnknown) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("niimblue-\(UUID()).niimblue")
        defer { try? FileManager.default.removeItem(at: url) }
        try await check("""
            const doc = window.niimDocument;
            const label = doc.read();
            label.title = "Наклейка";
            label.csv = {data: "name,value"};
            label.label.width = 37;
            await doc.open(JSON.stringify(label));
            if (!doc.read().canvas.objects.length || doc.dirty()) throw Error("Initial label");
            """)
        try await writeDocument(view, to: url)
        await perform(.new)
        try await check("""
            const doc = window.niimDocument;
            const label = doc.read();
            if (label.canvas.objects.length || label.title || label.csv || label.label.width !== 37 || doc.dirty())
                throw Error("New label");
            await doc.history("undo");
            if (doc.read().canvas.objects.length) throw Error("Previous document history");
            """)
        await perform(.open, opening: url)
        try await check("""
            const doc = window.niimDocument;
            const label = doc.read();
            if (!label.canvas.objects.length || label.title !== "Наклейка" || label.csv?.data !== "name,value" || doc.dirty())
                throw Error("Open saved label");
            const transfer = new DataTransfer();
            transfer.setData("text/plain", "Проверка записи");
            window.dispatchEvent(new ClipboardEvent("paste", {clipboardData: transfer}));
            for (let i = 0; i < 100 && !doc.dirty(); i++) await new Promise(r => setTimeout(r, 20));
            if (!doc.dirty()) throw Error("Unsaved edit");
            """)
        await perform(.save)
        let json = try String(contentsOf: url, encoding: .utf8)
        guard json.contains("Проверка записи") else { throw CocoaError(.fileWriteUnknown) }
        try await check("if (window.niimDocument.dirty()) throw Error('Saved baseline'); return true;")
        let legacyURL = url.deletingPathExtension().appendingPathExtension("json")
        defer { try? FileManager.default.removeItem(at: legacyURL) }
        try FileManager.default.copyItem(at: url, to: legacyURL)
        await perform(.new)
        await perform(.open, opening: legacyURL)
        try await check("if (window.niimDocument.read().title !== 'Наклейка') throw Error('Legacy JSON'); return true;")
    }

    /// Invoked only by --verify-editor, using a nonpersistent WebKit store and a temporary file.
    @MainActor func verifyDocuments(in view: WKWebView) async throws {
        // Exercise a multi-word family even on a Mac without the reported font.
        guard let font = NSFont(name: "AtomicClockRadio", size: 40) ?? NSFont(name: "TimesNewRomanPSMT", size: 40),
              let family = font.familyName else { throw CocoaError(.fileReadUnknown) }
        let sample = "12:48 AM"
        let width = (sample as NSString).size(withAttributes: [.font: font]).width
        let fontArguments: [String: Any] = ["family": family, "sample": sample, "nativeWidth": width]
        let exercise = """
            const delay = () => new Promise(resolve => setTimeout(resolve, 25));
            for (let i = 0; i < 200 && !window.niimDocument; i++) await delay();
            const doc = window.niimDocument;
            if (!doc || !document.querySelector("canvas")) throw Error("Editor initialization");
            const reply = await window.webkit.messageHandlers.niimPrinter.postMessage({action:"ping"});
            if (reply !== "ok") throw Error("Native bridge");
            const initial = doc.read();
            initial.title = "Проверка";
            initial.csv = {data:"name,value\\nТест,1"};
            await doc.open(JSON.stringify(initial));
            const before = doc.snapshot();
            const data = new DataTransfer();
            data.setData("text/plain", sample);
            window.dispatchEvent(new ClipboardEvent("paste", {clipboardData:data}));
            for (let i = 0; i < 80 && !doc.dirty(); i++) await delay();
            await delay(); // Allow the asynchronous paste handler to commit its history entry.
            const after = doc.snapshot();
            if (after === before || doc.read().canvas.objects.length !== initial.canvas.objects.length + 1)
                throw Error("Add object");
            const fontButton = () => Array.from(document.querySelectorAll(".font-family-picker .dropdown-item"))
                .find(button => button.textContent.trim() === family);
            for (let i = 0; i < 80 && !fontButton(); i++) await delay();
            if (!fontButton()) throw Error("Installed font missing from picker: " + family);
            fontButton().click();
            for (let i = 0; i < 120 && doc.read().canvas.objects.at(-1).fontFamily !== family; i++) await delay();
            if (doc.read().canvas.objects.at(-1).fontFamily !== family) throw Error("Font selection");
            const context = document.createElement("canvas").getContext("2d");
            context.font = "40px " + CSS.escape(family);
            const measured = context.measureText(sample).width;
            if (Math.abs(measured - nativeWidth) > 1)
                throw Error("Canvas font mismatch for " + family + ": " + measured + " vs " + nativeWidth);
            await doc.history("undo");
            if (doc.snapshot() !== after) throw Error("Undo font change");
            await doc.history("undo");
            if (doc.snapshot() !== before || doc.dirty()) throw Error("Undo");
            await doc.history("redo");
            if (doc.snapshot() !== after || !doc.dirty()) throw Error("Redo");
            await doc.history("redo");
            return true;
            """
        _ = try await view.callAsyncJavaScript(exercise, arguments: fontArguments, in: nil, contentWorld: .page)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("niimblue-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try await writeDocument(view, to: file)
        let json = try String(contentsOf: file, encoding: .utf8)
        let reopen = """
            const doc = window.niimDocument;
            if (doc.dirty()) throw Error("Save baseline");
            await doc.open(json);
            const saved = doc.snapshot();
            await doc.history("undo");
            if (saved !== doc.snapshot() || doc.dirty()) throw Error("History after opening");
            const label = doc.read();
            if (label.title !== "Проверка" || !label.csv?.data.includes("Тест") ||
                !label.canvas.objects.some(o => o.text === sample && o.fontFamily === family)) throw Error("File round trip");
            const delay = () => new Promise(resolve => setTimeout(resolve, 25));
            const preview = async () => {
                const modalEvent = name => new Promise(resolve => document.addEventListener(name, resolve, {once:true}));
                const shown = modalEvent("shown.bs.modal");
                document.querySelector("#label-print-preview").click();
                await shown;
                const canvas = document.querySelector(".modal canvas");
                let image;
                for (let i = 0; i < 80; i++) {
                    const pixels = canvas.getContext("2d").getImageData(0, 0, canvas.width, canvas.height).data;
                    if (pixels.some((v, j) => j % 4 === 0 && v === 0 && pixels[j+3] === 255)) {
                        image = canvas.toDataURL();
                        break;
                    }
                    await delay();
                }
                const hidden = modalEvent("hidden.bs.modal");
                document.querySelector(".modal .btn-close").click();
                await hidden;
                if (!image) throw Error("Empty print preview");
                return image;
            };
            const actualPreview = await preview();
            label.canvas.objects.at(-1).fontFamily = "Georgia";
            await doc.open(JSON.stringify(label));
            if (await preview() === actualPreview) throw Error("Font did not change printed pixels");
            await doc.open(json);
            document.querySelector("#saved-labels").click();
            for (let i = 0; i < 80 && !document.querySelector("#save-library-label"); i++) await delay();
            const name = document.querySelector(".modal input[placeholder]");
            name.value = "Библиотека";
            name.dispatchEvent(new Event("input", {bubbles:true}));
            document.querySelector("#save-library-label").click();
            await delay();
            const keys = () => Object.keys(localStorage).filter(k => k.startsWith("saved_label_"));
            if (keys().length !== 1 || !doc.saveLibrary() || keys().length !== 1 ||
                JSON.parse(localStorage.getItem(keys()[0])).title !== "Библиотека") throw Error("Library overwrite");
            return true;
            """
        _ = try await view.callAsyncJavaScript(reopen, arguments: ["json": json, "family": family, "sample": sample], in: nil, contentWorld: .page)
    }
}
