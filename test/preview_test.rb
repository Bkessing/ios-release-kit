# Offline tests for the app preview helpers in fastlane/Fastfile (hq #631).
# No fastlane and no network: the methods are lifted out of the Fastfile and
# run against a fake App Store Connect. Run: ruby test/preview_test.rb
#
# The spec check also runs ffprobe on real files when it is installed:
#   - a clip it makes with ffmpeg (too short, must be refused), and
#   - every .mp4 in PREVIEW_FIXTURES (each must pass), e.g. the four #631
#     cuts in hq: PREVIEW_FIXTURES=<hq>/reports/release-engineer/screens/previews-631
require "minitest/autorun"
require "tmpdir"
require "json"

SRC = File.read(File.expand_path("../fastlane/Fastfile", __dir__))
NAMES = %w[preview_limits preview_probe preview_rate preview_spec_problems preview_time_code
           preview_target preview_describe upload_app_preview!]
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

class FakeASC
  attr_reader :calls, :parts, :sleeps, :ui
  def initialize(processing_polls: 1, fail_processing: false, ignore_still: false, versions: nil, existing: 0)
    @calls, @parts, @sleeps, @ui = [], [], [], FakeUI.new
    @polls_left, @fail, @ignore_still = processing_polls, fail_processing, ignore_still
    @versions = versions || [{ "id" => "V1", "attributes" => { "versionString" => "1.0.3", "appVersionState" => "PREPARE_FOR_SUBMISSION" } }]
    @existing = (1..existing).map { |i| { "id" => "OLD#{i}", "attributes" => { "fileName" => "old#{i}.mp4" } } }
    @still = nil
  end

  def app_id = "com.example.app"
  def writes = @calls.reject { |c| c[0] == :get }

  def asc_http(method, path, body = nil)
    @calls << [method, path, body]
    case [method, path]
    in [:get, %r{\A/v1/apps\?filter\[bundleId\]=com\.example\.app}]
      { "data" => [{ "id" => "A1" }] }
    in [:get, %r{\A/v1/apps/A1/appStoreVersions}]
      { "data" => @versions }
    in [:get, %r{\A/v1/appStoreVersions/V1/appStoreVersionLocalizations}]
      { "data" => [{ "id" => "L-en", "attributes" => { "locale" => "en-US" } }] }
    in [:get, %r{\A/v1/appStoreVersionLocalizations/L-en/appPreviewSets}]
      { "data" => [{ "id" => "S67", "attributes" => { "previewType" => "IPHONE_67" } }] }
    in [:get, %r{\A/v1/appPreviewSets/S67/appPreviews}]
      { "data" => @existing }
    in [:post, "/v1/appPreviews"]
      { "data" => { "id" => "P1", "attributes" => { "uploadOperations" => [
        { "method" => "PUT", "url" => "https://up/1", "offset" => 0, "length" => 4, "requestHeaders" => [] },
        { "method" => "PUT", "url" => "https://up/2", "offset" => 4, "length" => 3, "requestHeaders" => [] },
      ] } } }
    in [:patch, "/v1/appPreviews/P1"]
      code = body.dig("data", "attributes", "previewFrameTimeCode")
      @still = code if code && !@ignore_still
      { "data" => {} }
    in [:get, "/v1/appPreviews/P1"]
      state = if @fail then "FAILED" elsif @polls_left.positive? then (@polls_left -= 1; "PROCESSING") else "COMPLETE" end
      errs = @fail ? [{ "code" => "VIDEO_TOO_LONG", "description" => "The video is too long." }] : nil
      { "data" => { "id" => "P1", "attributes" => {
        "fileName" => "x.mp4", "previewFrameTimeCode" => @still,
        "assetDeliveryState" => { "state" => @fail ? "FAILED" : "COMPLETE", "errors" => errs },
        "videoDeliveryState" => { "state" => state } } } }
    end
  end

  def preview_put_part(op, bytes) = @parts << bytes.byteslice(op["offset"], op["length"])
  def preview_sleep(s) = @sleeps << s
