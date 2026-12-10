import ServerKit
import SwiftUI

struct ItemGrid: View {
    let items: [Item]
    var style: CardStyle = .poster

    var body: some View {
        ScrollView {
            LazyVGrid(columns: gridColumns(style), spacing: 20) {
                ForEach(items) { item in
                    switch style {
                    case .poster: PosterCard(item: item, width: nil)
                    case .wide: WideCard(item: item, width: nil)
                    }
                }
            }
            .padding(.horizontal, Metrics.screenPadding)
            .padding(.vertical, 12)
        }
    }
}
