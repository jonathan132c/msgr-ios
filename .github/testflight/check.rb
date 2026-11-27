# Exercise the real lane without credentials or network access.
require "ostruct"
module UI
  def self.user_error!(message); raise message; end
  def self.success(message); end
end
module Spaceship
  module ConnectAPI
    class App
      def self.get(app_id:); $app; end
    end
  end
end
module FastlaneCore
  class BuildWatcher
    def self.wait_for_build_processing_to_be_complete(**options)
      $wait = options
      $build
    end
  end
end
def lane(name, &block); $lane = block; end
def app_store_connect_api_key(**options); :test_key; end
def upload_to_testflight(**options); $distributed = options; end
load File.join(__dir__, "fastlane", "Fastfile")

# MSGR-26.1-IOS: release_notes.py derives these into $GITHUB_ENV; the lane must hand them over verbatim.
NOTES = "- Change one\n- Change two"

def reset_case
  %w[ASC_APP_ID TESTFLIGHT_GROUP_ID BUILD_NUMBER APP_VERSION ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_P8].each do |name|
    ENV[name] = "test"
  end
  ENV["BUILD_NUMBER"] = "18"
  ENV["APP_VERSION"] = "1.0.0"
  ENV["RELEASE_NOTES"] = NOTES
  $group = OpenStruct.new(id: "test", name: "External", is_internal_group: false)
  $app = OpenStruct.new(id: "test", get_beta_groups: [$group])
  $build = OpenStruct.new(version: "18", app_version: "1.0.0", uses_non_exempt_encryption: false)
  $distributed = $wait = nil
end

def refuse(message)
  begin
    $lane.call
  rescue RuntimeError => error
    raise "Wrong refusal: #{error.message}" unless error.message.include?(message)
    raise "Distributed despite refusal" if $distributed
    return
  end
  raise "Expected refusal: #{message}"
end
reset_case
$lane.call
expected = {build_number: "18", app_version: "1.0.0", groups: ["test"], distribute_only: true,
            distribute_external: true, submit_beta_review: true, notify_external_testers: true,
            skip_submission: false, skip_waiting_for_build_processing: false}
expected.each { |key, value| raise "Incorrect #{key}" unless $distributed[key] == value }
raise "Release notes not set as What to Test" unless $distributed[:changelog] == NOTES
raise "Unbounded processing wait" unless $wait[:timeout_duration] == 1800
raise "Wrong watched build" unless $wait[:build_version] == "18" && $wait[:app_version] == "1.0.0"
reset_case
ENV["APP_VERSION"] = ""
refuse("Missing APP_VERSION")
reset_case
ENV["BUILD_NUMBER"] = "latest"
refuse("Invalid build number")
reset_case
$app.get_beta_groups = []
refuse("missing or internal")
reset_case
$group.is_internal_group = true
refuse("missing or internal")
reset_case
$build.version = "17"
refuse("Build number mismatch")
reset_case
$build.uses_non_exempt_encryption = nil
refuse("Resolve export compliance")
reset_case
$build.app_version = "1.0.1"
refuse("App version mismatch")
reset_case
ENV["APP_VERSION"] = "latest"
refuse("Invalid app version")
reset_case
ENV["RELEASE_NOTES"] = " \n"
refuse("Missing RELEASE_NOTES")
reset_case
ENV["RELEASE_NOTES"] = "x" * 4001
refuse("RELEASE_NOTES exceeds 4000")
reset_case
ENV["BUILD_NUMBER"] = "18.2"
$build.version = "18.2"
$lane.call
raise "Dotted build identity lost" unless $distributed[:build_number] == "18.2"
puts "PASS: exact build, external review/notifications, derived release notes, bounded wait, and ten refusal paths"
