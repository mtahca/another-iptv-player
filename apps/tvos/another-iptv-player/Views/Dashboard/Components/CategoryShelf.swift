import SwiftUI

struct CategoryShelf<Item: Identifiable, Card: View>: View {
    let title: String
    let items: [Item]
    let cardWidth: CGFloat
    let cardSpacing: CGFloat
    let emptyMessage: String
    let isLoading: Bool
    var onTitleTap: (() -> Void)? = nil
    @ViewBuilder let card: (Item) -> Card

    @FocusState private var isTitleFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            titleRow
                .padding(.horizontal, 60)

            if items.isEmpty {
                if isLoading {
                    placeholderRow
                } else {
                    Text(emptyMessage)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 60)
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: cardSpacing) {
                        ForEach(items) { item in
                            card(item)
                                .frame(width: cardWidth)
                        }
                    }
                    .padding(.horizontal, 60)
                    .padding(.vertical, 14)
                }
            }
        }
        .padding(.vertical, 8)
        .focusSection()
    }

    @ViewBuilder
    private var titleRow: some View {
        if let onTitleTap {
            HStack {
                Button(action: onTitleTap) {
                    HStack(spacing: 10) {
                        Text(title)
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(isTitleFocused ? .black : .white)
                            .lineLimit(1)

                        Text("\(items.count)")
                            .font(.system(size: 16, weight: .medium).monospacedDigit())
                            .foregroundStyle(isTitleFocused ? .black.opacity(0.6) : .white.opacity(0.45))

                        if isTitleFocused {
                            Text(L("category.see_all"))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.black.opacity(0.75))
                                .padding(.leading, 4)
                        }

                        Image(systemName: "chevron.right")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(isTitleFocused ? .black.opacity(0.75) : .white.opacity(0.45))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(
                        Capsule()
                            .fill(isTitleFocused ? Color.white : Color.white.opacity(0.06))
                    )
                }
                .buttonStyle(AppleTVFlatButtonStyle())
                .scaleEffect(isTitleFocused ? 1.03 : 1.0)
                .animation(.easeOut(duration: 0.13), value: isTitleFocused)
                .focused($isTitleFocused)

                Spacer()
            }
        } else {
            HStack(spacing: 10) {
                Text(title)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
                Text("\(items.count)")
                    .font(.system(size: 16, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.45))
                Spacer()
            }
        }
    }

    private var placeholderRow: some View {
        HStack(spacing: cardSpacing) {
            ForEach(0..<6, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.gray.opacity(0.1))
                    .frame(width: cardWidth, height: cardWidth * 1.5)
            }
        }
        .padding(.horizontal, 60)
    }
}
