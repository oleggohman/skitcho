import SkitchoCore
import SwiftUI

/// The pixelate options: a Coarse-to-Fine tile-rows slider plus Apply/Cancel, driven by a
/// `PixelateToolController`.
struct PixelateBar: View {
  /// Tile rows across the region's shorter side (`MosaicPattern.rowsRange`).
  let rows: Int
  let canApply: Bool
  /// Failure of the last Apply, shown under the bar.
  var errorMessage: String? = nil
  let onRows: (Int) -> Void
  let onApply: () -> Void
  let onCancel: () -> Void

  private static let range =
    Double(
      MosaicPattern.rowsRange.lowerBound)...Double(
      MosaicPattern.rowsRange.upperBound)

  var body: some View {
    VStack(alignment: .trailing, spacing: Spacing.xxs) {
      bar
      if let errorMessage {
        Text(errorMessage)
          .font(Typography.caption.font())
          .foregroundStyle(BrandColor.red.color)
      }
    }
  }

  private var bar: some View {
    ApplyCancelBar(canApply: canApply, onApply: onApply, onCancel: onCancel) {
      HStack(spacing: Spacing.xs) {
        caption("Coarse")
        Slider(
          value: Binding(get: { Double(rows) }, set: { onRows(Int($0.rounded())) }),
          in: Self.range
        )
        .frame(width: 140)
        .accessibilityLabel("Mosaic tiles")
        .accessibilityValue("\(rows) rows")
        caption("Fine")
      }
    }
  }

  private func caption(_ title: String) -> some View {
    Text(title)
      .font(Typography.caption.font())
      .foregroundStyle(BrandColor.mediumGray.color)
      .accessibilityHidden(true)
  }
}
