# Offline tests for exporting an app with an embedded extension (hq #949 G1):
# IRK_EXTRA_PROFILES, export_options and the profile check's parser. No
# fastlane, no network: the helpers are lifted out of the Fastfile.
# Run: ruby test/extra_profiles_test.rb
require "minitest/autorun"

SRC = File.read(File.expand_path("../fastlane/Fastfile", __dir__))
NAMES = %w[irk app_id team_id export_profile export_options extra_profiles profile_mismatches]
DEFS = NAMES.map { |n| SRC[/^def #{Regexp.escape(n)}(?=[\s(]).*?^end\n/m] or abort("#{n} not found in Fastfile") }

class UserError < StandardError; end

class FakeUI
  def user_error!(s) = raise(UserError, s)
end

class Kit
  def UI = FakeUI.new
end
DEFS.each { |d| Kit.class_eval(d.gsub(/\bUI\./, "UI().")) }

class ExtraProfilesTest < Minitest::Test
  KEYS = %w[IRK_APP_ID IRK_TEAM_ID IRK_EXPORT_PROFILE IRK_EXTRA_PROFILES]

  def setup
    @saved = KEYS.to_h { |k| [k, ENV[k]] }
    ENV["IRK_APP_ID"] = "com.acme.app"
    ENV["IRK_TEAM_ID"] = "TEAM"
    ENV["IRK_EXPORT_PROFILE"] = "Acme App Store"
    ENV.delete("IRK_EXTRA_PROFILES")
    @k = Kit.new
  end

  def teardown
    @saved.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
  end

  def test_without_extras_the_export_is_unchanged
    assert_equal({ "com.acme.app" => "Acme App Store" }, @k.export_options[:provisioningProfiles])
  end

  def test_extras_join_the_app_profile
    ENV["IRK_EXTRA_PROFILES"] = " com.acme.app.widgets = Acme Widgets App Store ; com.acme.app.share=Acme Share ;"
    assert_equal({ "com.acme.app" => "Acme App Store",
                   "com.acme.app.widgets" => "Acme Widgets App Store",
                   "com.acme.app.share" => "Acme Share" },
                 @k.export_options[:provisioningProfiles])
  end

  def test_no_export_profile_still_means_automatic_export
    ENV.delete("IRK_EXPORT_PROFILE")
    ENV["IRK_EXTRA_PROFILES"] = "com.acme.app.widgets=Acme Widgets App Store"
    assert_nil @k.export_options
  end

  def test_a_malformed_entry_stops_with_its_text
    ENV["IRK_EXTRA_PROFILES"] = "com.acme.app.widgets"
    err = assert_raises(UserError) { @k.extra_profiles }
    assert_match(/com\.acme\.app\.widgets.*<bundle id>=<profile name>/, err.message)
  end

  def test_the_app_itself_is_not_an_extra
    ENV["IRK_EXTRA_PROFILES"] = "com.acme.app=Other"
    assert_raises(UserError) { @k.extra_profiles }
  end

  def test_the_check_accepts_every_named_profile_in_any_order
    raw = "    PROVISIONING_PROFILE_SPECIFIER = Acme Widgets App Store\n" \
          "    PROVISIONING_PROFILE_SPECIFIER = Acme App Store\n" \
          "    PROVISIONING_PROFILE_SPECIFIER = \n"
    assert_equal [], @k.profile_mismatches(raw, ["Acme App Store", "Acme Widgets App Store"])
  end

  def test_the_check_names_a_stray_profile
    raw = "    PROVISIONING_PROFILE_SPECIFIER = Acme App Store 20260801\n" \
          "    PROVISIONING_PROFILE_SPECIFIER = Acme App Store\n"
    assert_equal ["Acme App Store 20260801"], @k.profile_mismatches(raw, ["Acme App Store"])
  end

  def test_no_specifier_is_automatic_and_passes
    assert_equal [], @k.profile_mismatches("", ["Acme App Store"])
  end
end
