import SwiftUI

struct HomeView: View {
    @Environment(AppState.self) private var app
    @Binding var tab: Tab
    @State private var showImport = false
    @State private var showStatus = false
    @State private var appear = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                heroCard
                    .opacity(appear ? 1 : 0).offset(y: appear ? 0 : 20)
                modeCard
                    .opacity(appear ? 1 : 0).offset(y: appear ? 0 : 26)
                presets
                recent
            }
            .padding(ML.Metric.pad)
        }
        .mlScreen()
        .navigationBarHidden(true)
        .sheet(isPresented: $showImport) { NewProjectView().environment(app) }
        .sheet(isPresented: $showStatus) { NavigationStack { ModelStatusView() } }
        .onAppear { withAnimation(ML.spring.delay(0.05)) { appear = true } }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("MangaLayer").font(ML.Typo.display)
                Text("Estúdio de decomposição e redesenho com IA").font(ML.Typo.caption).foregroundStyle(ML.Palette.textDim)
            }
            Spacer()
            IconButton(icon: "cpu", tint: ML.Palette.signal) { showStatus = true }
        }
        .padding(.top, 8)
    }

    private var heroCard: some View {
        Button { showImport = true } label: {
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(LinearGradient(colors: [ML.Palette.accent.opacity(0.55), ML.Palette.signal.opacity(0.35), ML.Palette.raised],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(height: 190)
                    .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(.white.opacity(0.15)))
                Image(systemName: "square.3.layers.3d")
                    .font(.system(size: 120, weight: .ultraLight))
                    .foregroundStyle(.white.opacity(0.12))
                    .offset(x: 200, y: -40)
                VStack(alignment: .leading, spacing: 8) {
                    Label("Novo projeto", systemImage: "plus.circle.fill").font(ML.Typo.title)
                    Text("Importe uma ilustração e deixe a IA separar as camadas").font(ML.Typo.body).foregroundStyle(.white.opacity(0.8))
                }
                .padding(20)
            }
            .foregroundStyle(.white)
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        }
        .buttonStyle(PressableStyle(scale: 0.97))
    }

    private var modeCard: some View {
        @Bindable var app = app
        return VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Processamento", subtitle: app.effectiveMode == .server ? "Conectado ao servidor de IA" : "Usando o motor do aparelho")
            HStack(spacing: 10) {
                ForEach(ProcessingMode.allCases) { m in
                    Chip(text: m == .server ? "Servidor GPU" : "No aparelho", icon: m == .server ? "server.rack" : "iphone",
                         selected: app.mode == m) { app.mode = m }
                }
            }
            if app.mode == .server && !APIClient.shared.isConfigured {
                Button { tab = .settings } label: {
                    Label("Configure o servidor em Ajustes para a decomposição completa", systemImage: "exclamationmark.circle")
                        .font(ML.Typo.caption).foregroundStyle(ML.Palette.warning)
                }
            }
        }
        .mlCard()
    }

    private var presets: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Predefinições de decomposição")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    presetTile("face.smiling", "Rosto", "Olhos, íris, boca, rosto limpo")
                    presetTile("comb", "Cabelo", "Franja, mechas, cabelo de trás")
                    presetTile("figure.stand", "Corpo", "Braços, mãos, pescoço, pernas")
                    presetTile("tshirt", "Roupas", "Peças e acessórios")
                    presetTile("wand.and.rays", "Objetos", "Espadas, armas, joias")
                }
            }
        }
    }

    private func presetTile(_ icon: String, _ title: String, _ sub: String) -> some View {
        Button { showImport = true } label: {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: icon).font(.system(size: 24)).foregroundStyle(ML.signalGradient)
                Text(title).font(ML.Typo.headline)
                Text(sub).font(ML.Typo.caption).foregroundStyle(ML.Palette.textDim).lineLimit(2)
            }
            .frame(width: 150, alignment: .leading)
            .mlCard()
        }
        .buttonStyle(PressableStyle())
    }

    private var recent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionHeader(title: "Recentes")
                if !app.store.projects.isEmpty {
                    Button("Ver todos") { tab = .projects }.font(ML.Typo.caption)
                }
            }
            if app.store.projects.isEmpty {
                EmptyState(icon: "photo.on.rectangle.angled", title: "Nenhum projeto ainda",
                           message: "Seus projetos aparecem aqui. A arte original nunca é sobrescrita.")
                    .frame(maxWidth: .infinity)
                PrimaryButton(title: "Abrir projeto de exemplo", icon: "wand.and.stars.inverse", style: .quiet) {
                    if let rec = try? app.createDemoProject() { app.openProject = rec }
                }
            } else {
                ForEach(app.store.projects.prefix(4)) { p in ProjectRow(project: p) }
            }
        }
    }
}

struct ProjectRow: View {
    @Environment(AppState.self) private var app
    let project: ProjectRecord

    var body: some View {
        Button { app.openProject = project } label: {
            HStack(spacing: 14) {
                Group {
                    if let img = app.store.thumbnail(project.id) {
                        Image(uiImage: img).resizable().scaledToFill()
                    } else {
                        ML.Palette.raised
                    }
                }
                .frame(width: 64, height: 64)
                .background(CheckerboardBackground(square: 6))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(project.name).font(ML.Typo.headline).lineLimit(1)
                    Text("\(project.width)×\(project.height) • \(project.layerCount) camadas").font(ML.Typo.caption).foregroundStyle(ML.Palette.textDim)
                    Text(project.updatedAt.formatted(.relative(presentation: .named))).font(ML.Typo.caption).foregroundStyle(ML.Palette.textFaint)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(ML.Palette.textFaint)
            }
            .mlCard(padding: 12)
        }
        .buttonStyle(PressableStyle(scale: 0.98))
    }
}
