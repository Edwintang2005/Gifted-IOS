//
//  ItemCard.swift
//  Gifted
//

import SwiftUI
import UIKit

struct ItemCard<Gift: GiftPresentable>: View {
    let item: Gift
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { ItemImage(data: item.imageData, maxPixelSize: 600) }
                .clipped()
                .overlay(alignment: .topTrailing) {
                    if item.isMostWanted {
                        Image(systemName: "star.fill")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(7)
                            .background(Circle().fill(Color.brandAccent))
                            .padding(8)
                            .accessibilityLabel("Most wanted")
                    }
                }
                .overlay {
                    if item.isReceived {
                        ZStack {
                            Color.black.opacity(0.35)
                            Label("Received", systemImage: "checkmark.circle.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                        }
                    }
                }

            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.brandInk)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 6) {
                    // A blank keeps card heights even when there's no price.
                    if item.formattedPrice != nil || item.quantity == 1 {
                        Text(item.formattedPrice ?? " ")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.brandAccent)
                    }
                    if item.quantity > 1 {
                        Text("\u{00D7}\(item.quantity)")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Quantity \(item.quantity)")
                    }
                }
            }
            .padding(12)
        }
        .background(Color.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
        .accessibilityElement(children: .combine)
    }
}

enum GiftGrid {
    /// Two or more columns normally; one wide column at accessibility text sizes.
    static func columns(for size: DynamicTypeSize) -> [GridItem] {
        [GridItem(.adaptive(minimum: size.isAccessibilitySize ? 320 : 160), spacing: 16)]
    }
}

extension Array where Element: GiftPresentable {
    /// Received gifts sink to the bottom; the given order is kept otherwise.
    func receivedLast() -> [Element] {
        filter { !$0.isReceived } + filter(\.isReceived)
    }
}

/// Decodes an item's photo off the main thread at the size it's shown.
struct ItemImage: View {
    let data: Data?
    var maxPixelSize = 1200
    var contentMode: ContentMode = .fill

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                ItemImagePlaceholder()
            }
        }
        .task(id: data) {
            guard let data else {
                image = nil
                return
            }
            let maxPixelSize = maxPixelSize
            image = await Task.detached(priority: .userInitiated) {
                ImageProcessing.thumbnail(from: data, maxPixelSize: maxPixelSize).map { UIImage(cgImage: $0) }
            }.value
        }
        .accessibilityHidden(true)
    }
}
