import SwiftUI

struct OnboardingView: View {
    let done: () -> Void
    @State private var page = 0

    private let pages: [(icon: String, title: String, text: String)] = [
        ("square.3.layers.3d.down.right", "Decomponha ilustrações",
         "Importe um personagem de mangá, anime ou manhwa. A IA entende a anatomia e separa rosto, olhos, cabelo, roupas e objetos em camadas transparentes."),
        ("wand.and.stars", "Reconstrua o que estava escondido",
         "Ao extrair um olho, a pele por baixo é redesenhada respeitando cores, sombreado e lineart. Sem buracos, sem detalhes duplicados."),
        ("figure.run", "Pronto para animar",
         "Cada camada mantém a posição original no canvas e a ordem correta. Exporte PSD em camadas, PNGs, ZIP, manifesto JSON e sprite sheet."),
    ]

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                ForEach(pages.indices, id: \.self) { i in
                    VStack(spacing: 28) {
                        Spacer()
                        ZStack {
                            ForEach(0..<3) { k in
                                RoundedRectangle(cornerRadius: 28, style: .continuous)
                                    .fill([ML.Palette.signal, ML.Palette.accent, ML.Palette.raised][k].opacity(k == 2 ? 1 : 0.55))
                                    .frame(width: 150, height: 150)
                                    .offset(x: CGFloat(k - 1) * -22 * (page == i ? 1 : 0.3), y: CGFloat(k - 1) * 22 * (page == i ? 1 : 0.3))
                                    .animation(ML.spring.delay(Double(k) * 0.05), value: page)
                            }
                            Image(systemName: pages[i].icon)
                                .font(.system(size: 56, weight: .light))
                                .foregroundStyle(ML.signalGradient)
                                .symbolEffect(.bounce, value: page == i)
                        }
                        .frame(height: 220)
                        Text(pages[i].title).font(ML.Typo.display).multilineTextAlignment(.center)
                        Text(pages[i].text).font(ML.Typo.body).foregroundStyle(ML.Palette.textDim)
                            .multilineTextAlignment(.center).padding(.horizontal, 28)
                        Spacer()
                    }
                    .tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            HStack(spacing: 8) {
                ForEach(pages.indices, id: \.self) { i in
                    Capsule().fill(i == page ? ML.Palette.accent : ML.Palette.strokeStrong)
                        .frame(width: i == page ? 26 : 8, height: 8)
                        .animation(ML.spring, value: page)
                }
            }
            .padding(.bottom, 24)

            PrimaryButton(title: page == pages.count - 1 ? "Começar" : "Continuar", icon: page == pages.count - 1 ? "arrow.right.circle.fill" : "chevron.right") {
                if page < pages.count - 1 { withAnimation(ML.spring) { page += 1 } } else { Haptics.success(); done() }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 32)
        }
        .mlScreen()
    }
}
