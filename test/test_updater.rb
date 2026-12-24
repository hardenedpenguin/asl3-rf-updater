# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../lib/asl3_rf_updater/updater'

class ASL3RFUpdaterUpdaterTest < Minitest::Test
  FakeStatus = Struct.new(:success, :exitstatus) do
    def success?
      success
    end
  end

  def setup
    @dir = Dir.mktmpdir('asl3-rf-updater-test')
    @now = 1_000_000
    @spoken = []
    config = ASL3RFUpdater::Config.new(ASL3RFUpdater::Config::DEFAULTS.merge(
                                         node: '1999',
                                         state_dir: File.join(@dir, 'state'),
                                         log_file: File.join(@dir, 'test.log'),
                                         dtmf_conf: '/nonexistent'
                                       ))
    @updater = ASL3RFUpdater::Updater.new(config, clock: -> { @now })
  end

  def teardown
    FileUtils.rm_rf(@dir)
  end

  def with_speech(&block)
    @updater.stub(:speak, ->(text) { @spoken << text }, &block)
  end

  def test_count_upgrades_counts_inst_lines
    output = <<~OUT
      Reading package lists...
      Inst libc6 [2.36-9] (2.36-9+deb12u1 Debian:12.5/stable [amd64])
      Inst asl3-asterisk [2:20.9.3] (2:20.10.0 asl3 [amd64])
      Conf libc6 (2.36-9+deb12u1 Debian:12.5/stable [amd64])
    OUT
    assert_equal 2, @updater.count_upgrades(output)
  end

  def test_spoken_code_separates_digits
    assert_equal 'star 8 6 1', @updater.spoken_code('861')
  end

  def test_check_writes_pending_and_announces_instructions
    with_speech do
      @updater.stub(:apt_update, FakeStatus.new(true, 0)) do
        @updater.stub(:available_upgrades, 3) do
          assert_equal 0, @updater.check
        end
      end
    end

    assert_equal({ 'requested_at' => @now, 'count' => 3 }, @updater.read_pending)
    assert_match(/3 packages can be upgraded\. Press star 8 6 1 within 120 seconds to install/, @spoken.last)
    assert_match(/or star 8 6 2 to cancel\.\z/, @spoken.last)
  end

  def test_check_with_no_updates_leaves_no_pending
    with_speech do
      @updater.stub(:apt_update, FakeStatus.new(true, 0)) do
        @updater.stub(:available_upgrades, 0) do
          assert_equal 0, @updater.check
        end
      end
    end

    assert_nil @updater.read_pending
    assert_match(/All packages are current/, @spoken.last)
  end

  def test_check_reports_apt_update_failure
    @updater.write_pending(2)
    with_speech do
      @updater.stub(:apt_update, FakeStatus.new(false, 100)) do
        assert_equal 1, @updater.check
      end
    end

    assert_nil @updater.read_pending
    assert_match(/Update check failed/, @spoken.last)
  end

  def test_check_rejected_while_locked
    FileUtils.mkdir_p(@updater.config.state_dir)
    File.open(File.join(@updater.config.state_dir, 'apt.lock'), File::RDWR | File::CREAT) do |lock|
      lock.flock(File::LOCK_EX)
      with_speech do
        assert_equal 1, @updater.check
      end
    end
    assert_match(/already in progress/, @spoken.last)
  end

  def test_approve_without_pending
    with_speech do
      @updater.stub(:upgrade_running?, false) do
        assert_equal 1, @updater.approve
      end
    end
    assert_match(/No upgrade is waiting/, @spoken.last)
  end

  def test_approve_expired_request_is_cleared
    @updater.write_pending(2)
    @now += 121
    with_speech do
      @updater.stub(:upgrade_running?, false) do
        assert_equal 1, @updater.approve
      end
    end
    assert_nil @updater.read_pending
    assert_match(/Approval window closed/, @spoken.last)
  end

  def test_approve_consumes_request_and_starts_unit
    @updater.write_pending(1)
    @now += 60
    started = false
    with_speech do
      @updater.stub(:upgrade_running?, false) do
        @updater.stub(:start_upgrade_unit, lambda {
          started = true
          0
        }) do
          assert_equal 0, @updater.approve
        end
      end
    end
    assert started
    assert_nil @updater.read_pending
    assert_equal 'Installing 1 package upgrade. Please stand by.', @spoken.last
  end

  def test_approve_rejected_while_upgrade_unit_active
    @updater.write_pending(1)
    with_speech do
      @updater.stub(:upgrade_running?, true) do
        assert_equal 1, @updater.approve
      end
    end
    refute_nil @updater.read_pending
  end

  def test_cancel_clears_pending
    @updater.write_pending(4)
    with_speech { assert_equal 0, @updater.cancel }
    assert_nil @updater.read_pending
    assert_match(/Pending upgrade cancelled/, @spoken.last)
  end

  def test_cancel_without_pending
    with_speech { assert_equal 0, @updater.cancel }
    assert_equal 'Nothing to cancel.', @spoken.last
  end

  def test_invalid_pending_file_is_discarded
    FileUtils.mkdir_p(@updater.config.state_dir)
    File.write(File.join(@updater.config.state_dir, 'pending.json'), '{"count":"lots"}')
    assert_nil @updater.read_pending
    refute File.exist?(File.join(@updater.config.state_dir, 'pending.json'))
  end

  def test_run_upgrade_announces_failure
    with_speech do
      @updater.stub(:apt_upgrade, FakeStatus.new(false, 100)) do
        @updater.stub(:wait_for_asterisk, true) do
          assert_equal 100, @updater.run_upgrade
        end
      end
    end
    assert_match(/Upgrade failed/, @spoken.last)
  end

  def test_run_upgrade_announces_success
    with_speech do
      @updater.stub(:apt_upgrade, FakeStatus.new(true, 0)) do
        @updater.stub(:wait_for_asterisk, true) do
          assert_equal 0, @updater.run_upgrade
        end
      end
    end
    assert_match(/Upgrade finished/, @spoken.last)
  end

  def unset_node_updater
    config = ASL3RFUpdater::Config.new(ASL3RFUpdater::Config::DEFAULTS.merge(
                                         node: '', log_file: File.join(@dir, 'test.log')
                                       ))
    ASL3RFUpdater::Updater.new(config)
  end

  def test_parse_local_nodes_reads_cli_table
    output = "                         \nNode\n----\n546050\n2000\n\n\n"
    assert_equal %w[546050 2000], @updater.parse_local_nodes(output)
  end

  def test_configured_node_overrides_local_nodes
    @updater.stub(:local_nodes, %w[546050 2000]) do
      assert_equal ['1999'], @updater.announce_nodes
    end
  end

  def test_speak_announces_on_every_local_node_without_node
    updater = unset_node_updater
    spoken_on = []
    updater.stub(:local_nodes, %w[546050 2000]) do
      updater.stub(:speak_on, ->(node, _text) { spoken_on << node }) do
        assert updater.speak('hello')
      end
    end
    assert_equal %w[546050 2000], spoken_on
  end

  def test_speak_skips_when_no_node_found
    updater = unset_node_updater
    updater.stub(:local_nodes, []) do
      refute updater.speak('hello')
    end
  end

  def test_status_reports_pending_window
    @updater.write_pending(2)
    @now += 20
    @updater.stub(:upgrade_running?, false) do
      assert_match(/Pending request: 2 updates, 100 seconds left/, @updater.status)
    end
  end
end
