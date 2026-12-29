import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import FuguangCore
import Metal
import MetalKit
import SwiftUI
import UIKit


// MARK: - Coordinate Mapping & Off-Main-Thread Metal GPU Rendering

extension MetalPreviewRenderer {

    // MARK: - Exact `.aspectFill` / `.aspectFit` Coordinate Mapping (P1-6 Fix)

    /// Converts a point in SwiftUI/UIKit view coordinates (top-left origin) into exact normalized
    /// `[0, 1]` sensor-image coordinates accounting for `.aspectFill` / `.aspectFit` scaling & crop.
    public nonisolated func viewPointToNormalizedImagePoint(_ viewPoint: CGPoint, in viewSize: CGSize) -> CGPoint {
        guard viewSize.width > 0, viewSize.height > 0 else {
            return CGPoint(x: 0.5, y: 0.5)
        }
        let contentRect = renderedContentRect(in: viewSize)
        guard contentRect.width > 0, contentRect.height > 0 else {
            let nx = min(max(viewPoint.x / viewSize.width, 0.0), 1.0)
            let ny = min(max(viewPoint.y / viewSize.height, 0.0), 1.0)
            return CGPoint(x: nx, y: ny)
        }
        let nx = min(max((viewPoint.x - contentRect.origin.x) / contentRect.width, 0.0), 1.0)
        let ny = min(max((viewPoint.y - contentRect.origin.y) / contentRect.height, 0.0), 1.0)
        return CGPoint(x: nx, y: ny)
    }

    /// Converts a normalized `[0, 1]` rect in sensor-image coordinates (e.g., AI `GuideBox`) into
    /// exact SwiftUI/UIKit view coordinates matching the `.aspectFill` / `.aspectFit` presentation.
    public nonisolated func normalizedImageRectToViewRect(_ normalizedRect: CGRect, in viewSize: CGSize) -> CGRect {
        guard viewSize.width > 0, viewSize.height > 0 else { return .zero }
        let contentRect = renderedContentRect(in: viewSize)
        guard contentRect.width > 0, contentRect.height > 0 else {
            return CGRect(
                x: normalizedRect.origin.x * viewSize.width,
                y: normalizedRect.origin.y * viewSize.height,
                width: normalizedRect.size.width * viewSize.width,
                height: normalizedRect.size.height * viewSize.height
            )
        }
        return CGRect(
            x: contentRect.origin.x + normalizedRect.origin.x * contentRect.width,
            y: contentRect.origin.y + normalizedRect.origin.y * contentRect.height,
            width: normalizedRect.size.width * contentRect.width,
            height: normalizedRect.size.height * contentRect.height
        )
    }

    /// Computes the exact scaled & centered image rectangle inside `viewSize` (top-left origin).
    public nonisolated func renderedContentRect(in viewSize: CGSize) -> CGRect {
        guard viewSize.width > 0, viewSize.height > 0 else { return .zero }

        let (srcSize, mode) = renderState.read { ($0.lastSourceSize, $0.contentMode) }

        guard srcSize.width > 0, srcSize.height > 0 else {
            return CGRect(origin: .zero, size: viewSize)
        }

        let scaleX = viewSize.width / srcSize.width
        let scaleY = viewSize.height / srcSize.height
        let scale = (mode == .aspectFill) ? max(scaleX, scaleY) : min(scaleX, scaleY)
        let scaledW = srcSize.width * scale
        let scaledH = srcSize.height * scale
        let originX = (viewSize.width - scaledW) * 0.5
        let originY = (viewSize.height - scaledH) * 0.5
        return CGRect(x: originX, y: originY, width: scaledW, height: scaledH)
    }


    // MARK: - Off-Main-Thread Metal Rendering (Zero @MainActor Blocking + Scale-Before-Grading)

    internal nonisolated func scheduleRenderIfNeeded() {
        // Non-blocking admission check: if 2 drawables are already in flight on GPU, drop cleanly in ~1µs.
        // Capture `sem` strongly so deallocation of self mid-flight never leaves a libdispatch semaphore in use.
        let sem = inFlightSemaphore
        guard sem.wait(timeout: .now()) == .success else { return }
        metalRenderQueue.async { [weak self] in
            guard let self = self else {
                sem.signal()
                return
            }
            self.renderOffMainThread(semaphore: sem)
        }
    }

    internal nonisolated func scheduleRenderIfDirty() {
        let shouldRender = renderState.read { state in
            state.isRenderingAllowed
                && state.metalLayer != nil
                && state.latestPixelBuffer != nil
                && (state.isTransitioningRecipe || (state.frameSequence != state.lastRenderedSequence) || state.stateDirty)
        }

        if shouldRender {
            scheduleRenderIfNeeded()
        }
    }

