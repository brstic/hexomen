import AppKit
import QuartzCore
import HexomenCore

/// Release benchmark mode:
///   Hexomen -benchmarkFile <big file> [-benchmarkScan <populated file>] -benchmarkOut <report.txt>
/// Measures (1) open → first display → synthetic click handled, (2) incremental physical footprint after
/// opening and scrolling, (3) per-frame draw time while scrolling (sequential, page, random and at
/// extreme offsets), and (4) scan throughput (CRC-32, SHA-256, search) on a populated file.
enum Benchmark {
    static func footprint() -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return kr == KERN_SUCCESS ? Int64(info.phys_footprint) : -1
    }

    static func percentile(_ v: [Double], _ p: Double) -> Double {
        guard !v.isEmpty else { return 0 }
        let s = v.sorted()
        return s[min(s.count - 1, Int((Double(s.count - 1) * p).rounded()))]
    }

    static func runIfRequested() -> Bool {
        guard let path = DebugAutomation.value("-benchmarkFile") else { return false }
        let out = DebugAutomation.value("-benchmarkOut") ?? "/dev/stdout"
        var report = ""
        func log(_ s: String) { report += s + "\n"; NSLog("%@", s) }
        let url = URL(fileURLWithPath: path)
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0
        log("file=\(path) size=\(size) bytes (\(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)))")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let baseline = footprint()
            let t0 = CACurrentMediaTime()
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { d, _, err in
                guard let doc = d as? HexDocument, let wc = doc.windowControllers.first as? DocumentWindowController, let w = wc.window else {
                    log("open failed: \(String(describing: err))"); finish(report, out); return
                }
                w.setContentSize(NSSize(width: 1280, height: 800))
                w.displayIfNeeded()
                wc.hexView.display()
                let tDisplayed = CACurrentMediaTime()
                // Synthetic click in the middle of the grid, handled and redrawn.
                if let p = wc.hexView.point(forOffset: 0x35, pane: .hex) {
                    DebugAutomation.sendMouse(.leftMouseDown, at: wc.hexView.convert(p, to: nil), in: w)
                    DebugAutomation.sendMouse(.leftMouseUp, at: wc.hexView.convert(p, to: nil), in: w)
                }
                wc.hexView.display()
                let tClick = CACurrentMediaTime()
                log(String(format: "open→first display: %.1f ms; open→click handled+redrawn: %.1f ms (caret=%lld)", (tDisplayed - t0) * 1000, (tClick - t0) * 1000, wc.editor.caret))
                let afterOpen = footprint()

                func frames(_ label: String, _ rows: [Int64]) {
                    var times: [Double] = []
                    for r in rows {
                        // One autorelease pool per frame, as the event loop provides for real scrolling.
                        autoreleasepool {
                            let a = CACurrentMediaTime()
                            wc.hexView.scroll(toRow: r)
                            wc.hexView.display()
                            times.append((CACurrentMediaTime() - a) * 1000)
                        }
                    }
                    log(String(format: "%@: n=%d p50=%.2f ms p95=%.2f ms max=%.2f ms", label, times.count, percentile(times, 0.5), percentile(times, 0.95), times.max() ?? 0))
                }
                let maxRow = wc.editor.layout.rowCount - 1
                frames("sequential row scroll", (0..<1500).map { Int64($0) })
                frames("page scroll", (0..<500).map { Int64($0) * wc.hexView.fullRows })
                var rng = SystemRandomNumberGenerator()
                frames("random jumps across file", (0..<500).map { _ in Int64.random(in: 0...max(0, maxRow), using: &rng) })
                frames("neighbouring rows near EOF", (0..<500).map { max(0, maxRow - 600 + Int64($0)) })
                // Exactness at extreme offsets: step row by row and check the first offset.
                var exact = true
                let base = max(0, maxRow - 300)
                for i in 0..<200 {
                    wc.hexView.scroll(toRow: base + Int64(i))
                    if wc.hexView.topRow != min(base + Int64(i), max(0, wc.editor.layout.rowCount - wc.hexView.fullRows)) { exact = false }
                }
                log("row stepping near EOF exact: \(exact)")
                let afterScroll = footprint()
                log(String(format: "physical footprint: baseline %.1f MiB, after open %.1f MiB, after scrolling %.1f MiB; incremental %.1f MiB",
                           Double(baseline) / 1048576, Double(afterOpen) / 1048576, Double(afterScroll) / 1048576, Double(afterScroll - baseline) / 1048576))
                if let scan = DebugAutomation.value("-benchmarkScan") { scanBenchmark(scan, log: log) }
                finish(report, out)
            }
        }
        return true
    }

    static func scanBenchmark(_ path: String, log: (String) -> Void) {
        guard let src = try? FileByteSource(url: URL(fileURLWithPath: path), pageSize: 1 << 20, maxPages: 8) else { log("scan: cannot open \(path)"); return }
        let t = PieceTable(source: src)
        let mb = Double(t.count) / 1048576
        func time(_ label: String, _ body: () throws -> Void) {
            let a = CACurrentMediaTime()
            do { try body() } catch { log("\(label): error \(error)"); return }
            let s = CACurrentMediaTime() - a
            log(String(format: "%@: %.2f s, %.0f MiB/s", label, s, mb / s))
        }
        log(String(format: "scan file: %@ (%.0f MiB, populated)", path, mb))
        time("read pass (warm-up)") { try t.forEachChunk(chunkSize: 4 << 20) { _, _ in } }
        time("CRC-32/ISO-HDLC") { _ = try ChecksumAlgorithm.compute([.crc(.crc32ISOHDLC)], reader: t, range: 0..<t.count) }
        time("SHA-256") { _ = try ChecksumAlgorithm.compute([.sha256], reader: t, range: 0..<t.count) }
        time("Find All (absent 4-byte needle)") { _ = try ByteSearcher.findAll(SearchNeedle(bytes: [0x13, 0x37, 0xC0, 0xDE]), in: t) }
        time("Find All (case-insensitive text)") { _ = try ByteSearcher.findAll(try NeedleBuilder.text("zq9x", encoding: .codePage(.ascii), matchCase: false).get(), in: t) }
        time("Histogram") { _ = try ByteHistogram.compute(reader: t, range: 0..<t.count) }
        // Edited revision: scan through pieces.
        let m = ByteDocumentModel(baseline: src)
        for i in 0..<1000 { _ = try? m.typeByte(UInt8(i & 0xFF), at: Int64(i) * (t.count / 1000), mode: .overwrite, selection: ByteSelection(caret: 0)) }
        let et = m.snapshot().table
        let a = CACurrentMediaTime()
        _ = try? ByteSearcher.findAll(SearchNeedle(bytes: [0x13, 0x37, 0xC0, 0xDE]), in: et)
        let s = CACurrentMediaTime() - a
        log(String(format: "Find All on revision with 1000 edits (%d pieces): %.2f s, %.0f MiB/s", et.pieceCount, s, mb / s))
    }

    static func finish(_ report: String, _ out: String) {
        try? report.write(toFile: out, atomically: true, encoding: .utf8)
        for case let d as HexDocument in NSDocumentController.shared.documents { d.model.markSaved() }
        NSApp.terminate(nil)
    }
}
