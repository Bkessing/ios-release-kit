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
require "digest/md5"
require "net/http"
require "minitest/mock"

SRC = File.read(File.expand_path("../fastlane/Fastfile", __dir__))
NAMES = %w[preview_limits preview_probe preview_rate preview_spec_problems preview_time_code
           preview_target preview_describe upload_app_preview! finish_app_preview! preview_states
           preview_same_file preview_types preview_type! preview_dry? preview_put_part]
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
  def initialize(processing_polls: 1, fail_processing: false, ignore_still: false, versions: nil, existing: 0,
                 asset_state: nil, existing_previews: nil)
    @calls, @parts, @sleeps, @ui = [], [], [], FakeUI.new
    @polls_left, @fail, @ignore_still = processing_polls, fail_processing, ignore_still
    @versions = versions || [{ "id" => "V1", "attributes" => { "versionString" => "1.0.3", "appVersionState" => "PREPARE_FOR_SUBMISSION" } }]
    @existing = existing_previews || (1..existing).map { |i| { "id" => "OLD#{i}", "attributes" => { "fileName" => "old#{i}.mp4" } } }
    @asset_state = asset_state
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
    in [:delete, %r{\A/v1/appPreviews/}]
      {}
    in [:patch, %r{\A/v1/appPreviews/(P1|OLD\d)\z}]
      code = body.dig("data", "attributes", "previewFrameTimeCode")
      @still = code if code && !@ignore_still
      { "data" => {} }
    in [:get, %r{\A/v1/appPreviews/(P1|OLD\d)\z}]
      state = if @fail then "FAILED" elsif @polls_left.positive? then (@polls_left -= 1; "PROCESSING") else "COMPLETE" end
      errs = @fail ? [{ "code" => "VIDEO_TOO_LONG", "description" => "The video is too long." }] : nil
      asset = @asset_state || (@fail ? "FAILED" : "COMPLETE")
      { "data" => { "id" => path.split("/").last, "attributes" => {
        "fileName" => "x.mp4", "previewFrameTimeCode" => @still,
        "assetDeliveryState" => { "state" => asset, "errors" => errs },
        "videoDeliveryState" => { "state" => state } } } }
    end
  end

  def preview_sleep(s) = @sleeps << s
end
FakeASC.class_eval(DEFS.join("\n").gsub(/\bUI\./, "ui."))
# Most tests record parts instead of sending them; PutPartTest runs the real one.
class FakeASC
  attr_accessor :fail_part
  alias real_put_part preview_put_part
  def preview_put_part(op, bytes)
    raise UserError, "Upload part at #{op['offset']} -> 500" if fail_part
    @parts << bytes.byteslice(op["offset"], op["length"])
  end
end

