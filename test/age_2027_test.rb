# Offline test for ensure_age_2027_fields in fastlane/Fastfile (hq #883).
# No fastlane and no network: the methods are lifted out of the Fastfile and
# run against a fake App Store Connect. Run: ruby test/age_2027_test.rb
require "minitest/autorun"

SRC = File.read(File.expand_path("../fastlane/Fastfile", __dir__))
CONST = SRC[/^AGE_2027_ENV = .*?\.freeze\n/m] or abort("AGE_2027_ENV not found")
DEFS = %w[age_2027_answers ensure_age_2027_fields].map do |n|
  SRC[/^def #{n}\b.*?^end\n/m] or abort("#{n} not found in Fastfile")
end

class UserError < StandardError; end

class FakeASC
  attr_reader :log, :patches
  def initialize(infos, attrs)
    @infos, @attrs, @log, @patches = infos, attrs, [], []
  end
  def ui = self
  def message(s) = @log << s
  def success(s) = @log << "OK " + s
  def important(s) = @log << "! " + s
  def user_error!(s) = raise(UserError, s)
  def asc_http(method, path, body = nil)
    case [method, path]
    in [:get, %r{/appInfos\?}] then { "data" => @infos }
    in [:get, %r{/ageRatingDeclaration$}] then { "data" => { "id" => "decl-1", "attributes" => @attrs } }
    in [:patch, _] then @patches << body; {}
    end
  end
end
Object.const_set(:AGE_2027_ENV, eval(CONST.split("=", 2)[1])) unless defined?(AGE_2027_ENV)
DEFS.each { |d| FakeASC.class_eval(d.gsub(/\bUI\./, "ui.")) }

LIVE = { "id" => "live", "attributes" => { "appStoreState" => "READY_FOR_SALE" } }
EDIT = { "id" => "edit", "attributes" => { "appStoreState" => "PREPARE_FOR_SUBMISSION" } }
NULLS = { "sharedLocation" => nil, "datingAndRelationships" => nil, "socialMedia" => false }
BOTH_NO = { "ASC_SHARED_LOCATION" => "false", "ASC_DATING_AND_RELATIONSHIPS" => "false" }

class Age2027Test < Minitest::Test
  def test_sets_both_on_editable_info
    f = FakeASC.new([LIVE, EDIT], NULLS.dup)
    f.ensure_age_2027_fields("app", BOTH_NO)
    assert_equal [{ "sharedLocation" => false, "datingAndRelationships" => false }],
                 f.patches.map { |b| b["data"]["attributes"] }
  end

  def test_no_env_leaves_fields_for_the_gate
    f = FakeASC.new([LIVE, EDIT], NULLS.dup)
    f.ensure_age_2027_fields("app", {})
    assert_empty f.patches
  end

  def test_only_live_info_does_not_patch
    f = FakeASC.new([LIVE], NULLS.dup)
    f.ensure_age_2027_fields("app", BOTH_NO)
    assert_empty f.patches
    assert_match(/no editable appInfo/, f.log.join)
  end

  def test_never_overwrites_an_answer
    f = FakeASC.new([EDIT], NULLS.merge("sharedLocation" => true))
    f.ensure_age_2027_fields("app", BOTH_NO)
    assert_equal [{ "datingAndRelationships" => false }], f.patches.map { |b| b["data"]["attributes"] }
  end

  def test_bad_value_stops
    f = FakeASC.new([EDIT], NULLS.dup)
    assert_raises(UserError) { f.ensure_age_2027_fields("app", { "ASC_SHARED_LOCATION" => "no" }) }
  end

  def test_one_answer_sets_only_that_field
    f = FakeASC.new([EDIT], NULLS.dup)
    f.ensure_age_2027_fields("app", { "ASC_DATING_AND_RELATIONSHIPS" => "FALSE" })
    assert_equal [{ "datingAndRelationships" => false }], f.patches.map { |b| b["data"]["attributes"] }
  end
end
