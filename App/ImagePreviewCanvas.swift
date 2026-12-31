import AppKit
import QuartzCore
import SwiftUI

/// Only the open preview owns this view. Gesture events move one image layer directly, without laying out the mail UI.
struct ImagePreviewSurface: NSViewRepresentable {
    let preview: InlineImagePreview
    let dismiss: () -> Void

    func makeNSView(context: Context) -> ImagePreviewCanvas {
        let view = ImagePreviewCanvas(asset: preview.asset)
        preview.canvas = view
        view.dismiss = dismiss
        return view
    }

    func updateNSView(_ view: ImagePreviewCanvas, context: Context) {
        view.dismiss = dismiss
    }
}

@MainActor
final class ImagePreviewCanvas: NSView {
    enum Command: Int {
        case zoomIn, zoomOut, fitOrReal, rotateLeft, rotateRight
        case panLeft, panRight, panUp, panDown

        init?(key: NSEvent) {
            switch key.charactersIgnoringModifiers {
            case "+", "=": self = .zoomIn
            case "-": self = .zoomOut
            case "0": self = .fitOrReal
            case "[": self = .rotateLeft
            case "]": self = .rotateRight
            case "\u{F702}": self = .panLeft
            case "\u{F703}": self = .panRight
            case "\u{F700}": self = .panUp
            case "\u{F701}": self = .panDown
            default: return nil
            }
        }
    }

    private enum Sizing { case fit, actualPixels, free }
    private let imageLayer = CALayer()
    private let pictureSize: CGSize
    private let pixelsPerPoint: CGFloat
    private var sizing = Sizing.fit
    private var scale: CGFloat = 1
    private var angle: CGFloat = 0
    private var offset = CGPoint.zero
    private var press: CGPoint?
    private var previousDragPoint = CGPoint.zero
    private var dragged = false
    var dismiss: (() -> Void)?

