Pod::Spec.new do |s|
  s.name             = 'bao_screen'
  s.version          = '0.1.0'
  s.summary          = 'Native macOS screen capture, VideoToolbox H.264 encode/decode, and input injection for BaoCode.'
  s.description      = <<-DESC
End-to-end encrypted real-time remote screen capture, VideoToolbox hardware H.264
encoding/decoding, FlutterTexture rendering, and CGEvent input injection for macOS.
                       DESC
  s.homepage         = 'https://baocode.dev'
  s.license          = { :type => 'Proprietary' }
  s.author           = { 'BaoCode' => 'dev@baocode.dev' }
  s.source           = { :path => '.' }
  s.source_files     = 'bao_screen/Sources/bao_screen/**/*.swift'

  s.dependency 'FlutterMacOS'
  s.platform         = :osx, '12.0'
  s.swift_version    = '5.0'
  s.frameworks       = 'VideoToolbox', 'CoreMedia', 'CoreVideo', 'ApplicationServices', 'CoreGraphics', 'IOKit', 'WebKit', 'Carbon'
  s.weak_frameworks  = 'ScreenCaptureKit'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
end
