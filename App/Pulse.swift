import UIKit

/// What is on the screen while a page is on its way: the play sign is drawn with a line, fills with colour and sends out a wave.
final class Pulse: UIView {
    private let sign = UIView()
    private let line = CAShapeLayer(), fill = CAGradientLayer(), shape = CAShapeLayer(), wave = CAShapeLayer()
    private static let lap = 1.9 // seconds of one round

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = UIColor(red: 0.043, green: 0.043, blue: 0.063, alpha: 1)
        let side: CGFloat = 84, mid = CGPoint(x: side / 2, y: side / 2)

        let play = CGMutablePath()
        let a = CGPoint(x: mid.x - 19, y: mid.y - 29), b = CGPoint(x: mid.x - 19, y: mid.y + 29), c = CGPoint(x: mid.x + 31, y: mid.y)
        play.move(to: CGPoint(x: a.x, y: mid.y))
        play.addArc(tangent1End: b, tangent2End: c, radius: 6)
        play.addArc(tangent1End: c, tangent2End: a, radius: 6)
        play.addArc(tangent1End: a, tangent2End: b, radius: 6)
        play.closeSubpath()

        let box = CGRect(x: 0, y: 0, width: side, height: side)
        wave.frame = box
        wave.path = CGPath(ellipseIn: box.insetBy(dx: 2, dy: 2), transform: nil)
        wave.fillColor = nil
        wave.strokeColor = UIColor(red: 0.62, green: 0.49, blue: 1, alpha: 1).cgColor
        wave.lineWidth = 2
        wave.opacity = 0
        shape.path = play
        fill.frame = box
        fill.colors = [UIColor(red: 0.55, green: 0.41, blue: 1, alpha: 1).cgColor, UIColor(red: 0.26, green: 0.13, blue: 0.61, alpha: 1).cgColor]
        fill.startPoint = CGPoint(x: 0.1, y: 0.1); fill.endPoint = CGPoint(x: 0.9, y: 0.9)
        fill.mask = shape
        line.frame = box
        line.path = play
        line.fillColor = nil
        line.strokeColor = UIColor(red: 0.79, green: 0.72, blue: 1, alpha: 1).cgColor
        line.lineWidth = 3; line.lineCap = .round; line.lineJoin = .round

        let ring = UIView()
        ring.layer.addSublayer(wave)
        sign.layer.addSublayer(fill)
        sign.layer.addSublayer(line)
        let name = UILabel()
        name.text = "NextView"
        name.textColor = UIColor(white: 1, alpha: 0.92)
        name.font = .systemFont(ofSize: 19, weight: .bold)
        for v in [ring, sign, name] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        var l = [name.centerXAnchor.constraint(equalTo: centerXAnchor), name.topAnchor.constraint(equalTo: sign.bottomAnchor, constant: 26)]
        for v in [ring, sign] {
            l += [v.centerXAnchor.constraint(equalTo: centerXAnchor), v.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -20),
                  v.widthAnchor.constraint(equalToConstant: side), v.heightAnchor.constraint(equalToConstant: side)]
        }
        NSLayoutConstraint.activate(l)
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    private func run(_ on: CALayer, _ key: String, _ values: [Double], _ times: [Double]) {
        let k = CAKeyframeAnimation(keyPath: key)
        k.values = values
        k.keyTimes = times.map { NSNumber(value: $0) }
        k.duration = Self.lap
        k.repeatCount = .infinity
        k.isRemovedOnCompletion = false // goes on after a short look at another app
        k.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: times.count - 1)
        on.add(k, forKey: key)
    }

    func start() {
        stop()
        run(line, "strokeEnd", [0, 1, 1], [0, 0.44, 1])
        run(fill, "opacity", [0, 0, 1, 1], [0, 0.36, 0.52, 1])
        run(sign.layer, "transform.scale", [1, 1, 1.13, 1, 1], [0, 0.42, 0.52, 0.66, 1])
        run(sign.layer, "opacity", [1, 1, 0], [0, 0.88, 1])
        run(wave, "transform.scale", [0.7, 0.7, 1.5, 1.5], [0, 0.46, 0.92, 1])
        run(wave, "opacity", [0, 0, 0.9, 0, 0], [0, 0.45, 0.5, 0.92, 1])
    }

    func stop() {
        for l in [line, fill, wave, sign.layer] { l.removeAllAnimations() }
    }
}