    init(asset: LoadedInlineImage) {
        let picture = asset.picture
        pictureSize = picture.size
        pixelsPerPoint = picture.representations.compactMap { rep -> CGFloat? in
            guard rep.pixelsWide > 0, rep.pixelsHigh > 0, picture.size.width > 0, picture.size.height > 0 else { return nil }
            return sqrt(CGFloat(rep.pixelsWide) / picture.size.width * CGFloat(rep.pixelsHigh) / picture.size.height)
        }.max() ?? 1
        super.init(frame: .zero)
        // The root clips to the viewport. Never allocate a surface the size of the magnified picture.
        let clip = CALayer()
        layer = clip
        wantsLayer = true
        // Not `masksToBounds`: AppKit sets that from this, and a view doesn't clip unless it is told to.
        clipsToBounds = true
        imageLayer.bounds.size = pictureSize
        imageLayer.backgroundColor = NSColor(srgbRed: 0xF4/255, green: 0xF1/255, blue: 0xEA/255, alpha: 1).cgColor
        let repScale = picture.recommendedLayerContentsScale(pixelsPerPoint)
        imageLayer.contentsScale = repScale
        imageLayer.contents = picture.layerContents(forContentsScale: repScale)
        clip.addSublayer(imageLayer)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(asset.filename)
        setAccessibilityHelp("Pinch to zoom, scroll or drag to pan, twist to rotate. Click to close.")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var middle: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }
    private var actualScale: CGFloat { pixelsPerPoint / (window?.backingScaleFactor ?? 1) }
    private func rotatedSize(_ angle: CGFloat) -> CGSize {
        let c = abs(cos(angle)), s = abs(sin(angle))
        return CGSize(width: pictureSize.width * c + pictureSize.height * s,
                      height: pictureSize.height * c + pictureSize.width * s)
    }
    private func fitScale(at angle: CGFloat) -> CGFloat {
        let size = rotatedSize(angle)
        return min(bounds.width / max(1, size.width), bounds.height / max(1, size.height))
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0, bounds.height > 0 else { return }
        switch sizing {
        case .fit: scale = fitScale(at: angle)
        case .actualPixels: scale = actualScale
        case .free: break
        }
        applyTransform()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    private func applyTransform() {
        let size = rotatedSize(angle)
        // Center axes that fit. On overflowing axes, keep the outermost edge within reach.
        let xLimit = max(0, (size.width * scale - bounds.width) / 2)
        let yLimit = max(0, (size.height * scale - bounds.height) / 2)
        offset.x = min(xLimit, max(-xLimit, offset.x))
        offset.y = min(yLimit, max(-yLimit, offset.y))
        let position = CGPoint(x: middle.x + offset.x, y: middle.y + offset.y)
        let transform = CGAffineTransform(rotationAngle: angle).scaledBy(x: scale, y: scale)
        guard position != imageLayer.position || transform != imageLayer.affineTransform() else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.position = position
        imageLayer.setAffineTransform(transform)
        CATransaction.commit()
    }

    /// Preserve the point under the fingers across both zoom and rotation (until an edge is reached).
    private func transform(to newScale: CGFloat, by radians: CGFloat = 0, around anchor: CGPoint) {
        guard scale > 0, newScale.isFinite, radians.isFinite else { return }
        let fit = fitScale(at: angle + radians)
        let next = min(max(fit, actualScale) * 16, max(min(fit, actualScale) / 8, newScale))
        let ratio = next / scale
        let dx = middle.x + offset.x - anchor.x, dy = middle.y + offset.y - anchor.y
        let c = cos(radians), s = sin(radians)
        offset = CGPoint(x: anchor.x - middle.x + ratio * (dx * c - dy * s),
                         y: anchor.y - middle.y + ratio * (dx * s + dy * c))
        scale = next
        angle = (angle + radians).truncatingRemainder(dividingBy: 2 * .pi)
        applyTransform()
    }

    private func pan(x: CGFloat, y: CGFloat) {
        offset.x += x
        offset.y += y
        applyTransform()
    }

    func perform(_ command: Command) {
        switch command {
        case .zoomIn, .zoomOut:
            sizing = .free
            transform(to: scale * (command == .zoomIn ? 1.25 : 0.8), around: middle)
        // It opens fitted: `0` shows its real size, and fits it again from there or from any zoom.
        case .fitOrReal where sizing == .fit:
            sizing = .actualPixels
            transform(to: actualScale, around: middle)
        case .fitOrReal:
            sizing = .fit
            angle = 0
            offset = .zero
            transform(to: fitScale(at: 0), around: middle)
        case .rotateLeft, .rotateRight:
            let delta: CGFloat = command == .rotateLeft ? .pi / 2 : -.pi / 2
            transform(to: sizing == .fit ? fitScale(at: angle + delta) : scale, by: delta, around: middle)
        case .panLeft: pan(x: 64, y: 0)
        case .panRight: pan(x: -64, y: 0)
        case .panUp: pan(x: 0, y: -64)
        case .panDown: pan(x: 0, y: 64)
        }
    }

    override func magnify(with event: NSEvent) {
        guard event.magnification != 0 else { return }
        sizing = .free
        transform(to: scale * (1 + event.magnification), around: convert(event.locationInWindow, from: nil))
    }

    override func rotate(with event: NSEvent) {
        guard event.rotation != 0 else { return }
        sizing = .free
        transform(to: scale, by: CGFloat(event.rotation) * .pi / 180, around: convert(event.locationInWindow, from: nil))
    }

    override func smartMagnify(with event: NSEvent) {
        if sizing != .fit { perform(.fitOrReal); return }
        sizing = .free
        transform(to: max(actualScale, scale * 2), around: convert(event.locationInWindow, from: nil))
    }

    override func scrollWheel(with event: NSEvent) {
        let step: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        if event.modifierFlags.contains(.command) {
            sizing = .free
            transform(to: scale * exp(event.scrollingDeltaY * step * 0.012), around: convert(event.locationInWindow, from: nil))
        } else {
            pan(x: event.scrollingDeltaX * step, y: -event.scrollingDeltaY * step)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        func add(_ title: String, _ key: String, _ command: Command) {
            let item = menu.addItem(withTitle: title, action: #selector(chooseCommand(_:)), keyEquivalent: key)
            item.keyEquivalentModifierMask = []
            item.target = self
            item.tag = command.rawValue
        }
        add("Zoom In", "+", .zoomIn)
        add("Zoom Out", "-", .zoomOut)
        add(sizing == .fit ? "Real Size" : "Fit to the Window", "0", .fitOrReal)
        menu.addItem(.separator())
        add("Rotate Left", "[", .rotateLeft)
        add("Rotate Right", "]", .rotateRight)
        return menu
    }

    @objc private func chooseCommand(_ item: NSMenuItem) {
        if let command = Command(rawValue: item.tag) { perform(command) }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        press = point
        previousDragPoint = point
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard dragged || hypot(point.x - press.x, point.y - press.y) >= 3 else { return }
        dragged = true
        pan(x: point.x - previousDragPoint.x, y: point.y - previousDragPoint.y)
        previousDragPoint = point
    }

    override func mouseUp(with event: NSEvent) {
        let clicked = press != nil && !dragged && bounds.contains(convert(event.locationInWindow, from: nil))
        press = nil
        if clicked { dismiss?() }
    }
}
