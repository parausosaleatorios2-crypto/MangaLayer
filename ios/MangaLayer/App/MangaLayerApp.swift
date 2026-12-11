import SwiftUI

@main
struct MangaLayerApp: App {
    @State private var app = AppState()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .preferredColorScheme(.dark)
                .tint(ML.Palette.accent)
        }
    }
}

enum Tab: Hashable { case home, projects, settings }

struct RootView: View {
    @Environment(AppState.self) private var app
    @State private var tab: Tab = .home

    var body: some View {
        @Bindable var app = app
        Group {
            if !app.onboarded {
                OnboardingView { withAnimation(ML.spring) { app.onboarded = true } }
                    .transition(.opacity.combined(with: .scale(scale: 1.04)))
            } else {
                TabView(selection: $tab) {
                    NavigationStack { HomeView(tab: $tab) }
                        .tabItem { Label("Início", systemImage: "sparkles.rectangle.stack") }
                        .tag(Tab.home)
                    NavigationStack { ProjectsView() }
                        .tabItem { Label("Projetos", systemImage: "square.stack.3d.up") }
                        .tag(Tab.projects)
                    NavigationStack { SettingsView() }
                        .tabItem { Label("Ajustes", systemImage: "slider.horizontal.3") }
                        .tag(Tab.settings)
                }
                .toolbarBackground(ML.Palette.graphite, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)
                .transition(.opacity)
            }
        }
        .toast($app.toast)
        .fullScreenCover(item: $app.openProject) { rec in
            EditorContainer(record: rec)
                .environment(app)
        }
    }
}
