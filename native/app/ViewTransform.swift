import CoreGraphics
import Foundation

public struct CanvasMatrix: Equatable {
    public var a: Float, b: Float, c: Float, d: Float, tx: Float, ty: Float

    public init(a: Float = 1, b: Float = 0, c: Float = 0, d: Float = 1, tx: Float = 0, ty: Float = 0) {
        self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty
    }

    public static let identity = CanvasMatrix()

    public static func * (lhs: CanvasMatrix, rhs: CanvasMatrix) -> CanvasMatrix {
        CanvasMatrix(
            a: lhs.a * rhs.a + lhs.c * rhs.b,
            b: lhs.b * rhs.a + lhs.d * rhs.b,
            c: lhs.a * rhs.c + lhs.c * rhs.d,
            d: lhs.b * rhs.c + lhs.d * rhs.d,
            tx: lhs.a * rhs.tx + lhs.c * rhs.ty + lhs.tx,
            ty: lhs.b * rhs.tx + lhs.d * rhs.ty + lhs.ty
        )
    }

    public static func scale(_ value: Float) -> CanvasMatrix { CanvasMatrix(a: value, d: value) }
    public static func scale(_ value: CGPoint) -> CanvasMatrix {
        CanvasMatrix(a: Float(value.x), d: Float(value.y))
    }
    public static func translate(_ value: CGPoint) -> CanvasMatrix {
        CanvasMatrix(tx: Float(value.x), ty: Float(value.y))
    }

    public func applying(_ point: CGPoint) -> CGPoint {
        CGPoint(x: CGFloat(a * Float(point.x) + c * Float(point.y) + tx),
                y: CGFloat(b * Float(point.x) + d * Float(point.y) + ty))
    }

    public var inverted: CanvasMatrix {
        let det = a * d - b * c
        guard det != 0 else { return .identity }
        let inv = 1 / det
        return CanvasMatrix(a: d * inv, b: -b * inv, c: -c * inv, d: a * inv,
                            tx: (c * ty - d * tx) * inv, ty: (b * tx - a * ty) * inv)
    }
}

public struct ViewImageGeometry: Equatable {
    public var size: CGSize
    public var dataWindow: CGRect
    public var displayWindow: CGRect

    public init(size: CGSize, dataWindow: CGRect = .zero, displayWindow: CGRect = .zero) {
        self.size = size
        self.dataWindow = dataWindow == .zero ? CGRect(origin: .zero, size: size) : dataWindow
        self.displayWindow = displayWindow == .zero ? self.dataWindow : displayWindow
    }
}

public struct ViewTransform {
    public private(set) var canvasSize: CGSize
    public private(set) var pixelRatio: Float
    public private(set) var matrix: CanvasMatrix = .identity

    public init(canvasSize: CGSize = .zero, pixelRatio: Float = 1) {
        self.canvasSize = canvasSize
        self.pixelRatio = max(pixelRatio, 0.0001)
    }

    public mutating func setCanvasSize(_ size: CGSize, pixelRatio: Float = 1) {
        canvasSize = size
        let old = self.pixelRatio
        self.pixelRatio = max(pixelRatio, 0.0001)
        // On a display of another density the picture changes its size in points: the way it was moved has to change with it.
        matrix.tx *= old / self.pixelRatio
        matrix.ty *= old / self.pixelRatio
    }

    public mutating func translate(dx: Float, dy: Float) {
        matrix = CanvasMatrix.translate(CGPoint(x: CGFloat(dx), y: CGFloat(dy))) * matrix
    }

    public mutating func translate(_ amount: CGPoint) {
        translate(dx: Float(amount.x), dy: Float(amount.y))
    }

    public mutating func scale(_ amount: Float, around origin: CGPoint) {
        let baseScale = sqrt(sqrt(sqrt(2.0)))
        let wanted = Double(matrix.a) * pow(baseScale, Double(amount)), smallest = 1.0 / 1024, largest = 4096.0 // far beyond what is useful, inside what Float can invert
        let factor = Float(min(max(wanted, min(smallest, Double(matrix.a))), max(largest, Double(matrix.a))) / Double(matrix.a))
        let offset = CGPoint(x: -origin.x + canvasSize.width / 2, y: -origin.y + canvasSize.height / 2)
        let around = CanvasMatrix.translate(CGPoint(x: -offset.x, y: -offset.y)) *
            CanvasMatrix.scale(factor) * CanvasMatrix.translate(offset)
        matrix = around * matrix
    }

