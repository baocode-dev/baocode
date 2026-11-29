Pod::Spec.new do |s|
  s.name             = 'bao_screen'
  s.version          = '0.1.0'
  s.summary          = 'Native iOS VideoToolbox H.264 hardware decoder and FlutterTexture renderer for BaoCode.'
  s.description      = <<-DESC
End-to-end encrypted real-time remote screen VideoToolbox hardware H.264 decoding
and zero-copy Metal FlutterTexture rendering for iOS.
                       DESC
  s.homepage         = 'https://baocode.dev'
  s.license          = { :type => 'Proprietary' }
  s.author           = { 'BaoCode' => 'dev@baocode.dev' }
  s.source           = { :path => '.' }
  s.source_files     = 'bao_screen/Sources/bao_screen/**/*.swift'

  s.dependency 'Flutter'
  s.platform         = :ios, '15.0'
  s.swift_version    = '5.0'
  s.frameworks       = 'VideoToolbox', 'CoreMedia', 'CoreVideo', 'CoreGraphics', 'AVKit', 'AVFoundation'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
end
