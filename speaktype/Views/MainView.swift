import SwiftUI

struct MainView: View {
    @State private var selection: SidebarItem?

    init(initialSelection: SidebarItem = .dashboard) {
        _selection = State(initialValue: initialSelection)
    }
    @ObservedObject private var downloadService = ModelDownloadService.shared
    @AppStorage("hasShownModelPrompt") private var hasShownModelPrompt: Bool = false
    
    private var hasAnyModelDownloaded: Bool {
        downloadService.downloadProgress.values.contains { $0 >= 1.0 }
    }
    
    var body: some View {
        HStack(spacing: 0) {
            // Sidebar - warmer background
            SidebarView(selection: $selection)
                .background(Color.bgSidebar)
            
            // Content sits on one rounded panel inset from the window (E&W app frame).
            ZStack {
                // Subtle cross-fade between sections (System Settings-style), not a hard cut.
                contentView
                    .id(selection)
                    .transition(.opacity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentPanel()
            .padding(.vertical, 8)
            .padding(.trailing, 8)
            .animation(.easeInOut(duration: 0.22), value: selection)
        }
        .background(Color.bgSidebar)
        // The title bar is hidden: run to the top edge so the panel sits 8pt from it.
        .ignoresSafeArea(.container, edges: .top)
        .onAppear {
            #if DEBUG
                // Dev-only: `-uiPreviewTab Settings` opens a section directly (screenshot checks).
                DebugScreenshotScroller.startIfRequested()
                if let tab = UserDefaults.standard.string(forKey: "uiPreviewTab"),
                    let item = SidebarItem(rawValue: tab)
                {
                    selection = item
                    return
                }
            #endif
            // If no model downloaded and haven't shown prompt, go to AI Models
            if !hasAnyModelDownloaded && !hasShownModelPrompt {
                hasShownModelPrompt = true
                selection = .aiModels
            }
        }
    }
    
    @ViewBuilder
    private var contentView: some View {
        switch selection {
        case .dashboard:
            DashboardView(selection: $selection)
        case .meetings:
            MeetingsView()
        case .transcribeAudio:
            TranscribeAudioView()
        case .history:
            HistoryView()
        case .statistics:
            StatisticsView()
        case .aiModels:
            AIModelsView()
        case .settings:
            SettingsView(openAIModels: { selection = .aiModels })
        case .none:
            DashboardView(selection: $selection)
        }
    }
}

/// The rounded content panel: white with a hairline shadow on light, one step up with a
/// faint line on dark.
private struct ContentPanel: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        content
            .background(shape.fill(Color.bgContent))
            .clipShape(shape)
            .overlay(shape.strokeBorder(colorScheme == .dark ? Color.white.opacity(0.06) : Color.clear, lineWidth: 1))
            .xsShadow(colorScheme)
    }
}

private extension View {
    func contentPanel() -> some View { modifier(ContentPanel()) }
}
