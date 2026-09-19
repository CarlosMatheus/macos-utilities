import Cocoa
import Quartz

@objc(PreviewViewController)
class PreviewViewController: NSViewController, QLPreviewingController {

    private var textView: NSTextView!

    override func loadView() {
        let frame = NSRect(x: 0, y: 0, width: 820, height: 620)
        let scroll = NSScrollView(frame: frame)
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let tv = NSTextView(frame: frame)
        tv.isEditable = false
        tv.isSelectable = true
        tv.isRichText = false
        tv.drawsBackground = true
        tv.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        tv.textContainerInset = NSSize(width: 14, height: 14)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true

        scroll.documentView = tv
        self.textView = tv
        self.view = scroll
    }

    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
        var text: String
        do {
            let data = try Data(contentsOf: url)
            text = try msgToText(data)
        } catch {
            text = "Could not read this .msg file as plain text.\n\n\(error)"
        }
        DispatchQueue.main.async {
            self.textView.string = text
            handler(nil)
        }
    }
}
