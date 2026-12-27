import CoreGraphics

/// Ritim ışığının ekran kenarı boyunca izlediği yol. Ekranda kamera çentiği varsa yol çentiğin
/// içinden geçmez, altından dolaşır (ışık donanımın arkasında kesik görünmez). Çentiğe özel bir
/// arayüz ya da davranış eklenmez; yalnızca kenar çizgisinin şekli değişir.
public enum GlowOutline {
    /// AppKit reports the protected top band but not the glass radius.
    /// Approximate the Air's upper corners in logical points as scaling changes.
    public static func displayRadius(notch: CGRect?) -> CGFloat {
        guard let notch, notch.height > 2 else { return 0 }
        return notch.height * 0.45
    }

    /// - Parameters:
    ///   - rect: çizginin izleyeceği dikdörtgen (görünümün koordinatlarında, y aşağı doğru artar).
    ///   - notch: çentiğin alanı aynı koordinatlarda (üst kenara yapışık). nil ise düz kenar.
    public static func path(rect: CGRect, cornerRadius: CGFloat, notch: CGRect?) -> CGPath {
        let radius = max(0, min(cornerRadius, rect.width / 2, rect.height / 2))
        if radius == 0 && notch == nil { return CGPath(rect: rect, transform: nil) }
        guard let notch, notch.width > 4, notch.height > 2, notch.minX > rect.minX + radius, notch.maxX < rect.maxX - radius else {
            return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        }
        // Çentiğin alt köşeleri yuvarlak; üst uçlarda kenara yumuşak bir dönüş vardır.
        let depth = max(0, notch.maxY - rect.minY)
        let bottom = min(depth * 0.45, notch.width / 4, 10)
        let flare = min(6, depth * 0.3)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX + radius, y: rect.minY))
        path.addLine(to: CGPoint(x: notch.minX - flare, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: notch.minX, y: rect.minY + flare), control: CGPoint(x: notch.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: notch.minX, y: rect.minY + depth - bottom))
        path.addQuadCurve(to: CGPoint(x: notch.minX + bottom, y: rect.minY + depth), control: CGPoint(x: notch.minX, y: rect.minY + depth))
        path.addLine(to: CGPoint(x: notch.maxX - bottom, y: rect.minY + depth))
        path.addQuadCurve(to: CGPoint(x: notch.maxX, y: rect.minY + depth - bottom), control: CGPoint(x: notch.maxX, y: rect.minY + depth))
        path.addLine(to: CGPoint(x: notch.maxX, y: rect.minY + flare))
        path.addQuadCurve(to: CGPoint(x: notch.maxX + flare, y: rect.minY), control: CGPoint(x: notch.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - radius, y: rect.minY))
        // The built-in display rounds only the upper two corners. A longer
        // tangent than a circular arc eases the transition to the straight edge.
        let inset = radius * 0.36
        path.addCurve(to: CGPoint(x: rect.maxX, y: rect.minY + radius),
                      control1: CGPoint(x: rect.maxX - inset, y: rect.minY),
                      control2: CGPoint(x: rect.maxX, y: rect.minY + inset))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radius))
        path.addCurve(to: CGPoint(x: rect.minX + radius, y: rect.minY),
                      control1: CGPoint(x: rect.minX, y: rect.minY + inset),
                      control2: CGPoint(x: rect.minX + inset, y: rect.minY))
        path.closeSubpath()
        return path
    }
}
