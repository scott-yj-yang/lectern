import SwiftUI

/// Stands for a voice where a book has its cover.
struct VoiceMark: View {
    var width: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: width * 0.22, style: .continuous)
            .fill(Tint.blue.opacity(0.16))
            .frame(width: width, height: width)
            .overlay { Image(systemName: "person.wave.2").font(.system(size: width * 0.42, weight: .medium)).foregroundStyle(Tint.blue) }
            .accessibilityHidden(true)
    }
}
