import CoreGraphics
import Foundation
import FuguangCore
import MetalKit
import SwiftUI
import UIKit

// MARK: - SwiftUI MetalPreviewView

/// SwiftUI `UIViewRepresentable` hosting a 60fps Display P3 `MTKView` with built-in
/// `.aspectFill`-accurate tap-to-focus/expose, pinch-to-zoom, and background/overlay pause gating.
public struct MetalPreviewView: UIViewRepresentable {

    public let renderer: MetalPreviewRenderer
    public var contentMode: PreviewContentMode
    /// When `true`, pauses Metal rendering cleanly (e.g. during scenePhase != .active or full-screen covers).
    public var isPaused: Bool
    /// Receives exact normalized `[0, 1]` sensor-image tap coordinates (accounting for `.aspectFill` crop).
    public var onTapToFocus: ((CGPoint) -> Void)?
    /// Receives exact normalized `[0, 1]` sensor-image coordinates on a 0.45s long press to lock AE/AF.
    public var onLongPressLockAEAF: ((CGPoint) -> Void)?
    /// Receives normalized vertical drag delta (`dy / viewHeight`; negative = drag up = brighter EV)
    /// from single-finger vertical drag without conflicting with pinch-to-zoom.
    public var onVerticalExposureDrag: ((CGFloat) -> Void)?
    /// Receives incremental pinch scale deltas (`1.0` = no change) on every gesture update.
    public var onPinchZoomScaleDelta: ((CGFloat) -> Void)?
    /// Invoked when a pinch-to-zoom gesture finishes or cancels.
    public var onPinchZoomEnded: (() -> Void)?

    public init(
        renderer: MetalPreviewRenderer,
        contentMode: PreviewContentMode = .aspectFill,
        isPaused: Bool = false,
        onTapToFocus: ((CGPoint) -> Void)? = nil,
        onLongPressLockAEAF: ((CGPoint) -> Void)? = nil,
        onVerticalExposureDrag: ((CGFloat) -> Void)? = nil,
        onPinchZoomScaleDelta: ((CGFloat) -> Void)? = nil,
        onPinchZoomEnded: (() -> Void)? = nil
    ) {
        self.renderer = renderer
        self.contentMode = contentMode
        self.isPaused = isPaused
        self.onTapToFocus = onTapToFocus
        self.onLongPressLockAEAF = onLongPressLockAEAF
        self.onVerticalExposureDrag = onVerticalExposureDrag
        self.onPinchZoomScaleDelta = onPinchZoomScaleDelta
        self.onPinchZoomEnded = onPinchZoomEnded
    }

    /// Convenience initializer binding directly to `CameraEngine`'s preview renderer and default
    /// tap-to-focus / long-press AE/AF lock / pinch-to-zoom handlers.
    @MainActor
    public init(
        cameraEngine: CameraEngine,
        contentMode: PreviewContentMode = .aspectFill,
        isPaused: Bool = false,
        onTapToFocus: ((CGPoint) -> Void)? = nil,
        onLongPressLockAEAF: ((CGPoint) -> Void)? = nil,
        onVerticalExposureDrag: ((CGFloat) -> Void)? = nil,
        onPinchZoomScaleDelta: ((CGFloat) -> Void)? = nil,
        onPinchZoomEnded: (() -> Void)? = nil
    ) {
        self.renderer = cameraEngine.previewRenderer
        self.contentMode = contentMode
        self.isPaused = isPaused
        self.onTapToFocus = { [weak cameraEngine] point in
            Task { @MainActor in
                cameraEngine?.focusAndExpose(at: point)
            }
            onTapToFocus?(point)
        }
        self.onLongPressLockAEAF = { [weak cameraEngine] point in
            Task { @MainActor in
                cameraEngine?.lockAEAF(atNormalizedPoint: point)
            }
            onLongPressLockAEAF?(point)
        }
        self.onVerticalExposureDrag = onVerticalExposureDrag
        self.onPinchZoomScaleDelta = { [weak cameraEngine] delta in
            Task { @MainActor in
                cameraEngine?.applyPinchZoomDelta(delta)
            }
            onPinchZoomScaleDelta?(delta)
        }
        self.onPinchZoomEnded = onPinchZoomEnded
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    public func makeUIView(context: Context) -> MTKView {
        let mtkView = MTKView(frame: .zero, device: renderer.metalDevice)
        renderer.updateContentMode(contentMode)
        renderer.setExternallyPaused(isPaused)
        renderer.configure(view: mtkView)
        mtkView.isMultipleTouchEnabled = true
        mtkView.isUserInteractionEnabled = true

        let tapRecognizer = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleTap(_:))
        )
        tapRecognizer.numberOfTapsRequired = 1
        mtkView.addGestureRecognizer(tapRecognizer)

