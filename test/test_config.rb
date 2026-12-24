# frozen_string_literal: true

require 'minitest/autorun'
require 'tempfile'
require_relative '../lib/asl3_rf_updater/config'

class ASL3RFUpdaterConfigTest < Minitest::Test
  def write_tmp(text)
    file = Tempfile.new('asl3-rf-updater')
    file.write(text)
    file.flush
    file
  end

  def test_reads_default_file
    file = write_tmp(<<~CONF)
      # comment
      NODE="12345"
      CONFIRM_TIMEOUT=300
      UPGRADE_MODE=full-upgrade
      LOG_FILE=/tmp/x.log
    CONF
    config = ASL3RFUpdater::Config.load(file.path)
    assert_equal '12345', config.node
    assert_equal 300, config.confirm_timeout
    assert_equal 'dist-upgrade', config.upgrade_mode
    assert_equal '/tmp/x.log', config.log_file
  ensure
    file&.close!
  end

  def test_missing_file_uses_defaults
    config = ASL3RFUpdater::Config.load('/nonexistent/asl3-rf-updater')
    assert_nil config.node
    assert_equal 120, config.confirm_timeout
    assert_equal 'upgrade', config.upgrade_mode
  end

  def test_invalid_values_fall_back
    config = ASL3RFUpdater::Config.new(ASL3RFUpdater::Config::DEFAULTS.merge(
                                         node: '12ab', confirm_timeout: nil, upgrade_mode: 'autoremove'
                                       ))
    assert_nil config.node
    assert_equal 120, config.confirm_timeout
    assert_equal 'upgrade', config.upgrade_mode
  end

  def test_confirm_timeout_is_clamped
    low = ASL3RFUpdater::Config.new(ASL3RFUpdater::Config::DEFAULTS.merge(confirm_timeout: 5))
    high = ASL3RFUpdater::Config.new(ASL3RFUpdater::Config::DEFAULTS.merge(confirm_timeout: 5000))
    assert_equal 30, low.confirm_timeout
    assert_equal 900, high.confirm_timeout
  end

  def test_parse_dtmf_codes_from_rpt_include
    text = <<~CONF
      [functions](+)
      ; 860 = cmd,/usr/sbin/asl3-rf-updater check
      817 = cmd,/usr/sbin/asl3-rf-updater check ; custom
      A5=cmd,/usr/sbin/asl3-rf-updater approve
      862 = cmd,/usr/sbin/asl3-rf-updater cancel
      1 = ilink,1
    CONF
    codes = ASL3RFUpdater::Config.parse_dtmf_codes(text)
    assert_equal({ 'check' => '817', 'approve' => 'A5', 'cancel' => '862' }, codes)
  end

  def test_dtmf_codes_default_when_conf_missing
    config = ASL3RFUpdater::Config.new(ASL3RFUpdater::Config::DEFAULTS.merge(dtmf_conf: '/nonexistent'))
    assert_equal ASL3RFUpdater::Config::DEFAULT_CODES, config.dtmf_codes
  end

  def test_valid_node
    assert ASL3RFUpdater::Config.valid_node?('1999')
    refute ASL3RFUpdater::Config.valid_node?('12345678901')
    refute ASL3RFUpdater::Config.valid_node?('-1')
    refute ASL3RFUpdater::Config.valid_node?(nil)
  end
end
