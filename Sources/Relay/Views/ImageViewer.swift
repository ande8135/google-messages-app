import AppKit
import SwiftUI

/// Full-window photo viewer: click a photo in a conversation to open it.
/// Pinch or double-click to zoom (scroll to pan), ← → for other photos in the
/// thread, Esc or a click outside the photo to close.
struct ImageViewerOverlay: View {
    let viewer: ImageViewerState
    @Environment(MessagesStore.self) private var store
    @State private var image: NSImage?
    @State private var failed = false
    @State private var zoom: CGFloat = 1
    @State private var zoomAtGestureStart: CGFloat = 1

    private let maxZoom: CGFloat = 6

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.black.opacity(0.85))
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { store.closeImageViewer() }

            content

            controls
        }
        .background(keyboardShortcuts)
        .task(id: viewer.current) {
            image = nil
            failed = false
            zoom = 1
            zoomAtGestureStart = 1
            image = await store.image(for: viewer.current)
            failed = image == nil
        }
        .accessibilityAddTraits(.isModal)
    }

    // MARK: Photo

    @ViewBuilder
    private var content: some View {
        if let image {
            GeometryReader { proxy in
                let fitted = Self.fittedSize(for: image.size, in: CGSize(width: proxy.size.width - 80, height: proxy.size.height - 120))
                ScrollView([.horizontal, .vertical], showsIndicators: zoom > 1) {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: fitted.width * zoom, height: fitted.height * zoom)
                        .shadow(color: .black.opacity(0.4), radius: 24, y: 8)
                        .onTapGesture(count: 2) { toggleZoom() }
                        .onTapGesture(count: 1) {} // clicks on the photo itself don't close
                        // Center while it fits; scroll to pan once it's larger than the window.
                        .frame(minWidth: proxy.size.width, minHeight: proxy.size.height)
                        .contentShape(Rectangle())
                        .onTapGesture { store.closeImageViewer() } // click outside the photo
                }
                .scrollDisabled(zoom <= 1)
                .gesture(
                    MagnifyGesture()
                        .onChanged { value in
                            zoom = min(max(zoomAtGestureStart * value.magnification, 1), maxZoom)
                        }
                        .onEnded { _ in zoomAtGestureStart = zoom }
                )
            }
            .transition(.scale(scale: 0.92).combined(with: .opacity))
        } else if failed {
            VStack(spacing: 8) {
                Image(systemName: "photo").font(.system(size: 40))
                Text("Couldn’t load this photo").font(.callout)
            }
            .foregroundStyle(.white.opacity(0.7))
        } else {
            ProgressView().controlSize(.large).tint(.white)
        }
    }

    // MARK: Controls

    private var controls: some View {
        VStack {
            HStack(spacing: 8) {
                if viewer.sources.count > 1 {
                    Text("\(viewer.index + 1) of \(viewer.sources.count)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .glassSurface(in: Capsule())
                }
                Spacer()
                viewerButton("Open in Preview", systemImage: "arrow.up.forward.app") {
                    Task { await store.openImage(viewer.current) }
                }
                viewerButton("Copy", systemImage: "doc.on.doc") {
                    Task { await store.copyImage(viewer.current) }
                }
                viewerButton("Save…", systemImage: "square.and.arrow.down") {
                    Task { await store.saveImage(viewer.current) }
                }
                viewerButton("Close (Esc)", systemImage: "xmark") { store.closeImageViewer() }
            }
            .padding(16)

            Spacer()

            if viewer.sources.count > 1 {
                HStack {
                    navigationButton(systemImage: "chevron.left", enabled: viewer.hasPrevious) { store.stepImage(-1) }
                    Spacer()
                    navigationButton(systemImage: "chevron.right", enabled: viewer.hasNext) { store.stepImage(1) }
                }
                .padding(.horizontal, 16)
                Spacer()
            }
        }
    }

    private func viewerButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .contentShape(Circle())
                .glassSurface(in: Circle(), interactive: true)
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }

    private func navigationButton(systemImage: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .contentShape(Circle())
                .glassSurface(in: Circle(), interactive: true)
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0)
        .disabled(!enabled)
    }

    /// Invisible buttons that own the viewer's keyboard shortcuts.
    private var keyboardShortcuts: some View {
        ZStack {
            Button("Close") { store.closeImageViewer() }
                .keyboardShortcut(.cancelAction)
            Button("Previous") { store.stepImage(-1) }
                .keyboardShortcut(.leftArrow, modifiers: [])
            Button("Next") { store.stepImage(1) }
                .keyboardShortcut(.rightArrow, modifiers: [])
            Button("Zoom In") { setZoom(zoom * 1.5) }
                .keyboardShortcut("=", modifiers: .command)
            Button("Zoom Out") { setZoom(zoom / 1.5) }
                .keyboardShortcut("-", modifiers: .command)
            Button("Actual Size") { setZoom(1) }
                .keyboardShortcut("0", modifiers: .command)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    // MARK: Zoom

    private func toggleZoom() {
        setZoom(zoom > 1 ? 1 : 2.5)
    }

    private func setZoom(_ value: CGFloat) {
        withAnimation(.spring(duration: 0.3)) {
            zoom = min(max(value, 1), maxZoom)
        }
        zoomAtGestureStart = zoom
    }

    /// Largest size with the image's aspect ratio that fits `bounds`, never upscaling past 2×.
    static func fittedSize(for size: CGSize, in bounds: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let scale = min(bounds.width / size.width, bounds.height / size.height, 2)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }
}
