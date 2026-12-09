import SwiftUI

struct ContentView: View {
    @State private var session = MobileSession()
    /// Cold launch only. The splash is removed for the rest of this scene's
    /// lifetime, so returning from the background does not replay it.
    @State private var showsSplash = !MobileLaunchExperience.skipsSplash

    var body: some View {
        ZStack {
            MobileRootView(session: session)
            if showsSplash {
                MobileSplashView()
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .preferredColorScheme(.dark)
        .mobileSceneLifecycle(session: session)
        .task {
            guard showsSplash else { return }
            // Hold the launch image for the requested two seconds, then let
            // the library come through on a short cross-fade.
            try? await Task.sleep(for: .seconds(2))
            withAnimation(.easeInOut(duration: 0.32)) { showsSplash = false }
        }
    }
}

@MainActor
private struct MobileSceneLifecycleModifier: ViewModifier {
    let session: MobileSession
    @Environment(\.scenePhase) private var scenePhase
    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                session.handleMemoryWarning()
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
                session.timeZoneChanged()
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active: session.scenePhaseChanged(.active)
                case .inactive: session.scenePhaseChanged(.inactive)
                case .background: session.scenePhaseChanged(.background)
                @unknown default: break
                }
            }
    }
}

extension View {
    func mobileSceneLifecycle(session: MobileSession) -> some View {
        modifier(MobileSceneLifecycleModifier(session: session))
    }
}
