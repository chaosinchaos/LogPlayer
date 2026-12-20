import SwiftUI
import MetalKit
import AppKit

public final class InteractiveMetalView: MTKView {
    public var onDropURLs: (([URL]) -> Void)?
    public var onSplitDrag: ((Double) -> Void)?
    public var onDoubleClick: (() -> Void)?
    public var isSplitEnabled: Bool = false

    private var isDraggingSplit: Bool = false

    public override var mouseDownCanMoveWindow: Bool { !isSplitEnabled }

    public override init(frame frameRect: CGRect, device: MTLDevice?) {
        super.init(frame: frameRect, device: device)
        registerForDraggedTypes([.fileURL])
    }

    public required init(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL])
    }

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        return .copy
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let items = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true
        ]) as? [URL], !items.isEmpty else {
            return false
        }
        onDropURLs?(items)
        return true
    }

    public override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        if isSplitEnabled {
            isDraggingSplit = true
            updateSplit(from: event)
            return
        }
        super.mouseDown(with: event)
    }

    public override func mouseDragged(with event: NSEvent) {
        if isSplitEnabled && isDraggingSplit {
            updateSplit(from: event)
            return
        }
        super.mouseDragged(with: event)
    }

    public override func mouseUp(with event: NSEvent) {
        isDraggingSplit = false
        super.mouseUp(with: event)
    }

    private func updateSplit(from event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard bounds.width > 1 else { return }
        let normalized = max(0.02, min(0.98, Double(pt.x / bounds.width)))
        onSplitDrag?(normalized)
    }
}

public struct MetalPlayerNSView: NSViewRepresentable {
    @ObservedObject public var controller: VideoPlayerController
    public var onDropURLs: (([URL]) -> Void)?
    public var onDoubleClick: (() -> Void)?

    public init(
        controller: VideoPlayerController,
        onDropURLs: (([URL]) -> Void)? = nil,
        onDoubleClick: (() -> Void)? = nil
    ) {
        self.controller = controller
        self.onDropURLs = onDropURLs
        self.onDoubleClick = onDoubleClick
    }

    public func makeNSView(context: Context) -> InteractiveMetalView {
        let view = InteractiveMetalView(frame: .zero, device: controller.renderer?.device)
        controller.renderer?.configure(view: view)
        view.onDropURLs = onDropURLs
        view.onDoubleClick = onDoubleClick
        view.onSplitDrag = { pos in
            DispatchQueue.main.async {
                controller.splitPosition = pos
            }
        }
        return view
    }

    public func updateNSView(_ nsView: InteractiveMetalView, context: Context) {
        nsView.isSplitEnabled = controller.splitCompareEnabled
        nsView.onDropURLs = onDropURLs
        nsView.onDoubleClick = onDoubleClick
        nsView.isPaused = (controller.currentURL == nil)
        nsView.preferredFramesPerSecond = controller.isPlaying ? 120 : 30
    }
}
