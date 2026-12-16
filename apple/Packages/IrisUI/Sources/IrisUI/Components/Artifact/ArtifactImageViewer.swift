import SwiftUI

/// A picture from a document, opened full screen: pinch or double-tap to zoom, drag to move once it is larger than the screen.
struct ZoomedImage: Identifiable {
  let id = UUID()
  let image: CGImage
}

struct ArtifactImageViewer: View {
  let zoomed: ZoomedImage
  let dismiss: () -> Void

  /// The zoom the double tap goes to.
  private static let tapScale: CGFloat = 2.5
  private static let maxScale: CGFloat = 6

  @State private var scale: CGFloat = 1
  @State private var committedScale: CGFloat = 1
  @State private var offset: CGSize = .zero
  @State private var committedOffset: CGSize = .zero

  var body: some View {
    ZStack(alignment: .topTrailing) {
      Color.black.ignoresSafeArea()
      Image(decorative: zoomed.image, scale: 1)
        .resizable()
        .scaledToFit()
        .scaleEffect(scale)
        .offset(offset)
        .gesture(pan)
        .gesture(pinch)
        .onTapGesture(count: 2) { toggle() }
        .accessibilityElement()
        .accessibilityLabel(
          Text("Image", bundle: #bundle, comment: "VoiceOver label of a picture opened full screen from a document")
        )
        .accessibilityIdentifier("artifact.image")
      Button {
        dismiss()
      } label: {
        Text("Close", bundle: #bundle, comment: "Closes the full-screen picture")
      }
      .buttonStyle(.glass)
      .padding(Theme.Spacing.md)
      .accessibilityIdentifier("artifact.image.close")
    }
    #if os(macOS)
      .frame(minWidth: 640, minHeight: 480)
    #endif
  }

  private var pinch: some Gesture {
    MagnifyGesture()
      .onChanged { value in scale = min(max(committedScale * value.magnification, 1), Self.maxScale) }
      .onEnded { _ in
        committedScale = scale
        if scale <= 1 { reset() }
      }
  }

  private var pan: some Gesture {
    DragGesture()
      .onChanged { value in
        guard scale > 1 else { return }
        offset = CGSize(
          width: committedOffset.width + value.translation.width,
          height: committedOffset.height + value.translation.height)
      }
      .onEnded { _ in committedOffset = offset }
  }

  private func toggle() {
    withAnimation(.snappy) {
      if scale > 1 {
        reset()
      } else {
        scale = Self.tapScale
        committedScale = Self.tapScale
      }
    }
  }

  private func reset() {
    scale = 1
    committedScale = 1
    offset = .zero
    committedOffset = .zero
  }
}
