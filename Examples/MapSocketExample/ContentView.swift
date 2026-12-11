import MapSocket
import SwiftUI

struct ContentView: View {
    @StateObject private var model = ExampleModel()

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("User")) {
                    TextField("User id", text: $model.userId)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    Button("Save user id", action: model.saveUser)
                }
                Section(header: Text("Permission: \(model.permission.rawValue)")) {
                    Button("Request location permission (Always)", action: model.requestPermissions)
                }
                Section(header: Text("Tracking")) {
                    Picker("Preset", selection: $model.preset) {
                        Text("efficient").tag(TrackingOptions.efficientName)
                        Text("responsive").tag(TrackingOptions.responsiveName)
                        Text("continuous").tag(TrackingOptions.continuousName)
                    }
                    Button(model.isTracking ? "Stop tracking" : "Start tracking", action: model.toggleTracking)
                    Button("Track once", action: model.trackOnce)
                    Button("Context, places and elevation for Lisbon", action: model.lookAround)
                }
                Section(header: Text("Log")) {
                    ForEach(Array(model.log.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.system(.footnote, design: .monospaced))
                    }
                }
            }
            .navigationTitle("MapSocket")
        }
    }
}