def probe_of(w: 886, h: 1920, codec: "h264", profile: "High", level: 40, fps: "30/1", dur: 20.9,
             audio: [{ "codec_type" => "audio", "codec_name" => "aac", "channels" => 2, "sample_rate" => "44100" }],
             extra: {})
  { "streams" => [{ "codec_type" => "video", "codec_name" => codec, "profile" => profile, "level" => level,
                    "width" => w, "height" => h, "r_frame_rate" => fps, "avg_frame_rate" => fps,
                    "field_order" => "progressive" }.merge(extra)] + audio,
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
  def test_mono_refused = assert_match(/stereo/, problems(audio: [{ "codec_type" => "audio", "codec_name" => "aac", "channels" => 1, "sample_rate" => "44100" }]).join)
  def test_48k_passes = assert_empty(problems(audio: [{ "codec_type" => "audio", "codec_name" => "aac", "channels" => 2, "sample_rate" => "48000" }]))
  def test_22k_refused = assert_match(/22050 Hz/, problems(audio: [{ "codec_type" => "audio", "codec_name" => "aac", "channels" => 2, "sample_rate" => "22050" }]).join)
  def test_missing_level_refused = assert_match(/level is missing/, problems(level: nil).join)
  def test_rotation_side_data_refused = assert_match(/90 degree rotation/, problems(w: 1920, h: 886, extra: { "side_data_list" => [{ "rotation" => -90 }] }).join.sub("-90", "90"))
  def test_rotation_tag_refused = assert_match(/rotation flag/, problems(extra: { "tags" => { "rotate" => "180" } }).join)
  def test_zero_rotation_passes = assert_empty(problems(extra: { "side_data_list" => [{ "rotation" => 0 }] }))
  def test_interlaced_refused = assert_match(/interlaced/, problems(extra: { "field_order" => "tt" }).join)
  def test_unknown_field_order_passes = assert_empty(problems(extra: { "field_order" => "unknown" }))
  def test_over_500mb_refused = assert_match(/500 MB/, h.preview_spec_problems(probe_of, 501 * 1024 * 1024).join)

  def test_time_codes
    assert_equal "00:00:01:00", h.preview_time_code("1", 30.0, 20.9)
    assert_equal "00:00:01:15", h.preview_time_code("1.5", 30.0, 20.9)
    assert_equal "00:00:00:00", h.preview_time_code("0", 30.0, 20.9)
    assert_equal "00:00:20:27", h.preview_time_code("20.9", 30.0, 25.3)
    # Clamped to the last real frame: 20.9 s at 30 fps has frames 0..626.
    assert_equal "00:00:20:26", h.preview_time_code("20.89", 30.0, 20.9)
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

class PreviewGuardTest < Minitest::Test
  def with_dry(v)
    old = ENV["DRY"]
    v.nil? ? ENV.delete("DRY") : ENV["DRY"] = v
    yield
  ensure
    ENV["DRY"] = old
  end

  def test_dry_spellings
    h = FakeASC.new
    %w[1 true TRUE yes].each { |v| with_dry(v) { assert h.preview_dry?, v } }
    [nil, "", "0", " "].each { |v| with_dry(v) { refute h.preview_dry?, v.inspect } }
  end

  def test_preview_types
    h = FakeASC.new
    assert_equal "IPHONE_65", h.preview_type!("IPHONE_65")
    assert_raises(UserError) { h.preview_type!("APP_IPHONE_67") }
  end
end

class PreviewStateTest < Minitest::Test
  def with_file
    Dir.mktmpdir do |d|
      f = File.join(d, "drop.mp4")
      File.binwrite(f, "ABCDEFG")
      yield f
    end
  end

  # Apple deprecated assetDeliveryState: when the video state says COMPLETE
  # the lane goes on even if the asset state never moves.
  def test_video_state_alone_decides
    asc = FakeASC.new(processing_polls: 1, asset_state: "UPLOAD_COMPLETE")
    with_file { |f| asc.upload_app_preview!("S67", f, "00:00:01:15") }
    assert_equal [30], asc.sleeps
  end

  def test_failed_asset_state_still_stops
    asc = FakeASC.new(processing_polls: 0, asset_state: "FAILED")
    with_file { |f| assert_raises(UserError) { asc.upload_app_preview!("S67", f, "00:00:01:15") } }
  end

  def test_timeout_message_points_at_resume
    asc = FakeASC.new(processing_polls: 100)
    with_file do |f|
      e = assert_raises(UserError) { asc.upload_app_preview!("S67", f, "00:00:01:00", wait_minutes: 1) }
      assert_match(/IRK_PREVIEW_WAIT_MIN=120 \(keep REPLACE=1/, e.message)
      assert_match(/keep REPLACE=1/, e.message)
    end
  end

  def test_failed_part_names_the_record
    asc = FakeASC.new
    asc.fail_part = true
    with_file do |f|
      e = assert_raises(UserError) { asc.upload_app_preview!("S67", f, "00:00:01:00") }
      assert_match(/P1 stays \(AWAITING_UPLOAD\).*IRK_PREVIEW_ID=P1/, e.message)
    end
  end

  def test_same_file_is_found_by_name_and_checksum
    with_file do |f|
      sum = Digest::MD5.hexdigest("ABCDEFG")
      mine = { "id" => "OLD1", "attributes" => { "fileName" => "drop.mp4", "sourceFileChecksum" => sum } }
      other = { "id" => "OLD2", "attributes" => { "fileName" => "drop.mp4", "sourceFileChecksum" => "different" } }
      h = FakeASC.new
      assert_equal "OLD1", h.preview_same_file([other, mine], f)["id"]
      assert_nil h.preview_same_file([other], f)
    end
  end

  # The resume path: finishing an existing preview sends no upload, only the
  # still, and only after processing completes.
  def test_finish_existing_waits_then_sets_still
    asc = FakeASC.new(processing_polls: 2)
    back = asc.finish_app_preview!("OLD1", "drop.mp4", "00:00:01:15")
    assert_equal "00:00:01:15", back.dig("attributes", "previewFrameTimeCode")
    assert_equal [[:patch, "/v1/appPreviews/OLD1"]], asc.writes.map { |w| w[0, 2] }
    assert_empty asc.parts
  end

  def test_finish_skips_patch_when_still_already_right
    asc = FakeASC.new(processing_polls: 0)
    asc.finish_app_preview!("OLD1", "drop.mp4", "00:00:01:15")
    asc.finish_app_preview!("OLD1", "drop.mp4", "00:00:01:15")
    assert_equal 1, asc.writes.size
  end
end

# The real preview_put_part against a stubbed Net::HTTP.
class PutPartTest < Minitest::Test
  Res = Struct.new(:code)

  def run_part(code, op)
    seen = {}
    fake_start = lambda do |host, port, **opts, &blk|
      seen[:host], seen[:port], seen[:ssl] = host, port, opts[:use_ssl]
      http = Object.new
      http.define_singleton_method(:request) { |req| seen[:req] = req; Res.new(code) }
      blk.call(http)
    end
    Net::HTTP.stub(:start, fake_start) { FakeASC.new.real_put_part(op, "ABCDEFG") }
    seen
  end

  def op(method: "PUT") = { "method" => method, "url" => "https://up.example/part?x=1", "offset" => 4, "length" => 3,
                            "requestHeaders" => [{ "name" => "Content-Type", "value" => "video/mp4" }] }

  def test_sends_slice_with_headers
    s = run_part("200", op)
    assert_equal ["up.example", 443, true], [s[:host], s[:port], s[:ssl]]
    assert_kind_of Net::HTTP::Put, s[:req]
    assert_equal "EFG", s[:req].body
    assert_equal "video/mp4", s[:req]["Content-Type"]
  end

  def test_non_2xx_stops
    e = assert_raises(UserError) { run_part("500", op) }
    assert_match(/part at 4 -> 500/, e.message)
  end

  def test_unknown_method_is_a_sentence
    e = assert_raises(UserError) { FakeASC.new.real_put_part(op(method: "PATCH"), "ABCDEFG") }
    assert_match(/knows PUT and POST only/, e.message)
  end
end

# The upload_preview lane itself, run against the fake (stub loader: the lane
# body is lifted out of the Fastfile and run inside the fake). ffprobe is
# replaced by a fixed probe so no real video is needed.
LANE_BODY = SRC[/^  lane :upload_preview do\n(.*?)^  end\n/m, 1] or abort("upload_preview lane not found")
IRK_DEF = SRC[/^def irk\(.*?^end\n/m] or abort("irk not found")
class LaneASC < FakeASC
  def connect! = nil
  def preview_probe(_path) = probe_of
  class_eval(IRK_DEF)
  class_eval("def run_upload_preview\n#{LANE_BODY.gsub(/\bUI\./, 'ui.').gsub(/^(\s*)next\b/, '\1return')}\nend")
end

class UploadPreviewLaneTest < Minitest::Test
  def run_lane(env, **fake)
    Dir.mktmpdir do |d|
      f = File.join(d, "drop.mp4")
      File.binwrite(f, "ABCDEFG")
      sum = Digest::MD5.hexdigest("ABCDEFG")
      fake[:existing_previews]&.each { |pv| pv["attributes"]["sourceFileChecksum"] = sum if pv["attributes"].delete("same") }
      keys = env.merge("IRK_PREVIEW" => f, "IRK_POSTER" => "1.5", "IRK_APP_ID" => "com.example.app")
      old = keys.keys.to_h { |k| [k, ENV[k]] }
      keys.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
      asc = LaneASC.new(**fake)
      begin
        yield asc
      ensure
        old.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
      end
      asc
    end
  end

  def same_pv(id) = { "id" => id, "attributes" => { "fileName" => "drop.mp4", "same" => true } }
  def old_pv(id) = { "id" => id, "attributes" => { "fileName" => "old.mp4" } }

  # Finding 1: a REPLACE run timed out, the rerun (with REPLACE) must remove the old video.
  def test_rerun_with_replace_removes_the_other_previews
    run_lane({ "REPLACE" => "1" }, existing_previews: [old_pv("OLD1"), same_pv("OLD2")], processing_polls: 0) do |asc|
      asc.run_upload_preview
      deletes = asc.writes.select { |c| c[0] == :delete }.map { |c| c[1] }
      assert_equal ["/v1/appPreviews/OLD1"], deletes
      assert asc.writes.none? { |c| c[0] == :post }, "no second upload"
    end
  end

  # Finding 1, no REPLACE: succeeds but names the leftover with its id.
  def test_rerun_without_replace_names_the_leftover
    run_lane({ "REPLACE" => nil }, existing_previews: [old_pv("OLD1"), same_pv("OLD2")], processing_polls: 0) do |asc|
      asc.run_upload_preview
      assert asc.writes.none? { |c| c[0] == :delete }
      assert asc.ui.log.any? { |l| l.start_with?("!") && l.include?("remove_preview IRK_PREVIEW_ID=OLD1") }
    end
  end

  # Finding 2: the failure message names the failed record, never a bare remove_preview.
  def test_processing_failure_message_names_the_record
    run_lane({ "REPLACE" => "1" }, existing_previews: [old_pv("OLD1")], fail_processing: true) do |asc|
      e = assert_raises(UserError) { asc.run_upload_preview }
      assert_match(/remove_preview IRK_PREVIEW_ID=P1/, e.message)
      assert asc.writes.none? { |c| c[0] == :delete }, "old working video stays"
    end
  end

  def test_bad_wait_is_refused_before_any_call
    run_lane({ "IRK_PREVIEW_WAIT_MIN" => "abc" }) do |asc|
      assert_raises(UserError) { asc.run_upload_preview }
      assert_empty asc.calls
    end
  end

  def test_first_upload_on_empty_set
    run_lane({ "REPLACE" => nil }, existing: 0, processing_polls: 0) do |asc|
      asc.run_upload_preview
      assert asc.writes.any? { |c| c[0] == :post && c[1] == "/v1/appPreviews" }
    end
  end
end
