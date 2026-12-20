# Offline test for presubmit_verdict! in fastlane/Fastfile (hq #373). No
# fastlane, no doctor and no network: the method is lifted out of the
# Fastfile and fed the doctor outputs from the principal-engineer's 12-19
# fail-open probe. Run: ruby test/presubmit_verdict_test.rb
require "minitest/autorun"
require "json"

SRC = File.read(File.expand_path("../fastlane/Fastfile", __dir__))
DEF = SRC[/^def presubmit_verdict!.*?^end\n/m] or abort("presubmit_verdict! not found in Fastfile")

class UserError < StandardError; end

class Gate
  attr_reader :log
  def initialize = @log = []
  def ui = self
  def message(s) = @log << s
  def success(s) = @log << "OK " + s
  def important(s) = @log << "! " + s
  def error(s) = @log << "E " + s
  def user_error!(s) = raise(UserError, s)
  def text = @log.join("\n")
end
Gate.class_eval(DEF.gsub(/\bUI\./, "ui."))

class PresubmitVerdictTest < Minitest::Test
  def run_gate(out, exit_code = 0, dry: false)
    g = Gate.new
    g.presubmit_verdict!(out, "", exit_code, dry: dry)
    g
  end

  def row(status, check = "listing.x") = { "check" => check, "status" => status, "summary" => "s #{status}" }
  def report(*rows) = JSON.generate({ "findings" => rows })

  def test_fail_row_stops_with_fix
    e = assert_raises(UserError) { run_gate(report(row("fail").merge("fix" => "do it")), 1) }
    assert_includes e.message, "1 blocking issue"
  end

  def test_not_json_stops
    assert_raises(UserError) { run_gate("Traceback (most recent call last):", 1) }
  end

  def test_empty_findings_stops
    e = assert_raises(UserError) { run_gate(report) }
    assert_includes e.message, "did not run cleanly"
  end

  def test_no_findings_key_stops
    assert_raises(UserError) { run_gate("{}") }
  end

  def test_json_list_stops
    assert_raises(UserError) { run_gate("[]") }
  end

  def test_nonzero_exit_without_fail_row_stops
    e = assert_raises(UserError) { run_gate(report(row("ok")), 3) }
    assert_includes e.message, "exit 3"
  end

  def test_empty_report_stops_even_in_dry_runs
    assert_raises(UserError) { run_gate(report, 0, dry: true) }
  end

  def test_skip_rows_are_shown_and_counted
    g = run_gate(report(row("ok"), row("skip", "readiness.localizations")))
    assert_includes g.text, "NOT CHECKED readiness.localizations"
    assert_includes g.text, "1 not checked"
  end

  def test_clean_report_passes_with_counts
    g = run_gate(report(row("ok"), row("warn")))
    assert_includes g.text, "OK pre-submit gate: no blocking issues (1 warning(s), 0 not checked)"
  end

  def test_dry_run_reports_but_does_not_stop_on_fail_rows
    g = run_gate(report(row("fail")), 1, dry: true)
    assert_includes g.text, "a real run would STOP here"
  end
end
