#!/usr/bin/env ruby
# Runner.xcodeproj 에 ShareExtension 타깃을 추가한다(여러 번 실행해도 한 번만 추가).
# 사용: ruby platform_overlay/ios/add_share_extension.rb   (client/ 에서, macOS·CocoaPods 의 xcodeproj gem 필요)
require 'xcodeproj'

project_path = File.join('ios', 'Runner.xcodeproj')
project = Xcodeproj::Project.open(project_path)
runner = project.targets.find { |t| t.name == 'Runner' } or abort('Runner 타깃을 찾을 수 없습니다')


existing = project.targets.find { |t| t.name == 'ShareExtension' }
bundle_id = runner.build_configurations.first.build_settings['PRODUCT_BUNDLE_IDENTIFIER']
deployment = '15.5'
pub_version = File.read('pubspec.yaml')[/^version:\s*([0-9.]+)\+?(\d*)/, 0].split(':', 2).last.strip
marketing = ENV['BARO_VERSION'] || pub_version.split('+').first
build_no = ENV['BARO_BUILD'] || (pub_version.split('+')[1] || '1')

if existing
  existing.build_configurations.each do |config|
    config.build_settings['MARKETING_VERSION'] = marketing
    config.build_settings['CURRENT_PROJECT_VERSION'] = build_no
  end
  project.save
  puts "ShareExtension 타깃이 이미 있어 버전만 #{marketing} (#{build_no})로 맞췄습니다"
  exit 0
end

ext = project.new_target(:app_extension, 'ShareExtension', :ios, deployment)
ext.product_reference.name = 'ShareExtension.appex'
ext.product_reference.path = 'ShareExtension.appex'
group = project.main_group.find_subpath('ShareExtension', true)
group.set_source_tree('<group>')
group.set_path('ShareExtension')
source = group.new_file('ShareViewController.swift')
group.new_file('Info.plist')
group.new_file('ShareExtension.entitlements')
ext.add_file_references([source])

ext.build_configurations.each do |config|
  s = config.build_settings
  s['PRODUCT_NAME'] = 'ShareExtension'
  s['PRODUCT_BUNDLE_IDENTIFIER'] = "#{bundle_id}.ShareExtension"
  s['GENERATE_INFOPLIST_FILE'] = 'NO'
  s['CODE_SIGN_STYLE'] = 'Automatic'
  s['INFOPLIST_FILE'] = 'ShareExtension/Info.plist'
  s['CODE_SIGN_ENTITLEMENTS'] = 'ShareExtension/ShareExtension.entitlements'
  s['SWIFT_VERSION'] = '5.0'
  s['IPHONEOS_DEPLOYMENT_TARGET'] = deployment
  s['TARGETED_DEVICE_FAMILY'] = '1,2'
  # 확장은 Flutter 의 Generated.xcconfig 를 읽지 않으므로 앱과 같은 버전을 직접 넣는다(다르면 업로드가 거부됨).
  s['MARKETING_VERSION'] = marketing
  s['CURRENT_PROJECT_VERSION'] = build_no
  s['SKIP_INSTALL'] = 'YES'
  s['LD_RUNPATH_SEARCH_PATHS'] = '$(inherited) @executable_path/Frameworks @executable_path/../../Frameworks'
end

runner.build_configurations.each do |config|
  config.build_settings['CODE_SIGN_ENTITLEMENTS'] = 'Runner/Runner.entitlements'
  config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = deployment
end

# 확장을 앱 번들의 PlugIns 에 넣는다.
runner.add_dependency(ext)
embed = runner.new_copy_files_build_phase('Embed App Extensions')
embed.symbol_dst_subfolder_spec = :plug_ins
build_file = embed.add_file_reference(ext.product_reference)
build_file.settings = { 'ATTRIBUTES' => ['RemoveHeadersOnCopy'] }
# Flutter 의 "Thin Binary" 단계보다 앞에 두어야 빌드 순환이 생기지 않는다.
thin = runner.build_phases.find { |p| p.respond_to?(:name) && p.name == 'Thin Binary' }
if thin
  runner.build_phases.delete(embed)
  runner.build_phases.insert(runner.build_phases.index(thin), embed)
end

project.save
puts 'ShareExtension 타깃을 추가했습니다'
