import Foundation

/// Horizon-level geometry for the live camera guide. The roll is measured in
/// the window's coordinate space, so the guide line stays aligned with the
/// real horizon even when the camera chrome follows gravity inside a locked
/// portrait window.
enum MobileCameraLevelGuide {
    /// Within this many degrees the horizon counts as level.
    static let levelToleranceDegrees = 0.6
    /// A screen held close to flat cannot show a meaningful horizon; this is
    /// the same near-flat bound the camera's gravity layout policy uses.
    static let maximumScreenTiltZ = 0.86

    /// Converts a device-motion gravity sample into the horizon roll of the
    /// window. `windowRotationDegrees` is the clockwise rotation applied to the
    /// window's content relative to the physical device: 0 for a portrait
    /// window, +90 when the window content is rotated clockwise, and so on.
    ///
    /// A positive result means the horizon appears rotated clockwise. Draw the
    /// guide line with `-rollDegrees` to keep it parallel to the horizon.
    static func rollDegrees(gravityX: Double, gravityY: Double, gravityZ: Double,
                            windowRotationDegrees: Double) -> Double? {
        guard gravityX.isFinite, gravityY.isFinite, gravityZ.isFinite,
              windowRotationDegrees.isFinite else { return nil }
        let horizontal = hypot(gravityX, gravityY)
        guard horizontal >= 0.5, abs(gravityZ) <= maximumScreenTiltZ else { return nil }
        // Device-motion gravity uses y-up; view coordinates use y-down.
        let deviceX = gravityX
        let deviceY = -gravityY
        let radians = windowRotationDegrees * .pi / 180
        let x = deviceX * cos(radians) + deviceY * sin(radians)
        let y = -deviceX * sin(radians) + deviceY * cos(radians)
        guard hypot(x, y) >= 0.5 else { return nil }
        return atan2(x, y) * 180 / .pi
    }

    /// The horizon line has no direction: both 0 and 180 degrees are level.
    /// Testing the perpendicular component avoids wrapping the animated angle.
    static func isLevel(_ rollDegrees: Double) -> Bool {
        guard rollDegrees.isFinite else { return false }
        let radians = rollDegrees * .pi / 180
        return abs(sin(radians)) <= sin(levelToleranceDegrees * .pi / 180)
    }

    /// Converts the window-coordinate horizon roll into the angle the user
    /// sees relative to the camera chrome. A compact phone keeps a portrait
    /// window while its controls follow gravity, so a level landscape shot
    /// reads about ±90° in window coordinates. Folding the chrome rotation back
    /// in keeps the gold state and the spoken angle meaningful in that pose.
    /// The result is undirected and folded into (-90, 90].
    static func viewingRollDegrees(rollDegrees: Double,
                                   viewingRotationDegrees: Double) -> Double? {
        guard rollDegrees.isFinite, viewingRotationDegrees.isFinite else { return nil }
        var value = (rollDegrees + viewingRotationDegrees).truncatingRemainder(dividingBy: 360)
        if value > 180 { value -= 360 }
        if value <= -180 { value += 360 }
        if value > 90 { value -= 180 }
        else if value <= -90 { value += 180 }
        return value
    }

    /// Shortest-arc exponential smoothing. A plain linear blend would sweep the
    /// long way around when the raw roll crosses ±180°.
    static func smoothedRollDegrees(previous: Double?, sample: Double,
                                    factor: Double = 0.35) -> Double? {
        guard sample.isFinite else { return nil }
        guard let previous, previous.isFinite, factor.isFinite, factor > 0 else { return sample }
        var delta = (sample - previous).truncatingRemainder(dividingBy: 360)
        if delta > 180 { delta -= 360 }
        if delta <= -180 { delta += 360 }
        return previous + delta * min(1, factor)
    }
}
