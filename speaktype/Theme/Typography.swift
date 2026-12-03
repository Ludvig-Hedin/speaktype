//
//  Typography.swift
//  speaktype
//
//  E&W design-system type: Inter (bundled) for reading, Geist Mono small capitals for
//  labels and meta. Weights follow the Figma file (450 / 475 / 550). Large headings get
//  tight tracking at the call site via `.appleTitleTracking()`; numbers stay tabular.
//

import SwiftUI

// MARK: - Typography System (Inter + Geist Mono)

enum Typography {
    // Inter at the design system's weights: 450 text, 475 labels, 550 headings.
    // `static var` so the bundled font is registered before the first lookup.

    // MARK: - Display headings

    static var displayLarge: Font { .inter(28, 550) }
    static var displayMedium: Font { .inter(22, 550) }
    static var displaySmall: Font { .inter(19, 550) }

    // MARK: - Headlines

    static var headlineLarge: Font { .inter(17, 550) }
    static var headlineMedium: Font { .inter(15, 550) }
    static var headlineSmall: Font { .inter(14, 550) }

    // MARK: - Titles

    static var titleLarge: Font { .inter(14, 500) }
    static var titleMedium: Font { .inter(13.5, 500) }
    static var titleSmall: Font { .inter(13, 475) }

    // MARK: - Body

    static var bodyLarge: Font { .inter(14, 450) }
    static var bodyMedium: Font { .inter(13.5, 450) }
    static var bodySmall: Font { .inter(13, 450) }

    // MARK: - Labels

    static var labelLarge: Font { .inter(13.5, 475) }
    static var labelMedium: Font { .inter(13, 475) }
    static var labelSmall: Font { .inter(12, 475) }

    // MARK: - Captions

    static var caption: Font { .inter(12, 450) }
    static var captionSmall: Font { .inter(11, 450) }
    static var captionBold: Font { .inter(11, 550) }

    // MARK: - Mono (labels, meta, codes)

    static var mono: Font { .geistMono(12.5) }
    static var monoSmall: Font { .geistMono(10.5) }

    // MARK: - Stat / hero numbers (light and large, tabular figures)

    static var statValueXL: Font { .inter(44, 450).monospacedDigit() }
    static var statValueL: Font { .inter(26, 450).monospacedDigit() }
    static var statValueM: Font { .inter(24, 450).monospacedDigit() }
    /// Legacy alias.
    static var statValue: Font { statValueL }
    static var statLabel: Font { .inter(12.5, 450) }

    static var badge: Font { .geistMono(10) }

    // MARK: - Card typography

    static var cardTitle: Font { .inter(15, 550) }
    static var cardSubtitle: Font { .inter(13.5, 450) }
    static var cardMeta: Font { .geistMono(11) }
    static var cardMetaBold: Font { .inter(12, 475) }
    static var cardDescription: Font { .inter(13, 450) }
    static var buttonLabel: Font { .inter(13, 500) }
    static var buttonLabelSmall: Font { .inter(12, 475) }

    // MARK: - Sidebar

    static var sidebarLogo: Font { .inter(14, 550) }
    static var sidebarItem: Font { .inter(13, 450) }
    static var sidebarItemActive: Font { .inter(13, 500) }
    static var sidebarBadge: Font { .geistMono(10) }
    static var sidebarPromoTitle: Font { .inter(14, 550) }
    static var sidebarPromoSubtitle: Font { .inter(13, 450) }
    static var sidebarPromoButton: Font { .inter(13, 475) }
}

// MARK: - Display tracking

extension View {
    /// Apple tightens tracking on large display text (~-0.015 at 24–30pt). Apply to
    /// screen titles / hero numbers so headings read "sculpted", not spread out.
    func appleTitleTracking() -> some View {
        self.tracking(-0.4)
    }
}
