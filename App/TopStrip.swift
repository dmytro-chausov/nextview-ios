import UIKit

/// The strip over the server's pages: a home button, the logo with the name exactly in the middle, a "more" button.
final class TopStrip: UIView {
    static let height: CGFloat = 46
    let home = UIButton(type: .system)
    let more = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        backgroundColor = UIColor(red: 0.043, green: 0.043, blue: 0.063, alpha: 1)

        let look = UIImage.SymbolConfiguration(pointSize: 19, weight: .medium)
        home.setImage(UIImage(systemName: "house", withConfiguration: look), for: .normal)
        more.setImage(UIImage(systemName: "ellipsis", withConfiguration: look), for: .normal)
        more.accessibilityLabel = "Menu"
        more.showsMenuAsPrimaryAction = true
        for b in [home, more] { b.tintColor = .white }

        let logo = UIImageView(image: UIImage(named: "Logo"))
        logo.contentMode = .scaleAspectFit
        logo.layer.cornerRadius = 8
        logo.layer.cornerCurve = .continuous
        logo.clipsToBounds = true
        let name = UILabel()
        name.text = "NextView"
        name.textColor = .white
        name.font = .systemFont(ofSize: 17, weight: .bold)
        let mid = UIStackView(arrangedSubviews: [logo, name])
        mid.spacing = 9
        mid.alignment = .center
        mid.isUserInteractionEnabled = false

        let line = UIView()
        line.backgroundColor = UIColor(white: 1, alpha: 0.08)
        for v in [home, more, mid, line] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        // From the top edge down: the strip can be folded to nothing without a quarrel of constraints.
        NSLayoutConstraint.activate([
            home.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            more.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            home.topAnchor.constraint(equalTo: topAnchor), more.topAnchor.constraint(equalTo: topAnchor),
            home.widthAnchor.constraint(equalToConstant: 48), more.widthAnchor.constraint(equalToConstant: 48),
            home.heightAnchor.constraint(equalToConstant: Self.height), more.heightAnchor.constraint(equalToConstant: Self.height),
            mid.centerXAnchor.constraint(equalTo: centerXAnchor),
            mid.centerYAnchor.constraint(equalTo: topAnchor, constant: Self.height / 2),
            logo.widthAnchor.constraint(equalToConstant: 26), logo.heightAnchor.constraint(equalToConstant: 26),
            line.leadingAnchor.constraint(equalTo: leadingAnchor), line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.topAnchor.constraint(equalTo: topAnchor, constant: Self.height - 1), line.heightAnchor.constraint(equalToConstant: 1),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }
}