    public mutating func resetTransform() { matrix = .identity }

    public mutating func fitImageToScreen(_ image: ViewImageGeometry) {
        let width = image.displayWindow.width / CGFloat(pixelRatio)
        let height = image.displayWindow.height / CGFloat(pixelRatio)
        guard width > 0, height > 0 else { matrix = .identity; return }
        matrix = CanvasMatrix.scale(Float(min(canvasSize.width / width, canvasSize.height / height)))
    }

    public func pixelOffset(_ size: CGSize) -> CGPoint {
        _ = size
        return CGPoint(x: -0.1111111, y: -0.1111111)
    }

    private func centerDisplayOffset(_ image: ViewImageGeometry, relativeTo current: CGRect?) -> CGPoint {
        let target = current ?? image.displayWindow
        let dataMid = CGPoint(x: image.dataWindow.midX, y: image.dataWindow.midY)
        return CGPoint(x: dataMid.x - target.midX, y: dataMid.y - target.midY)
    }

    public func textureToNanogui(_ image: ViewImageGeometry, currentDisplayWindow: CGRect? = nil) -> CanvasMatrix {
        let size = CGPoint(x: image.size.width, y: image.size.height)
        let shift = centerDisplayOffset(image, relativeTo: currentDisplayWindow)
        let local = CGPoint(x: -size.x / 2 + shift.x + pixelOffset(image.size).x,
                            y: -size.y / 2 + shift.y + pixelOffset(image.size).y)
        return CanvasMatrix.translate(CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)) *
            matrix * CanvasMatrix.scale(CGPoint(x: 1 / CGFloat(pixelRatio), y: 1 / CGFloat(pixelRatio))) *
            CanvasMatrix.translate(local)
    }

    public func displayWindowToNanogui(_ image: ViewImageGeometry, currentDisplayWindow: CGRect? = nil) -> CanvasMatrix {
        textureToNanogui(image, currentDisplayWindow: currentDisplayWindow) *
            CanvasMatrix.translate(CGPoint(x: -image.dataWindow.minX, y: -image.dataWindow.minY))
    }

    public func transform(_ image: ViewImageGeometry?, currentDisplayWindow: CGRect? = nil) -> CanvasMatrix {
        guard let image else { return .identity }
        let shift = centerDisplayOffset(image, relativeTo: currentDisplayWindow)
        let local = CGPoint(x: shift.x + pixelOffset(image.size).x, y: shift.y + pixelOffset(image.size).y) // the last step below centres the image
        let sx = canvasSize.width == 0 ? 0 : 2 / canvasSize.width
        let sy = canvasSize.height == 0 ? 0 : -2 / canvasSize.height
        return CanvasMatrix.scale(CGPoint(x: sx, y: sy)) * matrix *
            CanvasMatrix.scale(CGPoint(x: 1 / CGFloat(pixelRatio), y: 1 / CGFloat(pixelRatio))) *
            CanvasMatrix.translate(local) *
            CanvasMatrix.scale(CGPoint(x: image.size.width, y: image.size.height)) *
            CanvasMatrix.translate(CGPoint(x: -0.5, y: -0.5))
    }

    public func getImageCoords(_ image: ViewImageGeometry, at point: CGPoint, currentDisplayWindow: CGRect? = nil) -> CGPoint {
        let p = textureToNanogui(image, currentDisplayWindow: currentDisplayWindow).inverted.applying(point)
        return CGPoint(x: floor(p.x), y: floor(p.y))
    }

    public func getDisplayWindowCoords(_ image: ViewImageGeometry, at point: CGPoint, currentDisplayWindow: CGRect? = nil) -> CGPoint {
        let p = getImageCoords(image, at: point, currentDisplayWindow: currentDisplayWindow)
        return CGPoint(x: p.x + image.dataWindow.minX - image.displayWindow.minX,
                       y: p.y + image.dataWindow.minY - image.displayWindow.minY)
    }
}
