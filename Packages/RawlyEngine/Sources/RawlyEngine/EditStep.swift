/// What changed between two recipes, for the visible history.
public enum EditStep: Hashable, Sendable {
    case adjustment(Adjustment)
    /// Identifier of the preset.
    case preset(String)
    case presetStrength(Double)
    case presetRemoved
    case curves, mixer, grading, masks, retouch, crop, lensCorrection
    case portrait, sky, background, cleaning, layers
    case reset
    case several

    public static func between(_ old: Recipe, _ new: Recipe) -> EditStep {
        if new.look?.id != old.look?.id {
            if let look = new.look { return .preset(look.id) }
            if new == old.withoutLook { return .presetRemoved }
        }
        if new.isIdentity, !old.isIdentity { return .reset }
        if let look = new.look, look.id == old.look?.id, look.strength != old.look?.strength { return .presetStrength(look.strength) }
        var steps: [EditStep] = Adjustment.allCases.filter { old[$0] != new[$0] }.map(EditStep.adjustment)
        if old.curves != new.curves { steps.append(.curves) }
        if old.mixer != new.mixer { steps.append(.mixer) }
        if old.grading != new.grading { steps.append(.grading) }
        if old.masks != new.masks { steps.append(.masks) }
        if old.retouch != new.retouch { steps.append(.retouch) }
        if old.portrait != new.portrait { steps.append(.portrait) }
        if old.sky != new.sky { steps.append(.sky) }
        if old.background != new.background { steps.append(.background) }
        if old.cleaning != new.cleaning { steps.append(.cleaning) }
        if old.layers != new.layers || old.layerSubject != new.layerSubject { steps.append(.layers) }
        if old.geometry != new.geometry { steps.append(.crop) }
        if old.raw != new.raw { steps.append(.lensCorrection) }
        return steps.count == 1 ? steps[0] : .several
    }
}