        let longPressRecognizer = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:))
        )
        longPressRecognizer.minimumPressDuration = 0.45
        longPressRecognizer.allowableMovement = 14.0
        mtkView.addGestureRecognizer(longPressRecognizer)
        tapRecognizer.require(toFail: longPressRecognizer)

        let panRecognizer = UIPanGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleVerticalPan(_:))
        )
        panRecognizer.minimumNumberOfTouches = 1
        panRecognizer.maximumNumberOfTouches = 1
        panRecognizer.delegate = context.coordinator
        mtkView.addGestureRecognizer(panRecognizer)
        context.coordinator.verticalPanRecognizer = panRecognizer

        let pinchRecognizer = UIPinchGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handlePinch(_:))
        )
        pinchRecognizer.delegate = context.coordinator
        mtkView.addGestureRecognizer(pinchRecognizer)
        context.coordinator.pinchRecognizer = pinchRecognizer

        return mtkView
    }

    public func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.lastContentMode != contentMode {
            context.coordinator.lastContentMode = contentMode
            renderer.updateContentMode(contentMode)
        }
        if context.coordinator.lastIsPaused != isPaused {
            context.coordinator.lastIsPaused = isPaused
            renderer.setExternallyPaused(isPaused)
        }
        if uiView.delegate !== renderer {
            renderer.configure(view: uiView)
        } else if uiView.drawableSize != context.coordinator.lastDrawableSize {
            context.coordinator.lastDrawableSize = uiView.drawableSize
            renderer.syncDrawableSizeIfNeeded(uiView.drawableSize)
        }
    }

    public static func dismantleUIView(_ uiView: MTKView, coordinator: Coordinator) {
        coordinator.parent.renderer.detach(from: uiView)
    }

    // MARK: - Gesture Coordinator

    @MainActor
    public final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: MetalPreviewView
        var lastContentMode: PreviewContentMode
        var lastIsPaused: Bool
        var lastDrawableSize: CGSize = .zero
        weak var verticalPanRecognizer: UIPanGestureRecognizer?
        weak var pinchRecognizer: UIPinchGestureRecognizer?

        init(parent: MetalPreviewView) {
            self.parent = parent
            self.lastContentMode = parent.contentMode
            self.lastIsPaused = parent.isPaused
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended,
                  let view = recognizer.view,
                  view.bounds.width > 0,
                  view.bounds.height > 0 else {
                return
            }
            let location = recognizer.location(in: view)
            // P1-6 fix: map tap through exact .aspectFill content rect!
            let normalizedPoint = parent.renderer.viewPointToNormalizedImagePoint(
                location,
                in: view.bounds.size
            )
            parent.onTapToFocus?(normalizedPoint)
        }

        @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            guard recognizer.state == .began,
                  let view = recognizer.view,
                  view.bounds.width > 0,
                  view.bounds.height > 0 else {
                return
            }
            let location = recognizer.location(in: view)
            let normalizedPoint = parent.renderer.viewPointToNormalizedImagePoint(
                location,
                in: view.bounds.size
            )
            parent.onLongPressLockAEAF?(normalizedPoint)
        }

        @objc func handleVerticalPan(_ recognizer: UIPanGestureRecognizer) {
            guard recognizer.state == .changed,
                  let view = recognizer.view,
                  view.bounds.height > 0 else {
                return
            }
            let translation = recognizer.translation(in: view)
            recognizer.setTranslation(.zero, in: view)
            guard translation.y.isFinite, abs(translation.y) > 0.25 else { return }
            let normalizedDeltaY = translation.y / view.bounds.height
            parent.onVerticalExposureDrag?(normalizedDeltaY)
        }

        @objc func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
            switch recognizer.state {
            case .changed:
                let delta = recognizer.scale
                recognizer.scale = 1.0
                if delta.isFinite && delta > 0 {
                    parent.onPinchZoomScaleDelta?(delta)
                }
            case .ended, .cancelled, .failed:
                parent.onPinchZoomEnded?()
            default:
                break
            }
        }

        public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === verticalPanRecognizer,
               let pan = gestureRecognizer as? UIPanGestureRecognizer,
               let view = pan.view {
                guard parent.onVerticalExposureDrag != nil, pan.numberOfTouches == 1 else {
                    return false
                }
                let velocity = pan.velocity(in: view)
                return abs(velocity.y) > abs(velocity.x) * 1.4
            }
            return true
        }

        public func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // Never let two-finger pinch-zoom collide with single-finger vertical EV drag.
            if (gestureRecognizer === verticalPanRecognizer && otherGestureRecognizer === pinchRecognizer)
                || (gestureRecognizer === pinchRecognizer && otherGestureRecognizer === verticalPanRecognizer) {
                return false
            }
            return false
        }
    }
}
