import SwiftUI

/// Full-page vertical grid view shown when a user taps a Movie or Series category title.
/// Lays out every item in the selected category in a multi-column vertically scrolling
/// LazyVGrid so the entire category can be browsed top-to-bottom without horizontal scrolling.
struct CategoryGridView<Item: Identifiable, Card: View>: View {
    let title: String
    let items: [Item]
    let cardWidth: CGFloat
    let emptyIcon: String
    let emptyMessage: String
    var onClose: (() -> Void)? = nil
    @ViewBuilder let card: (Item) -> Card

    private let spacing: CGFloat = 34

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.06, green: 0.07, blue: 0.10),
                    Color(red: 0.03, green: 0.03, blue: 0.05),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 14) {
                    Text(title)
                        .font(.system(size: 32, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    Text("\(items.count)")
                        .font(.system(size: 18, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.6))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.10), in: Capsule())

                    Spacer()
                }
                .padding(.horizontal, 60)
                .padding(.top, 36)

                if items.isEmpty {
                    EmptyStateView(icon: emptyIcon, message: emptyMessage)
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVGrid(
                            columns: [
                                GridItem(.adaptive(minimum: cardWidth, maximum: cardWidth + 24), spacing: spacing, alignment: .top)
                            ],
                            alignment: .leading,
                            spacing: 36
                        ) {
                            ForEach(items) { item in
                                card(item)
                                    .frame(width: cardWidth)
                            }
                        }
                        .padding(.horizontal, 60)
                        .padding(.top, 12)
                        .padding(.bottom, 64)
                    }
                }
            }
        }
        .onExitCommand {
            onClose?()
        }
    }
}
