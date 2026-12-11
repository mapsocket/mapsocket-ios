import MapSocket
import SwiftUI
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Initialize at launch: when iOS relaunches the app for a location event, this is what resumes tracking.
        do {
            try MapSocket.initialize(
                publishableKey: "pk_live_example", // your publishable key from the MapSocket dashboard
                options: MapSocketOptions(logLevel: .info)
            )
        } catch {
            print("MapSocket didn't start: \(error)")
        }
        return true
    }
}

@main
struct MapSocketExampleApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
