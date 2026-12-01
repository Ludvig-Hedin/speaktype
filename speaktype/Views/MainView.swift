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
            
            // Content area - white/light background
            ZStack {
                Color.bgContent
                    .ignoresSafeArea()

                // Subtle cross-fade between sections (System Settings-style), not a hard cut.
                contentView
                    .id(selection)
                    .transition(.opacity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.22), value: selection)
        }
        .background(Color.bgSidebar)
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
