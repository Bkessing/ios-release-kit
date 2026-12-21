# Offline tests for the Xcode pin and the Duo screenshot checks in
# fastlane/Fastfile (hq #944 T2). No fastlane, no network: the helpers are
# lifted out of the Fastfile and run against temp folders.
# Run: ruby test/duo_shots_test.rb
require "minitest/autorun"
require "tmpdir"
require "json"
require "zlib"
require "fileutils"

SRC = File.read(File.expand_path("../fastlane/Fastfile", __dir__))
NAMES = %w[xcode_pin xcode_pin_dir use_pinned_xcode! version_at_least? duo_shot_sizes known_display_types
           new_display_types asc_display_types_from asc_display_types png_size shot_upload_plan]
DEFS = NAMES.map { |n| SRC[/^def #{Regexp.escape(n)}(?=[\s(]).*?^end\n/m] or abort("#{n} not found in Fastfile") }

class UserError < StandardError; end

class FakeUI
  attr_reader :log
  def initialize = @log = []
  def message(s) = @log << s
  def success(s) = @log << s
  def important(s) = @log << "!" + s
  def user_error!(s) = raise(UserError, s)
end

class Kit
  attr_reader :ui
  def initialize = @ui = FakeUI.new
  def UI = @ui
end
DEFS.each { |d| Kit.class_eval(d.gsub(/\bUI\./, "ui.")) }

def png(path, w, h)
  ihdr = [w, h, 8, 2, 0, 0, 0].pack("NNCCCCC")
  chunk = ->(type, data) { [data.bytesize].pack("N") + type + data + [Zlib.crc32(type + data)].pack("N") }
  File.binwrite(path, "\x89PNG\r\n\x1a\n".b + chunk.("IHDR", ihdr) + chunk.("IEND", ""))
end

class XcodePinTest < Minitest::Test
  def setup
    @k = Kit.new
    @dir = Dir.mktmpdir
    @root = File.join(@dir, "app")
    @apps = File.join(@dir, "Applications")
    Dir.mkdir(@root)
    FileUtils.mkdir_p(File.join(@apps, "Xcode-27.1.app", "Contents", "Developer"))
    @saved = ENV["DEVELOPER_DIR"]
  end

  def teardown
    ENV["DEVELOPER_DIR"] = @saved
    FileUtils.rm_rf(@dir)
  end

  def test_no_pin_changes_nothing
    ENV["DEVELOPER_DIR"] = "/before"
    assert_nil @k.use_pinned_xcode!(@root, @apps)
    assert_equal "/before", ENV["DEVELOPER_DIR"]
    assert_match(/no \.xcode-version pin/, @k.ui.log.join)
  end

  def test_pin_sets_developer_dir
    File.write(File.join(@root, ".xcode-version"), "27.1\n")
    want = File.join(@apps, "Xcode-27.1.app", "Contents", "Developer")
    assert_equal want, @k.use_pinned_xcode!(@root, @apps)
    assert_equal want, ENV["DEVELOPER_DIR"]
  end

  def test_pin_to_missing_copy_stops
    File.write(File.join(@root, ".xcode-version"), "27.2")
    e = assert_raises(UserError) { @k.use_pinned_xcode!(@root, @apps) }
    assert_match(/Xcode-27\.2\.app.*not installed/, e.message)
  end

  def test_bad_pin_stops
    ["", "27.1 beta", "../x", "27.1\n27.2", "Xcode-27.1"].each do |bad|
      File.write(File.join(@root, ".xcode-version"), bad)
      assert_raises(UserError, bad.inspect) { @k.xcode_pin(@root) }
    end
  end

  def test_version_at_least
    assert @k.version_at_least?("27.1", "27.1")
    assert @k.version_at_least?("27.1.1", "27.1")
    assert @k.version_at_least?("28", "27.1")
    refute @k.version_at_least?("27.0.9", "27.1")
    refute @k.version_at_least?("26.5", "27.1")
  end
end

class DisplayTypesTest < Minitest::Test
  def setup = @k = Kit.new

  def spec(types) = JSON.generate({ "info" => { "version" => "9.9" },
                                     "components" => { "schemas" => { "ScreenshotDisplayType" => { "enum" => types } } } })

  def test_reads_the_enum
    got = @k.asc_display_types_from(spec(%w[APP_IPHONE_67 APP_IPHONE_DUO_X]))
    assert_equal "9.9", got[:version]
    assert_equal %w[APP_IPHONE_67 APP_IPHONE_DUO_X], got[:types]
  end

  def test_reads_a_local_spec_file
    Dir.mktmpdir do |d|
      f = File.join(d, "openapi.oas.json")
      File.write(f, spec(%w[APP_IPHONE_67]))
      old, ENV["IRK_ASC_SPEC"] = ENV["IRK_ASC_SPEC"], f
      assert_equal %w[APP_IPHONE_67], @k.asc_display_types[:types]
    ensure
      ENV["IRK_ASC_SPEC"] = old
    end
  end

  def test_changed_spec_stops
    assert_raises(UserError) { @k.asc_display_types_from(JSON.generate({ "components" => {} })) }
  end

  def test_new_types_are_the_ones_past_the_pre_duo_list
    assert_equal [], @k.new_display_types(@k.known_display_types)
    assert_equal ["SOMETHING_NEW"], @k.new_display_types(%w[APP_IPHONE_67 SOMETHING_NEW APP_IPAD_97])
  end
end

class ShotPlanTest < Minitest::Test
  INNER = "APP_IPHONE_DUO_INNER_TEST"
  OUTER = "APP_IPHONE_DUO_OUTER_TEST"

  def setup
    @k = Kit.new
    @dir = Dir.mktmpdir
    @root = File.join(@dir, "app")
    @shots = File.join(@dir, "shots")
    FileUtils.mkdir_p([@root, File.join(@shots, "65")])
    %w[01.png 02.png].each do |n|
      png(File.join(@shots, n), 1290, 2796)
      png(File.join(@shots, "65", n), 1284, 2778)
    end
    @env = ENV.to_h.slice("IRK_DUO_INNER_TYPE", "IRK_DUO_OUTER_TYPE")
    ENV["IRK_DUO_INNER_TYPE"] = INNER
    ENV["IRK_DUO_OUTER_TYPE"] = OUTER
  end

  def teardown
    %w[IRK_DUO_INNER_TYPE IRK_DUO_OUTER_TYPE].each { |k| ENV[k] = @env[k] }
    FileUtils.rm_rf(@dir)
  end

  def plan(offered: [INNER, OUTER]) = @k.shot_upload_plan(@shots, %w[01.png 02.png], root: @root, offered: offered)

  def add_duo(kind, sizes)
    d = File.join(@shots, "duo-#{kind}")
    FileUtils.mkdir_p(d)
    sizes.each_with_index { |(w, h), i| png(File.join(d, "0#{i + 1}.png"), w, h) }
  end

  def pin(v) = File.write(File.join(@root, ".xcode-version"), v)

  def test_without_duo_folders_it_is_todays_two_sets
    offered_called = false
    got = plan(offered: -> { offered_called = true; [] })
    assert_equal %w[APP_IPHONE_67 APP_IPHONE_65], got.map(&:first)
    refute offered_called, "no Duo folder, so Apple's spec is not read"
  end

  def test_duo_sets_join_with_both_orientations
    pin("27.1")
    add_duo("inner", [[2007, 2853], [2853, 2007]])
    add_duo("outer", [[1398, 2034], [2034, 1398]])
    got = plan
    assert_equal ["APP_IPHONE_67", "APP_IPHONE_65", INNER, OUTER], got.map(&:first)
    assert_equal %w[01.png 02.png], got[2][1].map { |f| File.basename(f) }
  end

  def test_wrong_duo_size_stops_before_anything
    pin("27.1")
    add_duo("inner", [[2007, 2853], [1398, 2034]])
    e = assert_raises(UserError) { plan }
    assert_match(/02\.png is 1398x2034, expected 2007x2853 or 2853x2007 for #{INNER}/, e.message)
  end

  def test_wrong_main_size_still_stops
    png(File.join(@shots, "02.png"), 1320, 2868)
    assert_raises(UserError) { plan }
  end

  def test_duo_needs_the_27_1_pin
    add_duo("outer", [[1398, 2034]])
    e = assert_raises(UserError) { plan }
    assert_match(/not pinned to Xcode 27\.1.*none/m, e.message)
    pin("26.5")
    e = assert_raises(UserError) { plan }
    assert_match(/26\.5/, e.message)
  end

  def test_duo_type_must_be_set_and_shown_by_apple
    pin("27.1")
    add_duo("outer", [[1398, 2034]])
    ENV["IRK_DUO_OUTER_TYPE"] = nil
    assert_match(/IRK_DUO_OUTER_TYPE is not set/, assert_raises(UserError) { plan }.message)
    ENV["IRK_DUO_OUTER_TYPE"] = "APP_IPHONE_GUESSED"
    assert_match(/not a screenshot type Apple's API shows/, assert_raises(UserError) { plan }.message)
  end

  def test_duo_type_cannot_be_a_pre_duo_type_or_shared
    pin("27.1")
    add_duo("inner", [[2007, 2853]])
    add_duo("outer", [[1398, 2034]])
    ENV["IRK_DUO_INNER_TYPE"] = "APP_IPHONE_67"
    assert_match(/pre-Duo screenshot type/, assert_raises(UserError) { plan(offered: ["APP_IPHONE_67", OUTER]) }.message)
    ENV["IRK_DUO_INNER_TYPE"] = OUTER
    assert_match(/same type as another set/, assert_raises(UserError) { plan }.message)
  end

  def test_not_a_png_stops
    pin("27.1")
    add_duo("inner", [[2007, 2853]])
    File.write(File.join(@shots, "duo-inner", "03.png"), "nope")
    assert_match(/not a PNG/, assert_raises(UserError) { plan }.message)
  end

  def test_empty_duo_folder_is_skipped_even_unpinned
    FileUtils.mkdir_p(File.join(@shots, "duo-inner"))
    assert_equal %w[APP_IPHONE_67 APP_IPHONE_65], plan.map(&:first)
    assert_match(/skipping duo-inner/, @k.ui.log.join)
  end
end
