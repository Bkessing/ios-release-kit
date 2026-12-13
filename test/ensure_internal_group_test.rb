# Offline test for ensure_internal_group! in fastlane/Fastfile. No fastlane and
# no network: the method is lifted out of the Fastfile and run against a fake
# App Store Connect. Run: ruby test/ensure_internal_group_test.rb
require "minitest/autorun"

SRC = File.read(File.expand_path("../fastlane/Fastfile", __dir__))
DEF = SRC[/^def ensure_internal_group!.*?^end\n/m] or abort("ensure_internal_group! not found in Fastfile")

class UserError < StandardError; end

class FakeASC
  attr_reader :calls, :log
  def initialize(app: true, groups: [], testers: {})
    @app, @groups, @testers, @calls, @log = app, groups, testers, [], []
  end

  def app_id = "com.example.app"

  def asc_http(method, path, body = nil)
    @calls << [method, path, body]
    case [method, path]
    in [:get, %r{\A/v1/apps\?filter\[bundleId\]=com\.example\.app}]
      { "data" => @app ? [{ "id" => "A1" }] : [] }
    in [:get, %r{\A/v1/apps/A1/betaGroups}]
      { "data" => @groups }
    in [:post, "/v1/betaGroups"]
      g = { "id" => "G-new", "attributes" => body.dig("data", "attributes") }
      @groups << g
      { "data" => g }
    in [:get, %r{\A/v1/betaGroups/([^/]+)/betaTesters}]
      { "data" => (@testers[$1] || []).map { |e| { "attributes" => { "email" => e } } } }
    in [:post, "/v1/betaTesters"]
      gid = body.dig("data", "relationships", "betaGroups", "data", 0, "id")
      (@testers[gid] ||= []) << body.dig("data", "attributes", "email")
      { "data" => {} }
    end
  end

  def writes = @calls.reject { |c| c[0] == :get }

  # Stand-in for fastlane's UI.
  def ui = self
  def message(s) = @log << s
  def success(s) = @log << s
  def important(s) = @log << "!" + s
  def user_error!(s) = raise(UserError, s)
end
FakeASC.class_eval(DEF.gsub(/\bUI\./, "ui."))

class EnsureInternalGroupTest < Minitest::Test
  def group(id, name, all: true) = { "id" => id, "attributes" => { "name" => name, "isInternalGroup" => true, "hasAccessToAllBuilds" => all } }

  def test_fresh_app_gets_group_with_all_builds_and_the_tester
    asc = FakeASC.new
    g = asc.ensure_internal_group!("b@x.com", first: "B", last: "K")
    assert_equal "G-new", g["id"]
    assert_equal [:post, :post], asc.writes.map(&:first)
    attrs = asc.writes[0][2].dig("data", "attributes")
    assert_equal true, attrs["isInternalGroup"]
    assert_equal true, attrs["hasAccessToAllBuilds"]
    refute attrs.key?("publicLinkLimit"), "internal groups reject publicLink* attributes"
    refute attrs.key?("publicLinkLimitEnabled")
    tester = asc.writes[1][2]["data"]
    assert_equal "b@x.com", tester.dig("attributes", "email")
    assert_equal "G-new", tester.dig("relationships", "betaGroups", "data", 0, "id")
  end

  def test_second_run_writes_nothing
    asc = FakeASC.new
    asc.ensure_internal_group!("b@x.com")
    n = asc.writes.size
    asc.ensure_internal_group!("b@x.com")
    assert_equal n, asc.writes.size
  end

  def test_existing_group_and_tester_any_case_writes_nothing
    asc = FakeASC.new(groups: [group("G1", "Team")], testers: { "G1" => ["Brandon@X.com"] })
    asc.ensure_internal_group!("brandon@x.com")
    assert_empty asc.writes
  end

  def test_existing_group_without_tester_adds_only_the_tester
    asc = FakeASC.new(groups: [group("G1", "Team")])
    asc.ensure_internal_group!("b@x.com")
    assert_equal [[:post, "/v1/betaTesters"]], asc.writes.map { |c| c[0, 2] }
  end

  def test_prefers_the_all_builds_group_and_warns_when_none_has_it
    asc = FakeASC.new(groups: [group("G0", "Old", all: false), group("G1", "Team")])
    assert_equal "G1", asc.ensure_internal_group!("b@x.com")["id"]
    asc2 = FakeASC.new(groups: [group("G0", "Old", all: false)])
    asc2.ensure_internal_group!("b@x.com")
    assert asc2.log.any? { |l| l.start_with?("!") && l.include?("does not get every build") }
  end

  def test_external_groups_are_ignored
    ext = { "id" => "E1", "attributes" => { "name" => "Public", "isInternalGroup" => false } }
    asc = FakeASC.new(groups: [ext])
    assert_equal "G-new", asc.ensure_internal_group!("b@x.com")["id"]
  end

  def test_fails_loudly_without_email_or_app_record
    assert_raises(UserError) { FakeASC.new.ensure_internal_group!(nil) }
    assert_raises(UserError) { FakeASC.new.ensure_internal_group!("  ") }
    assert_raises(UserError) { FakeASC.new(app: false).ensure_internal_group!("b@x.com") }
  end
end
