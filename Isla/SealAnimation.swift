import SwiftUI

/// Foca animada. Una actividad en vivo no puede ejecutar animaciones propias, pero si muestra relojes que
/// iOS mueve solo. Cada fotograma va tapado por dos relojes desfasados, escritos con una fuente cuyas cifras
/// son bloques: solo coinciden a la vez durante su doceava parte del bucle de 2 segundos.
struct SealAnimation: View {
    static let frames = 12, fps = 6.0
    let action: String
    var large = false
    let start: Date
    var image: (String) -> Image = { Image($0) }

    private var width: CGFloat { large ? 120 : 44 }

    var body: some View {
        ZStack {
            ForEach(0..<Self.frames, id: \.self) { i in
                image("\(action)_\(large ? "l" : "s")_\(i)").resizable().scaledToFit()
                    .mask { blink(Double(i) / Self.fps).mask { blink(Double(i + 1) / Self.fps - 1) } }
            }
        }
        .frame(width: width, height: width / 1.2)
        .accessibilityLabel("Foca")
    }

    private func blink(_ phase: Double) -> some View {
        let t = start.addingTimeInterval(phase - 60)
        return Text(timerInterval: t...t.addingTimeInterval(4 * 3600), countsDown: false)
            .font(.custom("Parpadeo", fixedSize: width * 1.6))
            .lineLimit(1).multilineTextAlignment(.center)
            .frame(width: width * 1.6, height: width * 1.6)
            .frame(width: width, height: width / 1.2).clipped()
    }
}
