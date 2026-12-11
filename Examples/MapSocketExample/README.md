# MapSocket example app

A SwiftUI app that sets a user id, asks for location permission, tracks once or in the background, and lists every
event, location and error from `MapSocket.events`.

To run it:

1. In Xcode, create a new iOS App (SwiftUI, iOS 15+) and delete its generated `App` and `ContentView` files.
2. Add the three Swift files from this folder to the target.
3. File → Add Package Dependencies… → Add Local… → pick the root of this repository; add the `MapSocket` library.
4. Merge the keys from `Info.plist` into the target's Info (or Signing & Capabilities → Background Modes →
   Location updates, plus the two usage descriptions).
5. Replace `pk_live_example` in `MapSocketExampleApp.swift` with your publishable key.

In the Simulator, use Features → Location → City Run / Freeway Drive to move the device.