    internal nonisolated func renderOffMainThread(semaphore sem: DispatchSemaphore) {
        var semaphoreOwnershipTransferred = false
        defer {
            if !semaphoreOwnershipTransferred {
                sem.signal()
            }
        }

        guard let commandQueue = pipeline.commandQueue else { return }

        let now = ProcessInfo.processInfo.systemUptime
        struct FrameSnapshot {
            let metalLayer: CAMetalLayer
            let pixelBuffer: CVPixelBuffer
            let cachedDrawableSize: CGSize
            let currentFrameSequence: UInt64
            let recipe: ColorRecipe
            let masks: SemanticMasks?
            let blurRadius: Double
            let isSuspended: Bool
            let isMirrored: Bool
            let contentMode: PreviewContentMode
        }

        guard let snapshot = renderState.withLock({ state -> FrameSnapshot? in
            guard state.isRenderingAllowed,
                  let metalLayer = state.metalLayer,
                  let pixelBuffer = state.latestPixelBuffer else {
                return nil
            }
            let cachedDrawableSize = state.drawableSize
            if state.isTransitioningRecipe {
                let elapsed = max(0.0, now - state.transitionStartTime)
                let progress = min(max(elapsed / max(state.transitionDuration, 1e-4), 0.0), 1.0)
                let inv = 1.0 - progress
                let eased = 1.0 - (inv * inv * inv)
                if progress >= 1.0 {
                    state.recipe = state.transitionToRecipe
                    state.isTransitioningRecipe = false
                    state.transitionDuration = 0
                } else {
                    state.recipe = state.transitionFromRecipe.interpolated(to: state.transitionToRecipe, t: eased)
                }
                state.stateDirty = true
            }
            let needsDraw = (state.frameSequence != state.lastRenderedSequence) || state.stateDirty
            guard needsDraw else { return nil }
            let currentFrameSequence = state.frameSequence
            state.lastRenderedSequence = currentFrameSequence
            state.lastRenderUptime = now
            state.stateDirty = state.isTransitioningRecipe
            return FrameSnapshot(
                metalLayer: metalLayer,
                pixelBuffer: pixelBuffer,
                cachedDrawableSize: cachedDrawableSize,
                currentFrameSequence: currentFrameSequence,
                recipe: state.recipe,
                masks: state.masks,
                blurRadius: state.virtualApertureBlurRadius,
                isSuspended: state.isGradingSuspended,
                isMirrored: state.isMirrored,
                contentMode: state.contentMode
            )
        }) else {
            return
        }

        let metalLayer = snapshot.metalLayer
        let pixelBuffer = snapshot.pixelBuffer
        let cachedDrawableSize = snapshot.cachedDrawableSize
        let currentFrameSequence = snapshot.currentFrameSequence
        let recipe = snapshot.recipe
        let masks = snapshot.masks
        let blurRadius = snapshot.blurRadius
        let isSuspended = snapshot.isSuspended
        let isMirrored = snapshot.isMirrored
        let contentMode = snapshot.contentMode

        let effectiveSize = (cachedDrawableSize.width > 1 && cachedDrawableSize.height > 1)
            ? cachedDrawableSize
            : metalLayer.drawableSize
        guard effectiveSize.width > 1, effectiveSize.height > 1 else { return }

        autoreleasepool {
            // Acquire drawable off main thread (CAMetalLayer.nextDrawable() is thread-safe and bounded by semaphore).
            guard let drawable = metalLayer.nextDrawable() else { return }
            let textureSize = CGSize(
                width: CGFloat(drawable.texture.width),
                height: CGFloat(drawable.texture.height)
            )
            guard textureSize.width > 1, textureSize.height > 1 else { return }

            var source = CIImage(cvPixelBuffer: pixelBuffer)
            guard !source.extent.isEmpty,
                  !source.extent.isInfinite,
                  source.extent.width > 1,
                  source.extent.height > 1 else {
                return
            }

            if source.extent.origin != .zero {
                source = source.transformed(
                    by: CGAffineTransform(translationX: -source.extent.origin.x, y: -source.extent.origin.y)
                )
            }

            let srcWidth = source.extent.width
            let srcHeight = source.extent.height
            let scaleX = textureSize.width / max(srcWidth, 1.0)
            let scaleY = textureSize.height / max(srcHeight, 1.0)
            let targetScale: CGFloat = (contentMode == .aspectFill) ? max(scaleX, scaleY) : min(scaleX, scaleY)

            let scaledWidth = srcWidth * targetScale
            let scaledHeight = srcHeight * targetScale
            let offsetX = (textureSize.width - scaledWidth) * 0.5
            let offsetY = (textureSize.height - scaledHeight) * 0.5
            let drawableBounds = CGRect(origin: .zero, size: textureSize)
            let frameSeed = Int(currentFrameSequence & 0x7FFF_FFFF)

            let finalImage: CIImage
            if isSuspended {
                var passthrough = source
                if isMirrored {
                    passthrough = passthrough.transformed(
                        by: CGAffineTransform(scaleX: -1.0, y: 1.0)
                            .concatenating(CGAffineTransform(translationX: srcWidth, y: 0.0))
                    )
                }
                let positioned = passthrough
                    .transformed(by: CGAffineTransform(scaleX: targetScale, y: targetScale))
                    .transformed(by: CGAffineTransform(translationX: offsetX, y: offsetY))
                if contentMode == .aspectFit {
                    let backdrop = CIImage(color: CIColor.black).cropped(to: drawableBounds)
                    finalImage = positioned.composited(over: backdrop).cropped(to: drawableBounds)
                } else {
                    finalImage = positioned.cropped(to: drawableBounds)
                }
            } else if let masks = masks {
                // Masked path (virtual bokeh / local adjustments): downscale FIRST (up to 4.4x fewer pixels than 12MP)
                // while keeping uncropped aspect ratio aligned 1:1 with Vision masks, then mirror & position.
                let downScale = min(1.0, targetScale)
                let preScaled = (downScale < 0.999)
                    ? source.transformed(by: CGAffineTransform(scaleX: downScale, y: downScale))
                    : source
                var graded = gradingEngine.renderPreview(
                    ciImage: preScaled,
                    recipe: recipe,
                    masks: masks,
                    depthMap: nil,
                    virtualApertureBlurRadius: blurRadius,
                    applyGeometry: false,
                    frameSeed: frameSeed
                )
                if graded.extent.origin != .zero {
                    graded = graded.transformed(
                        by: CGAffineTransform(translationX: -graded.extent.origin.x, y: -graded.extent.origin.y)
                    )
                }
                if isMirrored {
                    let width = graded.extent.width
                    graded = graded.transformed(
                        by: CGAffineTransform(scaleX: -1.0, y: 1.0)
                            .concatenating(CGAffineTransform(translationX: width, y: 0.0))
                    )
                }
                let remainingScale = targetScale / max(downScale, 1e-4)
                let positioned = graded
                    .transformed(by: CGAffineTransform(scaleX: remainingScale, y: remainingScale))
                    .transformed(by: CGAffineTransform(translationX: offsetX, y: offsetY))
                if contentMode == .aspectFit {
                    let backdrop = CIImage(color: CIColor.black).cropped(to: drawableBounds)
                    finalImage = positioned.composited(over: backdrop).cropped(to: drawableBounds)
                } else {
                    finalImage = positioned.cropped(to: drawableBounds)
                }
            } else {
                // Fast path (99.9% of live frames): mirror + scale + crop to exact drawable resolution BEFORE grading!
                var prepared = source
                if isMirrored {
                    prepared = prepared.transformed(
                        by: CGAffineTransform(scaleX: -1.0, y: 1.0)
                            .concatenating(CGAffineTransform(translationX: srcWidth, y: 0.0))
                    )
                }
                if contentMode == .aspectFill {
                    let croppedToDrawable = prepared
                        .transformed(by: CGAffineTransform(scaleX: targetScale, y: targetScale))
                        .transformed(by: CGAffineTransform(translationX: offsetX, y: offsetY))
                        .cropped(to: drawableBounds)
                    finalImage = gradingEngine.renderPreview(
                        ciImage: croppedToDrawable,
                        recipe: recipe,
                        masks: nil,
                        depthMap: nil,
                        virtualApertureBlurRadius: 0.0,
                        applyGeometry: false,
                        frameSeed: frameSeed
                    ).cropped(to: drawableBounds)
                } else {
                    let scaledImage = prepared.transformed(
                        by: CGAffineTransform(scaleX: targetScale, y: targetScale)
                    )
                    let graded = gradingEngine.renderPreview(
                        ciImage: scaledImage,
                        recipe: recipe,
                        masks: nil,
                        depthMap: nil,
                        virtualApertureBlurRadius: 0.0,
                        applyGeometry: false,
                        frameSeed: frameSeed
                    )
                    let positioned = graded.transformed(
                        by: CGAffineTransform(translationX: offsetX, y: offsetY)
                    )
                    let backdrop = CIImage(color: CIColor.black).cropped(to: drawableBounds)
                    finalImage = positioned.composited(over: backdrop).cropped(to: drawableBounds)
                }
            }

            // Re-verify foreground permission immediately before committing GPU work (zero background Metal crashes).
            let stillAllowed = renderState.read(\.isRenderingAllowed)
            guard stillAllowed else { return }

            guard let commandBuffer = commandQueue.makeCommandBuffer() else { return }

            pipeline.previewCIContext.render(
                finalImage,
                to: drawable.texture,
                commandBuffer: commandBuffer,
                bounds: drawableBounds,
                colorSpace: gradingEngine.outputColorSpace
            )

            // Transfer semaphore release ownership to Metal GPU completion handler.
            semaphoreOwnershipTransferred = true
            commandBuffer.addCompletedHandler { [weak self] _ in
                sem.signal()
                self?.scheduleRenderIfDirty()
            }
            commandBuffer.present(drawable)
            commandBuffer.commit()
        }
    }
}

