//
//  PreviewViewController.swift
//  Quick Look preview extension entry point for .mkv files.
//

import Cocoa
import Quartz
import os

@objc(PreviewViewController)
final class PreviewViewController: NSViewController, QLPreviewingController {

    private var engine: PlayerEngine?
    private var playerView: PlayerContainerView?

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 960, height: 540))
        view.wantsLayer = true
        view.layer?.backgroundColor = CGColor(gray: 0, alpha: 1)
    }

    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
        mkvLogger.log("preparePreviewOfFile: \(url.lastPathComponent, privacy: .public)")
        mkvCrumb("preparePreviewOfFile \(url.lastPathComponent)")
        NSSetUncaughtExceptionHandler { ex in
            let msg = "\(ex.name.rawValue): \(ex.reason ?? "?")\n" +
                ex.callStackSymbols.joined(separator: "\n")
            try? msg.write(toFile: NSTemporaryDirectory() + "mkvql_exception.txt",
                           atomically: true, encoding: .utf8)
        }

        // Re-entry (e.g. QL reusing the controller): drop the previous session.
        if let old = engine {
            playerView?.removeFromSuperview()
            playerView = nil
            old.teardown()
            engine = nil
        }

        // Header parsing is sub-millisecond even for multi-GB files (only the
        // EBML head, Tracks/Info and Cues are read), so init synchronously on
        // the main thread — AVFoundation renderer setup is happiest there.
        DispatchQueue.main.async { [weak self] in
            guard let self else { handler(nil); return }
            do {
                let engine = try PlayerEngine(url: url)
                self.engine = engine
                let pv = PlayerContainerView(engine: engine, frame: self.view.bounds)
                pv.autoresizingMask = [.width, .height]
                self.view.addSubview(pv)
                self.playerView = pv
                self.preferredContentSize = self.fittedSize(for: engine.videoSize)
                engine.start(autoplay: true)
                handler(nil)
            } catch {
                mkvLogger.error("preview failed: \(String(describing: error), privacy: .public)")
                handler(error)
            }
        }
    }

    private func fittedSize(for video: NSSize) -> NSSize {
        let maxBox = NSSize(width: 1280, height: 800)
        let scale = min(maxBox.width / video.width, maxBox.height / video.height, 1)
        return NSSize(width: max(video.width * scale, 480),
                      height: max(video.height * scale, 270))
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        engine?.teardown()
    }

    deinit {
        engine?.teardown()
    }
}