end
FakeASC.class_eval(DEFS.join("\n").gsub(/\bUI\./, "ui."))

def probe_of(w: 886, h: 1920, codec: "h264", profile: "High", level: 40, fps: "30/1", dur: 20.9,
             audio: [{ "codec_type" => "audio", "codec_name" => "aac", "channels" => 2 }])
  { "streams" => [{ "codec_type" => "video", "codec_name" => codec, "profile" => profile, "level" => level,
                    "width" => w, "height" => h, "r_frame_rate" => fps, "avg_frame_rate" => fps }] + audio,
    "format" => { "duration" => dur.to_s } }
end

class PreviewSpecTest < Minitest::Test
  def h = @h ||= FakeASC.new
  def problems(**kw) = h.preview_spec_problems(probe_of(**kw), 3_000_000)

  def test_staged_shape_passes = assert_empty(problems)
  def test_landscape_passes = assert_empty(problems(w: 1920, h: 886))
  def test_too_short_refused = assert_match(/15 to 30 s/, problems(dur: 12.0).join)
  def test_too_long_refused = assert_match(/15 to 30 s/, problems(dur: 30.5).join)
  def test_wrong_size_refused = assert_match(/1080x1920/, problems(w: 1080).join)
  def test_60fps_refused = assert_match(/60.0 fps/, problems(fps: "60/1").join)
  def test_level_over_4_refused = assert_match(/level is 4.2/, problems(level: 42).join)
  def test_high10_refused = assert_match(/profile/, problems(profile: "High 10").join)
  def test_hevc_refused = assert_match(/hevc/, problems(codec: "hevc").join)
  def test_no_audio_refused = assert_match(/0 audio tracks/, problems(audio: []).join)
  def test_mono_refused = assert_match(/stereo/, problems(audio: [{ "codec_type" => "audio", "codec_name" => "aac", "channels" => 1 }]).join)
  def test_over_500mb_refused = assert_match(/500 MB/, h.preview_spec_problems(probe_of, 501 * 1024 * 1024).join)

  def test_time_codes
    assert_equal "00:00:01:00", h.preview_time_code("1", 30.0, 20.9)
    assert_equal "00:00:01:15", h.preview_time_code("1.5", 30.0, 20.9)
    assert_equal "00:00:00:00", h.preview_time_code("0", 30.0, 20.9)
    assert_equal "00:00:20:27", h.preview_time_code("20.9", 30.0, 25.3)
    assert_raises(UserError) { h.preview_time_code("21", 30.0, 20.9) }
    assert_raises(UserError) { h.preview_time_code("-1", 30.0, 20.9) }
    assert_raises(UserError) { h.preview_time_code("half", 30.0, 20.9) }
  end
end

class PreviewFileTest < Minitest::Test
  def setup
    skip "ffprobe/ffmpeg not installed" unless system("ffprobe -version >/dev/null 2>&1") && system("ffmpeg -version >/dev/null 2>&1")
  end

  def test_short_clip_is_refused
    Dir.mktmpdir do |d|
      f = File.join(d, "short.mp4")
      ok = system("ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc=size=886x1920:rate=30:duration=5",
                  "-f", "lavfi", "-i", "anullsrc=channel_layout=stereo:sample_rate=44100", "-t", "5",
                  "-c:v", "libx264", "-profile:v", "high", "-level", "4.0", "-pix_fmt", "yuv420p", "-c:a", "aac", f)
      skip "ffmpeg could not make a clip (no libx264?)" unless ok
      h = FakeASC.new
      p = h.preview_spec_problems(h.preview_probe(f), File.size(f))
      assert_equal ["runs 5.0 s, needs 15 to 30 s"], p
    end
  end

  def test_staged_cuts_pass
    dir = ENV["PREVIEW_FIXTURES"].to_s
    skip "PREVIEW_FIXTURES not set" if dir.empty?
    files = Dir.glob(File.join(dir, "*.mp4")).sort
    refute_empty files
    h = FakeASC.new
    files.each do |f|
      assert_empty h.preview_spec_problems(h.preview_probe(f), File.size(f)), File.basename(f)
    end
  end
