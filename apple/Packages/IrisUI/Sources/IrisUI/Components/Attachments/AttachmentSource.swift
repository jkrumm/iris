import ImageIO
import IrisCore
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

#if canImport(UIKit)
  import Photos
  import UIKit
#endif
#if canImport(AppKit)
  import AppKit
#endif

/// Where a picture can come from. iPhone: the newest screenshot (only with photo access already given), the photo library through the
/// system picker (which needs none), the camera and the pasteboard. Mac: a file, and the pasteboard (drop and paste into the field
/// need no menu).
public enum AttachmentSource: String, Sendable, Identifiable, CaseIterable {
  case lastScreenshot
  case photos
  case camera
  case paste
  case file

  public var id: String { rawValue }

  /// The sources this device offers right now, in menu order. Asked when the menu opens, so the pasteboard and the photo access are current.
  @MainActor
  public static var available: [AttachmentSource] {
    var sources: [AttachmentSource] = []
    #if canImport(UIKit)
      if LastScreenshot.isAvailable { sources.append(.lastScreenshot) }
      sources.append(.photos)
      if UIImagePickerController.isSourceTypeAvailable(.camera) { sources.append(.camera) }
      if UIPasteboard.general.hasImages { sources.append(.paste) }
    #else
      sources.append(.file)
      if PastedPicture.isAvailable { sources.append(.paste) }
    #endif
    return sources
  }

  var systemImage: String {
    switch self {
    case .lastScreenshot: "camera.viewfinder"
    case .photos: "photo.on.rectangle"
    case .camera: "camera"
    case .paste: "doc.on.clipboard"
    case .file: "folder"
    }
  }

