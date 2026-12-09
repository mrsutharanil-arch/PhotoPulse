import SwiftUI
import UIKit

enum PhotoPulseFont {
    static let regularName = "PlusJakartaSans-Regular"
    static let mediumName = "PlusJakartaSans-Medium"
    static let semiBoldName = "PlusJakartaSans-SemiBold"
    static let boldName = "PlusJakartaSans-Bold"
    static let extraBoldName = "PlusJakartaSans-ExtraBold"
    static let monoName = "JetBrainsMono-Medium"

    static func display(_ size: CGFloat = 28) -> Font {
        .custom(extraBoldName, size: size, relativeTo: .largeTitle)
    }

    static func title(_ size: CGFloat = 20) -> Font {
        .custom(boldName, size: size, relativeTo: .title2)
    }

    static func headline(_ size: CGFloat = 15) -> Font {
        .custom(semiBoldName, size: size, relativeTo: .headline)
    }

    static func body(_ size: CGFloat = 14) -> Font {
        .custom(regularName, size: size, relativeTo: .body)
    }

    static func medium(_ size: CGFloat = 13) -> Font {
        .custom(mediumName, size: size, relativeTo: .subheadline)
    }

    static func caption(_ size: CGFloat = 12, weight: Font.Weight = .medium) -> Font {
        let name: String
        switch weight {
        case .bold: name = boldName
        case .semibold: name = semiBoldName
        case .regular: name = regularName
        default: name = mediumName
        }
        return .custom(name, size: size, relativeTo: .caption)
    }

    static func mono(_ size: CGFloat = 11) -> Font {
        .custom(monoName, size: size, relativeTo: .caption2)
    }

    static let bundledFontPostScriptNames: [String] = [
        regularName,
        mediumName,
        semiBoldName,
        boldName,
        extraBoldName,
        monoName
    ]
}

enum PhotoPulseTheme {
    // Signature Canva Showcase Palette
    static let royalBlue = Color(red: 0.043, green: 0.373, blue: 1.0)      // #0B5FFF
    static let deepNavy = Color(red: 0.059, green: 0.090, blue: 0.165)     // #0F172A
    static let indigoAccent = Color(red: 0.310, green: 0.275, blue: 0.898) // #4F46E5
    static let cinemaBg = Color(red: 0.035, green: 0.051, blue: 0.086)     // #090D16
    static let cinemaCard = Color(red: 0.086, green: 0.118, blue: 0.188)   // #161E30
    static let pageCanvas = Color(.systemGroupedBackground)
    static let cardSurface = Color(.secondarySystemGroupedBackground)
    static let subtleBorder = Color.black.opacity(0.06)
    static let successGreen = Color(red: 0.086, green: 0.639, blue: 0.290) // #16A34A

    @MainActor
    static func applyGlobalTypography() {
        let navAppearance = UINavigationBarAppearance()
        navAppearance.configureWithDefaultBackground()
        if let largeFont = UIFont(name: PhotoPulseFont.extraBoldName, size: 32) {
            navAppearance.largeTitleTextAttributes = [.font: largeFont]
        }
        if let inlineFont = UIFont(name: PhotoPulseFont.boldName, size: 17) {
            navAppearance.titleTextAttributes = [.font: inlineFont]
        }
        UINavigationBar.appearance().standardAppearance = navAppearance
        UINavigationBar.appearance().scrollEdgeAppearance = navAppearance

        if let tabFont = UIFont(name: PhotoPulseFont.semiBoldName, size: 10) {
            UITabBarItem.appearance().setTitleTextAttributes([.font: tabFont], for: .normal)
            UITabBarItem.appearance().setTitleTextAttributes([.font: tabFont], for: .selected)
        }
    }
}

/// Signature blue rounded-square icon badge used across Auto-Groups, Security & Compliance, and Architecture cards.
struct FeatureIconBadge: View {
    let systemImage: String
    var background: Color = PhotoPulseTheme.royalBlue
    var size: CGFloat = 38

    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(background)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: systemImage)
                    .font(.system(size: size * 0.44, weight: .semibold))
                    .foregroundStyle(.white)
            }
    }
}

/// Clean elevated card container matching the Canva presentation slides.
struct ShowcaseCard<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PhotoPulseTheme.cardSurface)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(PhotoPulseTheme.subtleBorder, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.03), radius: 8, x: 0, y: 2)
    }
}

/// Primary pill CTA matching Slide 4 ("Private. Fast. Always in Sync.")
struct PrimaryPillButtonStyle: ButtonStyle {
    var background: Color = PhotoPulseTheme.royalBlue

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(PhotoPulseFont.headline(14))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .padding(.horizontal, 16)
            .background(background.opacity(configuration.isPressed ? 0.85 : 1.0))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