end

class PreviewUploadTest < Minitest::Test
  def with_file
    Dir.mktmpdir do |d|
      f = File.join(d, "drop.mp4")
      File.binwrite(f, "ABCDEFG")
      yield f
    end
  end

  def test_reserve_send_commit_wait_then_still
    asc = FakeASC.new(processing_polls: 2)
    with_file do |f|
      back = asc.upload_app_preview!("S67", f, "00:00:01:15")
      assert_equal "00:00:01:15", back.dig("attributes", "previewFrameTimeCode")
    end
    post = asc.writes[0]
    assert_equal [:post, "/v1/appPreviews"], post[0, 2]
    assert_equal({ "fileName" => "drop.mp4", "fileSize" => 7, "mimeType" => "video/mp4" }, post[2].dig("data", "attributes"))
    assert_equal "S67", post[2].dig("data", "relationships", "appPreviewSet", "data", "id")
    assert_equal ["ABCD", "EFG"], asc.parts
    commit = asc.writes[1][2].dig("data", "attributes")
    assert_equal true, commit["uploaded"]
    assert_equal Digest::MD5.hexdigest("ABCDEFG"), commit["sourceFileChecksum"]
    # The still is only sent after processing is COMPLETE.
    still = asc.writes[2][2].dig("data", "attributes")
    assert_equal({ "previewFrameTimeCode" => "00:00:01:15" }, still)
    assert_equal 3, asc.writes.size
    assert_equal [30, 30], asc.sleeps
  end

  def test_processing_failure_stops_before_still
    asc = FakeASC.new(fail_processing: true)
    with_file do |f|
      e = assert_raises(UserError) { asc.upload_app_preview!("S67", f, "00:00:01:00") }
      assert_match(/VIDEO_TOO_LONG/, e.message)
    end
    refute asc.writes.any? { |w| w[2]&.dig("data", "attributes", "previewFrameTimeCode") }
  end

  def test_timeout_stops_before_still
    asc = FakeASC.new(processing_polls: 100)
    with_file do |f|
      assert_raises(UserError) { asc.upload_app_preview!("S67", f, "00:00:01:00", wait_minutes: 1, poll_seconds: 30) }
    end
    assert_equal [30, 30], asc.sleeps
    refute asc.writes.any? { |w| w[2]&.dig("data", "attributes", "previewFrameTimeCode") }
  end

  def test_still_read_back_mismatch_fails_loudly
    asc = FakeASC.new(processing_polls: 0, ignore_still: true)
    with_file do |f|
      e = assert_raises(UserError) { asc.upload_app_preview!("S67", f, "00:00:01:00") }
      assert_match(/locks the still/, e.message)
    end
  end
end

class PreviewTargetTest < Minitest::Test
  def test_reads_only_and_finds_set_and_previews
    asc = FakeASC.new(existing: 1)
    t = asc.preview_target("en-US", "IPHONE_67")
    assert_equal "S67", t[:set]["id"]
    assert_equal ["OLD1"], t[:previews].map { |p| p["id"] }
    assert_empty asc.writes
  end

  def test_missing_type_has_no_set
    t = FakeASC.new.preview_target("en-US", "IPHONE_65")
    assert_nil t[:set]
    assert_empty t[:previews]
  end

  def test_no_editable_version_refused
    live = [{ "id" => "V0", "attributes" => { "versionString" => "1.0.2", "appVersionState" => "READY_FOR_DISTRIBUTION" } }]
    assert_raises(UserError) { FakeASC.new(versions: live).preview_target("en-US", "IPHONE_67") }
  end

  def test_missing_locale_refused
    assert_raises(UserError) { FakeASC.new.preview_target("de-DE", "IPHONE_67") }
  end
end
