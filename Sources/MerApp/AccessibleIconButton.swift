import SwiftUI

/// Icon-only button that always provides a localized accessibility name and tooltip.
struct AccessibleIconButton: View {
    let label: String
    let systemImage: String
    let action: () -> Void

    init(_ label: String, systemImage: String, action: @escaping () -> Void) {
        self.label = label
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Label(label, systemImage: systemImage)
                .labelStyle(.iconOnly)
        }
        .accessibilityLabel(label)
        .help(label)
    }
}
