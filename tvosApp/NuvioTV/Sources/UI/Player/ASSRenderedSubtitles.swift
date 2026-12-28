import Combine
import SwiftUI

/// Renders authored ASS/SSA frames over Aether's video surface.
struct ASSRenderedSubtitles: UIViewRepresentable {
    let renderer: LibassSubtitleRenderer
    let reloadSignal: PassthroughSubject<ASSRenderCoordinator.ReloadEvent, Never>
    let onCanvasSizeChanged: ((LibassSubtitleRenderer, CGSize, CGFloat) -> Void)?
    /// Lets the presentation thread draw the frames while playing (`ASSMetalPresenter`).
    var presentationDrive: ASSPresentationDrive?
    /// How far libass lifts the bottom lines (points), with `onBottomLiftChanged` to apply it.
    /// Unlike moving the whole picture, lines at the top stay on screen.
    var bottomLift: CGFloat = 0
    var onBottomLiftChanged: ((CGFloat) -> Void)?

    func makeUIView(context: Context) -> ASSFrameHostView {
        ASSFrameHostView(
            renderer: renderer,
            reloadSignal: reloadSignal,
            onCanvasSizeChanged: onCanvasSizeChanged,
            presentationDrive: presentationDrive
        )
    }

    func updateUIView(_ view: ASSFrameHostView, context: Context) {
        view.setBottomLift(bottomLift, onChange: onBottomLiftChanged)
    }

    static func dismantleUIView(_ view: ASSFrameHostView, coordinator: ()) {
        view.stopPresenting()
    }
}

/// Keeps the last frame while the renderer reloads (a new canvas size or a whole script),
/// when a nil frame can come even though the line on screen has not ended.
///
/// A renderer that makes frames for the GPU (`outputsGPUFrames`) shows them in a Metal layer
/// (`ASSMetalPresenter`); one that makes pictures shows them in image views.
@MainActor
final class ASSFrameHostView: UIView {
    private let renderer: LibassSubtitleRenderer
    private let onCanvasSizeChanged: ((LibassSubtitleRenderer, CGSize, CGFloat) -> Void)?
    private let presenter: ASSMetalPresenter?
    private let presentationDrive: ASSPresentationDrive?
    private var isRegisteredWithDrive = false
    /// Whether the last frame handed to `presenter` had something on it.
    private var presenterShowsFrame = false
    /// One view for each area of the frame (`ASSFrameImage.pieces`); spare ones stay hidden.
    private var imageViews: [UIImageView] = []
    private var displayScale: CGFloat {
        let scale = window?.screen.scale ?? traitCollection.displayScale
        return scale > 0 ? scale : 1.0
    }
    private var previousBounds = CGRect.zero
    private var cancellables = Set<AnyCancellable>()
    private var isReloading = false
    /// The picture each of `imageViews` shows, nil for a hidden one.
    private var displayedImages: [CGImage?] = []
    private var displayedImageScale: CGFloat?
    private var displayedDialogueIdentity: [String]?
    private var displayedRendererGeneration: Int?
    private var previousCanvasSize = CGSize.zero
    private var previousDisplayScale: CGFloat = 0
    private var appliedBottomLift: CGFloat?

    init(
        renderer: LibassSubtitleRenderer,
        reloadSignal: PassthroughSubject<ASSRenderCoordinator.ReloadEvent, Never>,
        onCanvasSizeChanged: ((LibassSubtitleRenderer, CGSize, CGFloat) -> Void)?,
        presentationDrive: ASSPresentationDrive? = nil
    ) {
        self.renderer = renderer
        self.onCanvasSizeChanged = onCanvasSizeChanged
        self.presentationDrive = presentationDrive
        presenter = ASSMetalPresenter(renderer: renderer, drive: presentationDrive)
        super.init(frame: .zero)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        if let presenter {
            if let videoLayer = presenter.videoOutput?.layer {
                layer.addSublayer(videoLayer)
            }
            layer.addSublayer(presenter.layer)
        } else {
            addImageView()
        }
        reloadSignal
            .sink { [weak self] event in
                guard let self else { return }
                switch event {
                case .began:
                    self.isReloading = true
                case .frameRendered(let snapshot):
                    guard !self.isReloading else { return }
                    self.acceptFrame(snapshot)
                case .finished(let snapshot):
                    self.isReloading = false
                    self.finishReload(snapshot)
                }
            }
            .store(in: &cancellables)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let presenter else { return }
        if window != nil {
            presenter.start()
            if !isRegisteredWithDrive {
                isRegisteredWithDrive = true
                presentationDrive?.register(ObjectIdentifier(renderer))
            }
        } else {
            stopPresenting()
        }
    }

