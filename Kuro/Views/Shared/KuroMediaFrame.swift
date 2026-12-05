import SwiftUI

/// Standardized hit-test-safe media surface for `.scaledToFill()` artwork.
///
/// `Image.resizable().scaledToFill()` expands layout bounds outside clipped containers;
/// `.clipped()` and `.clipShape(...)` only clip rendering, not SwiftUI hit-testing.
/// `KuroMediaFrame` anchors layout to `Color.clear`, keeps the fill-scaled image
/// non-interactive inside `.overlay(alignment:)`, and constrains both visual pixels
/// and hit-test bounds to `shape`.
struct KuroMediaFrame<ShapeType: Shape, Placeholder: View>: View {
    let url: URL?
    var maxPixelSize: Int? = nil
    var alignment: Alignment = .center
    var aspectRatio: CGFloat? = nil
    var shape: ShapeType
    var saturation: Double = 1.0
    var imageOffset: CGSize = .zero
    var verticalCropFraction: CGFloat? = nil
    var transaction: Transaction = Transaction()
    @ViewBuilder let placeholder: () -> Placeholder

    init(
        url: URL?,
        maxPixelSize: Int? = nil,
        alignment: Alignment = .center,
        aspectRatio: CGFloat? = nil,
        shape: ShapeType = Rectangle(),
        saturation: Double = 1.0,
        imageOffset: CGSize = .zero,
        verticalCropFraction: CGFloat? = nil,
        transaction: Transaction = Transaction(),
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.url = url
        self.maxPixelSize = maxPixelSize
        self.alignment = alignment
        self.aspectRatio = aspectRatio
        self.shape = shape
        self.saturation = saturation
        self.imageOffset = imageOffset
        self.verticalCropFraction = verticalCropFraction
        self.transaction = transaction
        self.placeholder = placeholder
    }

    var body: some View {
        container
            .overlay(alignment: verticalCropFraction != nil ? .top : alignment) {
                if let url {
                    KuroCachedAsyncImage(url: url, transaction: transaction, maxPixelSize: maxPixelSize) { phase in
                        switch phase {
                        case .success(let image):
                            fillOverlay(image)
                        default:
                            placeholder()
                        }
                    }
                    .allowsHitTesting(false)
                } else {
                    placeholder()
                        .allowsHitTesting(false)
                }
            }
            .clipShape(shape)
            .contentShape(shape)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func fillOverlay(_ image: Image) -> some View {
        if let fraction = verticalCropFraction {
            GeometryReader { frame in
                Color.clear.overlay(alignment: .top) {
                    fillImage(image)
                        .alignmentGuide(.top) { d in max(0, d.height - frame.size.height) * fraction }
                }
            }
        } else {
            fillImage(image)
        }
    }

    @ViewBuilder
    private var container: some View {
        if let aspectRatio {
            Color.clear.aspectRatio(aspectRatio, contentMode: .fit)
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private func fillImage(_ image: Image) -> some View {
        let filled = image
            .resizable()
            .scaledToFill()
        if saturation != 1.0 || imageOffset != .zero {
            filled
                .saturation(saturation)
                .offset(imageOffset)
        } else {
            filled
        }
    }
}
