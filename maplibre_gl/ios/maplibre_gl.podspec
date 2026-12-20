#
# To learn more about a Podspec see http://guides.cocoapods.org/syntax/podspec.html
#
Pod::Spec.new do |s|
  s.name             = 'maplibre_gl'
  s.version          = '0.27.0'
  s.summary          = 'MapLibre GL Flutter plugin'
  s.description      = <<-DESC
MapLibre GL Flutter plugin.
                       DESC
  s.homepage         = 'https://maplibre.org'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'MapLibre' => 'info@maplibre.org' }
  s.source           = { :path => '.' }
  s.source_files = 'maplibre_gl/Sources/maplibre_gl/**/*', 'maplibre_gl/Sources/maplibre_gl_objc/**/*'
  s.public_header_files = 'maplibre_gl/Sources/maplibre_gl_objc/include/*.h'
  s.dependency 'Flutter'
  # CocoaPods consumers provide ios/MapLibre.podspec.json in their Podfile.
  # Keep its binary checksum aligned with Package.swift.
  s.dependency 'MapLibre', '7.0.0.of719.1'
  s.swift_version = '5.0'
  s.ios.deployment_target = '15.5'
end

