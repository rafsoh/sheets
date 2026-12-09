import SwiftUI

struct AvatarView: View {
    let id: String
    let name: String
    var size: CGFloat = 26
    var isLive = false

    var body: some View {
        let color = PeoplePalette.color(for: id)
        Text(PeoplePalette.initial(name))
            .font(.allo(size * 0.46, .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color, in: .circle)
            .padding(isLive ? 2.5 : 0)
            .overlay {
                if isLive { Circle().strokeBorder(color, lineWidth: 2) }
            }
    }
}

struct AvatarStack: View {
    let people: [Participant]
    var size: CGFloat = 22
    var live: Set<String> = []
    var ring: Color = .canvas

    var body: some View {
        HStack(spacing: -size * 0.3) {
            ForEach(people.prefix(3)) { person in
                AvatarView(id: person.id, name: person.name, size: size, isLive: live.contains(person.id))
                    .background(ring, in: .circle.inset(by: -1.5))
            }
        }
    }
}