    /// Takes the presenter off the presentation thread (the view left the screen).
    func stopPresenting() {
        presenter?.stop()
        if isRegisteredWithDrive {
            isRegisteredWithDrive = false
            presentationDrive?.unregister(ObjectIdentifier(renderer))
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !bounds.isEmpty else { return }
        if let presenter {
            // The last drawable is stretched to the new bounds until a frame for them comes.
            let scale = displayScale
            let drawableSize = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            presenter.layer.frame = bounds
            presenter.layer.contentsScale = scale
            presenter.videoOutput?.layer.frame = bounds
            CATransaction.commit()
            if presenter.layer.drawableSize != drawableSize {
                presenter.layer.drawableSize = drawableSize
                presenter.redisplay()
            }
        } else if !previousBounds.isEmpty, previousBounds != bounds {
            for (index, imageView) in imageViews.enumerated() where displayedImages[index] != nil {
                let old = imageView.frame
                imageView.frame = CGRect(
                    x: old.minX * bounds.width / previousBounds.width,
                    y: old.minY * bounds.height / previousBounds.height,
                    width: old.width * bounds.width / previousBounds.width,
                    height: old.height * bounds.height / previousBounds.height
                ).integral
            }
        }
        let scale = displayScale
        let canvasChanged = previousCanvasSize != bounds.size || previousDisplayScale != scale
        renderer.setCanvasSize(bounds.size, scale: scale)
        if canvasChanged {
            previousCanvasSize = bounds.size
            previousDisplayScale = scale
            onCanvasSizeChanged?(renderer, bounds.size, scale)
        }
    }

    func setBottomLift(_ points: CGFloat, onChange: ((CGFloat) -> Void)?) {
        guard appliedBottomLift != points else { return }
        appliedBottomLift = points
        onChange?(points)
    }

    private func acceptFrame(_ snapshot: ASSRenderSnapshot) {
        guard snapshot.rendererID == ObjectIdentifier(renderer) else { return }
        guard let image = snapshot.image else {
            hide()
            return
        }
        show(image, dialogueIdentity: snapshot.dialogueIdentity,
             rendererGeneration: snapshot.rendererGeneration)
    }

    private func show(_ image: ASSFrameImage, dialogueIdentity: [String], rendererGeneration: Int) {
        guard let presenter else {
            display(image, dialogueIdentity: dialogueIdentity, rendererGeneration: rendererGeneration)
            return
        }
        presenter.show(image.gpu)
        presenterShowsFrame = image.gpu != nil
        displayedDialogueIdentity = dialogueIdentity
        displayedRendererGeneration = rendererGeneration
    }

    /// Whether a frame is on screen. One the presentation thread drew while playing counts as
    /// showing the line the reload finished with: this view does not know its lines.
    private var showsFrame: Bool {
        guard let presenter else { return displayedImages.contains(where: { $0 != nil }) }
        return presenter.lastFrameCameFromDrive ? presenter.showsContent : presenterShowsFrame
    }

    private func finishReload(_ snapshot: ASSRenderSnapshot) {
        guard snapshot.rendererID == ObjectIdentifier(renderer) else { return }
        if let image = snapshot.image {
            show(image, dialogueIdentity: snapshot.dialogueIdentity,
                 rendererGeneration: snapshot.rendererGeneration)
            return
        }

        // A nil frame right after a reload can still mean an unchanged active line.
        // Preserve only when the final rendered offset still resolves to the same
        // active dialogue on the same track generation.
        let drawnByDrive = presenter?.lastFrameCameFromDrive == true
        guard showsFrame,
              !snapshot.dialogueIdentity.isEmpty,
              drawnByDrive || displayedDialogueIdentity == snapshot.dialogueIdentity,
              drawnByDrive || displayedRendererGeneration == snapshot.rendererGeneration else {
            hide()
            return
        }
    }

    /// Shows each area of `image` in its own view. A picture shown already stays in the view
    /// that has it, so only areas that changed are handed to Core Animation again.
    private func display(_ image: ASSFrameImage, dialogueIdentity: [String],
                         rendererGeneration: Int) {
        let scale = displayScale
        let scaleChanged = displayedImageScale != scale
        previousBounds = bounds
        while imageViews.count < image.pieces.count {
            addImageView()
        }

        var assigned = [Int?](repeating: nil, count: image.pieces.count)
        var taken = Set<Int>()
        if !scaleChanged {
            for (pieceIndex, piece) in image.pieces.enumerated() {
                if let viewIndex = displayedImages.indices.first(where: {
                    !taken.contains($0) && displayedImages[$0] === piece.image
                }) {
                    assigned[pieceIndex] = viewIndex
                    taken.insert(viewIndex)
                }
            }
        }
        var free = imageViews.indices.filter { !taken.contains($0) }.makeIterator()
        for (pieceIndex, piece) in image.pieces.enumerated() {
            let viewIndex: Int
            if let kept = assigned[pieceIndex] {
                viewIndex = kept
            } else {
                guard let next = free.next() else { continue }
                viewIndex = next
                imageViews[viewIndex].image = UIImage(cgImage: piece.image, scale: scale, orientation: .up)
                displayedImages[viewIndex] = piece.image
                taken.insert(viewIndex)
            }
            let imageView = imageViews[viewIndex]
            if imageView.frame != piece.rect { imageView.frame = piece.rect }
            if imageView.isHidden { imageView.isHidden = false }
        }
        for viewIndex in imageViews.indices where !taken.contains(viewIndex) {
            clear(viewIndex)
        }
        displayedImageScale = scale
        displayedDialogueIdentity = dialogueIdentity
        displayedRendererGeneration = rendererGeneration
    }

    private func addImageView() {
        let imageView = UIImageView()
        imageView.isUserInteractionEnabled = false
        imageView.contentMode = .scaleToFill
        imageView.isHidden = true
        addSubview(imageView)
        imageViews.append(imageView)
        displayedImages.append(nil)
    }

    private func clear(_ viewIndex: Int) {
        guard displayedImages[viewIndex] != nil || !imageViews[viewIndex].isHidden else { return }
        imageViews[viewIndex].image = nil
        imageViews[viewIndex].isHidden = true
        displayedImages[viewIndex] = nil
    }

    private func hide() {
        if let presenter {
            presenter.show(nil)
            presenterShowsFrame = false
        }
        for viewIndex in imageViews.indices {
            clear(viewIndex)
        }
        displayedImageScale = nil
        displayedDialogueIdentity = nil
        displayedRendererGeneration = nil
    }
}