  var title: Text {
    switch self {
    case .lastScreenshot:
      Text("Last screenshot", bundle: #bundle, comment: "Menu entry that attaches the newest screenshot")
    case .photos: Text("Photos", bundle: #bundle, comment: "Menu entry that picks pictures from the photo library")
    case .camera: Text("Camera", bundle: #bundle, comment: "Menu entry that takes a picture")
    case .paste: Text("Paste", bundle: #bundle, comment: "Menu entry that attaches the picture on the pasteboard")
    case .file: Text("Choose file…", bundle: #bundle, comment: "Menu entry that picks a picture file on the Mac")
    }
  }
}

/// The plus button of a bar or field: a menu of the sources. `style` is the look of the button (the glass circle of the reply bar, a
/// plain icon beside a field).
public struct AttachmentMenu: View {
  public enum Style: Sendable {
    case glass
    case plain
  }

  private let style: Style
  private let isEnabled: Bool
  private let onChoose: (AttachmentSource) -> Void
  private let size: CGFloat

  public init(
    style: Style = .plain, size: CGFloat = Theme.Spacing.tapTarget, isEnabled: Bool = true,
    onChoose: @escaping (AttachmentSource) -> Void
  ) {
    self.style = style
    self.size = size
    self.isEnabled = isEnabled
    self.onChoose = onChoose
  }

  public var body: some View {
    Menu {
      ForEach(AttachmentSource.available) { source in
        Button {
          onChoose(source)
        } label: {
          Label {
            source.title
          } icon: {
            Image(systemName: source.systemImage)
          }
        }
        .accessibilityIdentifier("attachments.source.\(source.rawValue)")
      }
    } label: {
      icon
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .disabled(!isEnabled)
    .accessibilityLabel(
      Text("Add picture", bundle: #bundle, comment: "VoiceOver label of the plus button that attaches pictures")
    )
    .accessibilityIdentifier("attachments.add")
  }

  @ViewBuilder private var icon: some View {
    let image = Image(systemName: "plus")
      .font(.system(size: 20, weight: .semibold))
      .foregroundStyle(Theme.Accent.tint)
      .frame(width: size, height: size)
      .contentShape(.circle)
    switch style {
    case .glass: image.glassEffect(.regular.tint(Theme.Accent.tint.opacity(0.18)).interactive(), in: .circle)
    case .plain: image
    }
  }
}

extension View {
  /// Runs the source a menu chose and puts what it brings into `tray`. The request is reset as soon as it is taken up. The photo
  /// picker, the camera and the file chooser are presented from here; the pasteboard and the newest screenshot are read at once.
  /// A notice of the tray (limit, unreadable) is the screen's to show.
  public func attachmentSources(tray: AttachmentTray, request: Binding<AttachmentSource?>) -> some View {
    modifier(AttachmentSourcesModifier(tray: tray, request: request))
  }
}

private struct AttachmentSourcesModifier: ViewModifier {
  let tray: AttachmentTray
  @Binding var request: AttachmentSource?

  @State private var showsPhotos = false
  @State private var photoItems: [PhotosPickerItem] = []
  @State private var showsFiles = false
  #if canImport(UIKit)
    @State private var showsCamera = false
  #endif

  func body(content: Content) -> some View {
    content
      .onChange(of: request) { _, source in
        guard let source else { return }
        request = nil
        run(source)
      }
      .photosPicker(
        isPresented: $showsPhotos, selection: $photoItems,
        maxSelectionCount: max(CreateTextMemoRequest.maxImages - tray.count, 1), matching: .images
      )
      .onChange(of: photoItems) { _, items in
        guard !items.isEmpty else { return }
        photoItems = []
        Task {
          var unreadable = false
          for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self) else {
              unreadable = true
              continue
            }
            await tray.add(data)
          }
          // After the pictures that did load: an add clears the notice of the one before.
          if unreadable { await tray.add(Data()) }
        }
      }
      .fileImporter(isPresented: $showsFiles, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
        guard case .success(let urls) = result else { return }
        Task { for url in urls { await tray.add(contentsOf: url) } }
      }
      #if canImport(UIKit)
        .fullScreenCover(isPresented: $showsCamera) {
          CameraPicker(
            onPicture: { data in
              showsCamera = false
              Task { await tray.add(data) }
            }, onCancel: { showsCamera = false }
          )
          .ignoresSafeArea()
        }
      #endif
  }

  private func run(_ source: AttachmentSource) {
    switch source {
    case .photos: showsPhotos = true
    case .file: showsFiles = true
    case .camera:
      #if canImport(UIKit)
        showsCamera = true
      #endif
    case .paste:
      guard let data = PastedPicture.data() else { return }
      Task { await tray.add(data) }
    case .lastScreenshot:
      #if canImport(UIKit)
        Task {
          guard let data = await LastScreenshot.latest() else { return }
          await tray.add(data)
        }
      #endif
    }
  }
}

extension AttachmentTray {
  /// Reads a picture file the user chose (a security-scoped URL from the file chooser) and adds it.
  public func add(contentsOf url: URL) async {
    let data = await Self.read(url)
    guard let data else {
      await add(Data())
      return
    }
    await add(data)
  }

  @concurrent
  private static func read(_ url: URL) async -> Data? {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    return try? Data(contentsOf: url)
  }
}

/// The picture on the pasteboard, as bytes.
enum PastedPicture {
  @MainActor
  static var isAvailable: Bool {
    #if canImport(UIKit)
      UIPasteboard.general.hasImages
    #else
      NSPasteboard.general.canReadObject(forClasses: [NSImage.self], options: nil)
    #endif
  }

  @MainActor
  static func data() -> Data? {
    #if canImport(UIKit)
      UIPasteboard.general.image?.jpegData(compressionQuality: 1)
    #else
      let pasteboard = NSPasteboard.general
      return pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff)
    #endif
  }
}

#if canImport(UIKit)
  /// The newest screenshot of the photo library, read only when the app already has access (the app never asks for it: the
  /// photo picker needs none).
  enum LastScreenshot {
    static var isAvailable: Bool {
      let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
      return status == .authorized || status == .limited
    }

    static func latest() async -> Data? {
      guard isAvailable else { return nil }
      let options = PHFetchOptions()
      options.predicate = NSPredicate(format: "(mediaSubtypes & %d) != 0", PHAssetMediaSubtype.photoScreenshot.rawValue)
      options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
      options.fetchLimit = 1
      guard let asset = PHAsset.fetchAssets(with: .image, options: options).firstObject else { return nil }
      let request = PHImageRequestOptions()
      request.isNetworkAccessAllowed = true
      request.deliveryMode = .highQualityFormat
      request.version = .current
      return await withCheckedContinuation { continuation in
        PHImageManager.default().requestImageDataAndOrientation(for: asset, options: request) { data, _, _, _ in
          continuation.resume(returning: data)
        }
      }
    }
  }

  /// The system camera. The audio session of a take that is recording is interrupted while it is up and resumes after it
  /// (`CaptureSession` handles the interruption).
  struct CameraPicker: UIViewControllerRepresentable {
    let onPicture: (Data) -> Void
    let onCancel: () -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
      let controller = UIImagePickerController()
      controller.sourceType = .camera
      controller.delegate = context.coordinator
      return controller
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
      let parent: CameraPicker
      init(_ parent: CameraPicker) { self.parent = parent }

      func imagePickerController(
        _ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
      ) {
        guard let image = info[.originalImage] as? UIImage, let data = image.jpegData(compressionQuality: 1) else {
          parent.onCancel()
          return
        }
        parent.onPicture(data)
      }

      func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.onCancel() }
    }
  }
#endif

#if canImport(AppKit)
  extension View {
    /// Takes pictures dropped on the view (files from Finder or pictures from another app) into `tray`.
    public func attachmentDrop(tray: AttachmentTray, isTargeted: Binding<Bool>? = nil) -> some View {
      onDrop(of: [.image, .fileURL], isTargeted: isTargeted) { providers in
        PictureProviders.load(providers, into: tray)
        return true
      }
    }

    /// Takes a picture pasted with Edit → Paste (⌘V) into `tray`; text still pastes into the field as before.
    public func attachmentPaste(tray: AttachmentTray) -> some View {
      onPasteCommand(of: [.image, .fileURL]) { providers in PictureProviders.load(providers, into: tray) }
    }
  }

  enum PictureProviders {
    static func load(_ providers: [NSItemProvider], into tray: AttachmentTray) {
      for provider in providers {
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
          provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
            guard let data else { return }
            Task { @MainActor in await tray.add(data) }
          }
        } else if provider.canLoadObject(ofClass: URL.self) {
          _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            Task { @MainActor in await tray.add(contentsOf: url) }
          }
        }
      }
    }
  }
#endif
