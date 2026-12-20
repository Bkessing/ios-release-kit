# Offline tests for the public beta helpers in fastlane/Fastfile
# (ensure_public_group!, set_beta_info!, distribute_public!, close_public_beta!).
# No fastlane and no network: the methods are lifted out of the Fastfile and
# run against a fake App Store Connect. Run: ruby test/public_beta_test.rb
require "minitest/autorun"

SRC = File.read(File.expand_path("../fastlane/Fastfile", __dir__))
NAMES = %w[public_group_name public_link_limit asc_app! find_public_group ensure_public_group!
           set_beta_info! distribute_public! close_public_beta!]
DEFS = NAMES.map { |n| SRC[/^def #{Regexp.escape(n)}(?=[\s(]).*?^end\n/m] or abort("#{n} not found in Fastfile") }.join

class UserError < StandardError; end

class FakeASC
  attr_reader :calls, :log, :groups, :group_builds
  attr_accessor :refuse_link, :beta_locs, :review, :build_locs, :ext_state, :builds

  def initialize(groups: [])
    @groups, @calls, @log = groups, [], []
    @refuse_link = false
    @beta_locs = []
    @review = { "id" => "A1", "attributes" => {} }
    @builds = [{ "id" => "B7", "attributes" => { "version" => "202612200101", "processingState" => "VALID", "expired" => false } }]
    @build_locs = []
    @group_builds = Hash.new { |h, k| h[k] = [] }
    @ext_state = "READY_FOR_BETA_SUBMISSION"
  end

  def app_id = "com.example.app"
  def irk(key, required: true, default: nil) = ENV["IRK_#{key}"] || default
  def contact_first = "B"
  def contact_last = "K"
  def contact_email = "c@x.com"
  def contact_phone = "+15555550100"

  def asc_http(method, path, body = nil)
    @calls << [method, path, body]
    case [method, path]
    in [:get, %r{\A/v1/apps\?filter\[bundleId\]=com\.example\.app}]
      { "data" => [{ "id" => "A1" }] }
    in [:get, %r{\A/v1/apps/A1/betaGroups}]
      { "data" => @groups }
    in [:post, "/v1/betaGroups"]
      g = { "id" => "G-ext", "attributes" => body.dig("data", "attributes").dup }
      @groups << g
      { "data" => g }
    in [:patch, %r{\A/v1/betaGroups/([^/]+)\z}]
      id = $1
      raise UserError, "ASC PATCH -> 409\nnot allowed" if @refuse_link && body.dig("data", "attributes").key?("publicLinkEnabled")
      g = @groups.find { |x| x["id"] == id }
      g["attributes"].merge!(body.dig("data", "attributes"))
      g["attributes"]["publicLink"] = "https://testflight.apple.com/join/abc" if g["attributes"]["publicLinkEnabled"]
      { "data" => g }
    in [:get, %r{\A/v1/apps/A1/betaAppLocalizations}]
      { "data" => @beta_locs }
    in [:post, "/v1/betaAppLocalizations"]
      @beta_locs << { "id" => "L1", "attributes" => body.dig("data", "attributes") }
      { "data" => {} }
    in [:patch, %r{\A/v1/betaAppLocalizations/}]
      @beta_locs[0]["attributes"].merge!(body.dig("data", "attributes"))
      { "data" => {} }
    in [:get, "/v1/apps/A1/betaAppReviewDetail"]
      { "data" => @review }
    in [:patch, "/v1/betaAppReviewDetails/A1"]
      @review["attributes"].merge!(body.dig("data", "attributes"))
      { "data" => @review }
    in [:get, %r{\A/v1/builds\?filter\[app\]=A1&filter\[version\]=([^&]+)}]
      v = $1
      { "data" => @builds.select { |b| b.dig("attributes", "version") == v } }
    in [:get, %r{\A/v1/builds/B7/betaBuildLocalizations}]
      { "data" => @build_locs }
    in [:post, "/v1/betaBuildLocalizations"]
      @build_locs << { "id" => "BL1", "attributes" => body.dig("data", "attributes") }
      { "data" => {} }
    in [:patch, %r{\A/v1/betaBuildLocalizations/}]
      @build_locs[0]["attributes"].merge!(body.dig("data", "attributes"))
      { "data" => {} }
    in [:get, %r{\A/v1/betaGroups/([^/]+)/builds}]
      { "data" => @group_builds[$1].map { |id| { "id" => id } } }
    in [:post, %r{\A/v1/betaGroups/([^/]+)/relationships/builds\z}]
      gid = $1
      body["data"].each { |d| @group_builds[gid] << d["id"] }
      {}
    in [:get, "/v1/builds/B7/buildBetaDetail"]
      { "data" => { "attributes" => { "externalBuildState" => @ext_state } } }
    in [:post, "/v1/betaAppReviewSubmissions"]
      @ext_state = "WAITING_FOR_BETA_REVIEW"
      { "data" => {} }
    end
  end

  def writes = @calls.reject { |c| c[0] == :get }

  def ui = self
  def message(s) = @log << s
  def success(s) = @log << s
  def important(s) = @log << "!" + s
  def user_error!(s) = raise(UserError, s)
end
FakeASC.class_eval(DEFS.gsub(/\bUI\./, "ui."))

class PublicBetaTest < Minitest::Test
  def internal(id = "G1", name = "Public Beta") =
    { "id" => id, "attributes" => { "name" => name, "isInternalGroup" => true, "hasAccessToAllBuilds" => true } }

  def setup
    ENV.delete("IRK_EXTERNAL_GROUPS")
    ENV.delete("IRK_PUBLIC_LINK_LIMIT")
  end

  # ensure_public_group!

  def test_fresh_app_gets_external_group_with_capped_link
    asc = FakeASC.new
    g = asc.ensure_public_group!
    assert_equal [:post, :patch], asc.writes.map(&:first)
    created = asc.writes[0][2].dig("data", "attributes")
    assert_equal "Public Beta", created["name"]
    assert_equal false, created["isInternalGroup"]
    attrs = asc.writes[1][2].dig("data", "attributes")
    assert_equal true, attrs["publicLinkEnabled"]
    assert_equal true, attrs["publicLinkLimitEnabled"]
    assert_equal 1000, attrs["publicLinkLimit"]
    assert_equal "https://testflight.apple.com/join/abc", g.dig("attributes", "publicLink")
    assert asc.log.any? { |l| l.include?("PUBLIC LINK https://testflight.apple.com/join/abc") }
  end

  def test_second_run_writes_nothing
    asc = FakeASC.new
    asc.ensure_public_group!
    n = asc.writes.size
    asc.ensure_public_group!
    assert_equal n, asc.writes.size
  end

  def test_internal_group_with_same_name_is_never_touched
    asc = FakeASC.new(groups: [internal])
    asc.ensure_public_group!
    refute asc.writes.any? { |w| w[1] == "/v1/betaGroups/G1" }, "patched the internal group"
    assert_equal "/v1/betaGroups", asc.writes[0][1]
    assert_equal({ "name" => "Public Beta", "isInternalGroup" => true, "hasAccessToAllBuilds" => true },
                 asc.groups[0]["attributes"])
  end

  def test_patches_only_what_differs
    ext = { "id" => "G2", "attributes" => { "name" => "public beta", "isInternalGroup" => false,
            "publicLinkEnabled" => true, "publicLinkLimitEnabled" => true, "publicLinkLimit" => 500,
            "feedbackEnabled" => true, "publicLink" => "https://testflight.apple.com/join/abc" } }
    asc = FakeASC.new(groups: [ext])
    asc.ensure_public_group!
    assert_equal 1, asc.writes.size
    assert_equal({ "publicLinkLimit" => 1000 }, asc.writes[0][2].dig("data", "attributes"))
  end

  def test_limit_from_env_and_bounds
    ENV["IRK_PUBLIC_LINK_LIMIT"] = "2500"
    asc = FakeASC.new
    asc.ensure_public_group!
    assert_equal 2500, asc.writes[1][2].dig("data", "attributes", "publicLinkLimit")
    ENV["IRK_PUBLIC_LINK_LIMIT"] = "20000"
    assert_raises(UserError) { FakeASC.new.ensure_public_group! }
  end

  def test_refused_link_is_reported_not_raised
    asc = FakeASC.new
    asc.refuse_link = true
    g = asc.ensure_public_group!
    assert_equal "G-ext", g["id"]
    assert asc.log.any? { |l| l.start_with?("!Apple refused the public link") }
    assert asc.log.any? { |l| l.include?("not allowed") }, "Apple's own words are shown"
  end

  def test_other_failures_are_raised_not_swallowed
    asc = FakeASC.new
    asc.define_singleton_method(:asc_http) do |m, path, body = nil|
      raise UserError, "ASC PATCH #{path} -> 401\ntoken expired" if m == :patch
      super(m, path, body)
    end
    e = assert_raises(UserError) { asc.ensure_public_group! }
    assert_includes e.message, "401"
  end

  # set_beta_info!

  def info(asc, **kw)
    asc.set_beta_info!(description: "A game.", feedback_email: "s@x.com",
                       privacy_url: "https://x.com/privacy", **kw)
  end

  def test_beta_info_creates_then_is_idempotent
    asc = FakeASC.new
    info(asc, review_note: "Offline.")
    loc = asc.beta_locs[0]["attributes"]
    assert_equal "en-US", loc["locale"]
    assert_equal "A game.", loc["description"]
    refute loc.key?("marketingUrl"), "no marketing URL given, none written"
    assert_equal "Offline.", asc.review.dig("attributes", "notes")
    assert_equal false, asc.review.dig("attributes", "demoAccountRequired")
    n = asc.writes.size
    info(asc, review_note: "Offline.")
    assert_equal n, asc.writes.size
  end

  def test_beta_info_never_blanks_existing_fields
    asc = FakeASC.new
    info(asc, marketing_url: "https://x.com/g", review_note: "Offline.")
    info(asc)
    assert_equal "https://x.com/g", asc.beta_locs[0].dig("attributes", "marketingUrl")
    assert_equal "Offline.", asc.review.dig("attributes", "notes")
  end

  def test_beta_info_requires_privacy_url_and_description
    assert_raises(UserError) { FakeASC.new.set_beta_info!(description: "x", feedback_email: "s@x.com", privacy_url: "") }
    assert_raises(UserError) { FakeASC.new.set_beta_info!(description: " ", feedback_email: "s@x.com", privacy_url: "u") }
  end

  # distribute_public!

  def ready_asc
    asc = FakeASC.new
    asc.ensure_public_group!
    asc.calls.clear
    asc
  end

  def test_distribute_sets_text_adds_to_group_and_submits
    asc = ready_asc
    asc.distribute_public!("202612200101", "Play the first fights.")
    assert_equal "Play the first fights.", asc.build_locs[0].dig("attributes", "whatsNew")
    assert_equal ["B7"], asc.group_builds["G-ext"]
    assert asc.writes.any? { |w| w[1] == "/v1/betaAppReviewSubmissions" }
  end

  def test_distribute_twice_does_not_duplicate
    asc = ready_asc
    asc.distribute_public!("202612200101", "Play.")
    n = asc.writes.size
    asc.distribute_public!("202612200101", "Play.")
    assert_equal n, asc.writes.size
  end

  def test_distribute_requires_build_and_text
    asc = ready_asc
    assert_raises(UserError) { asc.distribute_public!(nil, "Play.") }
    assert_raises(UserError) { asc.distribute_public!("202612200101", "") }
    assert_raises(UserError) { asc.distribute_public!("999", "Play.") }
    assert_empty asc.writes
  end

  def test_distribute_refuses_unprocessed_or_expired_build
    asc = ready_asc
    asc.builds[0]["attributes"]["processingState"] = "PROCESSING"
    assert_raises(UserError) { asc.distribute_public!("202612200101", "Play.") }
    asc.builds[0]["attributes"].merge!("processingState" => "VALID", "expired" => true)
    assert_raises(UserError) { asc.distribute_public!("202612200101", "Play.") }
    assert_empty asc.writes
  end

  def test_distribute_refuses_two_rows_for_one_number
    asc = ready_asc
    asc.builds.unshift({ "id" => "B999", "attributes" => { "version" => "202612200101", "processingState" => "VALID", "expired" => false } })
    e = assert_raises(UserError) { asc.distribute_public!("202612200101", "Play.") }
    assert_includes e.message, "B999"
    assert_empty asc.writes
  end

  def test_distribute_refuses_row_with_other_version
    asc = ready_asc
    asc.builds.replace([{ "id" => "B999", "attributes" => { "version" => "999", "processingState" => "VALID", "expired" => false } }])
    asc.define_singleton_method(:asc_http) do |m, path, body = nil|
      return { "data" => @builds } if path.include?("/v1/builds?")
      super(m, path, body)
    end
    assert_raises(UserError) { asc.distribute_public!("202612200101", "Play.") }
    assert_empty asc.writes
  end

  def test_distribute_refuses_injected_build_value
    asc = ready_asc
    assert_raises(UserError) { asc.distribute_public!("1&filter[expired]=true", "Play.") }
    assert_empty asc.calls
  end

  def test_distribute_submits_before_adding_to_group
    asc = ready_asc
    asc.distribute_public!("202612200101", "Play.")
    paths = asc.writes.map { |w| w[1] }
    assert_operator paths.index("/v1/betaAppReviewSubmissions"), :<, paths.index { |x| x.end_with?("/relationships/builds") }
  end

  def test_distribute_without_group_fails_before_writing
    asc = FakeASC.new(groups: [internal])
    assert_raises(UserError) { asc.distribute_public!("202612200101", "Play.") }
    assert_empty asc.writes
  end

  # close_public_beta!

  def test_close_turns_link_off_once
    asc = ready_asc
    asc.close_public_beta!
    assert_equal false, asc.groups.last.dig("attributes", "publicLinkEnabled")
    n = asc.writes.size
    asc.close_public_beta!
    assert_equal n, asc.writes.size
  end
end
