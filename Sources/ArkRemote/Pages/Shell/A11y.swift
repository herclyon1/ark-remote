import SwiftUI

/// A warning line: ⚠ and the text. The text says it all, so the triangle is hidden from screen readers (HIG VoiceOver:
/// "Exclude purely decorative images from VoiceOver."). `Label(_:systemImage:)` would not do: on Android skip-ui draws
/// the symbol as a Material Icon whose content description is the symbol name (skip-ui 1.61.0 Image.swift:495), and
/// a screen reader got that English name.
func warningLabel(_ text: String) -> some View {
    Label {
        Text(verbatim: text)
    } icon: {
        // orange on the triangle only: orange words are 2.2:1 on a light row (HIG Accessibility: text 4.5:1)
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.orange).accessibilityHidden(true)
    }
}

/// 「再发一次」 under a sent change, tappable over a control's height, not the ~18 pt of its words (HIG Accessibility:
/// 44x44 pt). One view for the 状态 switches and the game pages' rows: 0.5.11 sized the 状态 one only, and the 方舟 /
/// 终末地 / 鸣潮 rows kept the word-sized target.
struct ResendButton: View {
    let action: () -> Void
    @ScaledMetric(relativeTo: .body) var minTap: CGFloat = 44

    var body: some View {
        Button(action: action) {
            Text("再发一次").font(.footnote)
                .frame(minHeight: minTap)
                #if !os(Android)
                .contentShape(Rectangle())   // a Compose clickable is whole already
                #endif
        }
        .buttonStyle(.borderless)
    }
}

/// A picture from the asset catalog that the text beside it already names: hidden from screen readers (HIG VoiceOver,
/// as above). iOS: `Image(decorative:bundle:)` ("SwiftUI ignores this image for accessibility purposes."). skip-fuse-ui
/// marks that initializer unavailable (SkipSwiftUI Image.swift:154), and skip-ui draws a named image on Android with no
/// content description at all (skip-ui Image.swift:433-441), so the plain initializer is the same thing there.
func decorativeImage(_ name: String) -> Image {
    #if os(Android)
    Image(name, bundle: assetBundle)
    #else
    Image(decorative: name, bundle: assetBundle)
    #endif
}
