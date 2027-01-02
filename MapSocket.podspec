Pod::Spec.new do |s|
  s.name             = 'MapSocket'
  s.version          = '0.3.0'
  s.summary          = 'MapSocket iOS SDK: location tracking, geofence events, trips, places and elevation.'
  s.description      = <<-DESC
    Tracks the device's location in the background with battery-aware presets (efficient, responsive, continuous),
    sends it to the MapSocket API and reports geofence, place, region and trip events. Also wraps the context,
    place search, elevation and trip endpoints. Offline queue, retries and stationary detection included.
  DESC
  s.homepage         = 'https://mapsocket.com/docs/api/'
  s.license          = { :type => 'MIT', :file => 'LICENSE' }
  s.author           = { 'MapSocket' => 'hello@mapsocket.com' }
  s.source           = { :git => 'https://github.com/mapsocket/mapsocket-ios.git', :tag => "v#{s.version}" }

  s.ios.deployment_target = '15.0'
  s.swift_versions   = ['5.9']

  # One module named MapSocket. The SwiftPM split (MapSocketCore + MapSocket) is bridged with
  # `#if canImport(MapSocketCore)` in the glue files.
  s.source_files     = 'Sources/MapSocketCore/**/*.swift', 'Sources/MapSocket/**/*.swift'
  s.frameworks       = 'CoreLocation', 'UIKit', 'DeviceCheck', 'Security'
end
