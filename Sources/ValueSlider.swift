import SwiftUI

// Snap a continuous slider because a stepped macOS slider draws a tick for every value
struct ValueSlider: View {
    @Binding var value: Double
    let bounds: ClosedRange<Double>
    let step: Double

    func snapped(_ proposed: Double) -> Double {
        let stops = ((proposed - bounds.lowerBound) / step).rounded()
        return min(bounds.upperBound, max(bounds.lowerBound, bounds.lowerBound + stops * step))
    }

    var body: some View {
        Slider(value: Binding(get: { value }, set: { value = snapped($0) }), in: bounds)
            .onMoveCommand { direction in
                switch direction {
                case .left, .down: value = snapped(value - step)
                case .right, .up: value = snapped(value + step)
                default: break
                }
            }
            .accessibilityAdjustableAction { direction in
                value = snapped(value + (direction == .increment ? step : -step))
            }
    }
}
