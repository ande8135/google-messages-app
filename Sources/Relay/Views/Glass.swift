import SwiftUI

// Liquid Glass (macOS 26 Tahoe), with translucent materials on earlier systems.
// The compiler check keeps the project building with Xcode 16 and earlier, whose SDK
// doesn't have these APIs; the availability check covers running on macOS 14 and 15.

extension View {
    /// A floating control's background: Liquid Glass where available.
    /// `interactive` makes the glass respond to the pointer, for buttons.
    @ViewBuilder
    func glassSurface(in shape: some InsettableShape, interactive: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            glassEffect(.regular.interactive(interactive), in: shape)
        } else {
            materialSurface(in: shape)
        }
        #else
        materialSurface(in: shape)
        #endif
    }

    private func materialSurface(in shape: some InsettableShape) -> some View {
        background(.regularMaterial, in: shape)
            .overlay(shape.strokeBorder(Color(nsColor: .separatorColor)).allowsHitTesting(false))
    }

    /// Fades content out under the title bar (macOS 26+; earlier systems have no equivalent).
    @ViewBuilder
    func softTopScrollEdge() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// Before macOS 26, a shade behind the detail's title bar starts a few points left of
    /// the sidebar's edge below it, so it is hidden. On macOS 26 the system's toolbar
    /// background is what fades scrolled content out, so it must stay.
    @ViewBuilder
    func hidingToolbarBackgroundBeforeTahoe() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self
        } else {
            toolbarBackground(.hidden, for: .windowToolbar)
        }
        #else
        toolbarBackground(.hidden, for: .windowToolbar)
        #endif
    }

    /// A toolbar button at the trailing edge. With no title or centered item to push it
    /// there, macOS 26 needs an explicit flexible space.
    @ViewBuilder
    func trailingToolbarButton(
        _ title: String, systemImage: String, help: String, action: @escaping () -> Void
    ) -> some View {
        let item = ToolbarItem(placement: .primaryAction) {
            Button(action: action) {
                Label(title, systemImage: systemImage)
            }
            .help(help)
        }
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            toolbar {
                ToolbarSpacer(.flexible)
                item
            }
        } else {
            toolbar { item }
        }
        #else
        toolbar { item }
        #endif
    }
}

/// Lets neighbouring glass shapes sample the same background (glass can't sample other glass).
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder let content: Content

    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
        #else
        content
        #endif
    }
}
