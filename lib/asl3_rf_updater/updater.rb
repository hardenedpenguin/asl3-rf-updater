# frozen_string_literal: true

#
# Core RF system update logic for AllStarLink nodes.
# Copyright (c) 2026 Jory A. Pratt, W5GLE <geekypenguin@gmail.com>
#

require 'English'
require 'fileutils'
require 'json'
require 'open3'
require 'time'

require_relative 'config'

module ASL3RFUpdater
  class Updater
    APT_GET = '/usr/bin/apt-get'
    ASL_TTS = 'asl-tts'
    SYSTEMCTL = '/usr/bin/systemctl'
    SYSTEMD_RUN = '/usr/bin/systemd-run'
    UPGRADE_UNIT = 'asl3-rf-updater-upgrade'
    REBOOT_REQUIRED = '/var/run/reboot-required'
    ASTERISK_POLL_INTERVAL = 5

    APT_ENV = {
      'DEBIAN_FRONTEND' => 'noninteractive',
      'APT_LISTCHANGES_FRONTEND' => 'none',
      'NEEDRESTART_MODE' => 'l'
    }.freeze

    # Keep existing config files; with no terminal a conffile prompt would
    # otherwise abort dpkg partway through the upgrade.
    DPKG_CONF_OPTIONS = [
      '-o', 'Dpkg::Options::=--force-confdef',
      '-o', 'Dpkg::Options::=--force-confold'
    ].freeze

    def initialize(config = Config.load, clock: -> { Time.now.to_i })
      @config = config
      @clock = clock
    end

    attr_reader :config

    def check
      log_banner('check requested')

      result = with_lock do
        clear_pending
        speak('Node update check in progress.')

        unless apt_success?(apt_update)
          speak('Update check failed. See the updater log.')
          log('apt-get update returned an error.')
          next 1
        end

        count = available_upgrades
        unless count
          speak('Unable to count pending updates. See the updater log.')
          next 1
        end

        log("Upgradable packages: #{count}")
        next announce_up_to_date if count.zero?

        write_pending(count)
        speak("#{count_wording(count)} #{approval_instructions}")
        0
      end

      result.nil? ? report_busy('Update check') : result
    end

    def approve
      log_banner('approve requested')
      return report_busy('Approval') if upgrade_running?

      result = with_lock do
        pending = read_pending
        next reject_no_pending unless pending
        next reject_expired(pending) if expired?(pending)

        # Consume the request before installing so it cannot be approved twice.
        clear_pending
        speak("Installing #{plural(pending['count'], 'package upgrade')}. Please stand by.")
        start_upgrade_unit
      end

      result.nil? ? report_busy('Approval') : result
    end

    def cancel
      log_banner('cancel requested')

      if read_pending
        clear_pending
        speak('Pending upgrade cancelled. Nothing was installed.')
        log('Removed pending request.')
      else
        speak('Nothing to cancel.')
        log('Cancel ignored; nothing pending.')
      end
      0
    end

    def run_upgrade
      log_banner('run-upgrade started')

      with_lock(blocking: true) do
        status = apt_upgrade
        asterisk_restarted = !wait_for_asterisk
        sleep(ASTERISK_POLL_INTERVAL * 2) if asterisk_restarted

        if apt_success?(status)
          announce_upgrade_complete
          0
        else
          speak('Upgrade failed. See the updater log.')
          log("apt-get #{config.upgrade_mode} exited with status #{status.exitstatus}.")
          status.exitstatus || 1
        end
      end
    end

    def status
      pending = read_pending
      lines = [node_status]
      config.dtmf_codes.each { |action, code| lines << "#{action.capitalize}: *#{code}" }
      lines << "Confirmation timeout: #{config.confirm_timeout} seconds"
      lines << "Upgrade mode: #{config.upgrade_mode}"
      lines << "Upgrade running: #{upgrade_running? ? 'yes' : 'no'}"
      lines << pending_status(pending)
      lines.join("\n")
    end

    def count_upgrades(simulate_output)
      simulate_output.each_line.count { |line| line.start_with?('Inst ') }
    end

    def spoken_code(code)
      "star #{code.chars.join(' ')}"
    end

    def read_pending
      return nil unless File.file?(pending_path)

      data = JSON.parse(File.read(pending_path))
      return data if data['requested_at'].is_a?(Integer) && data['count'].is_a?(Integer)

      log('Discarding invalid pending request.')
      clear_pending
      nil
    rescue JSON::ParserError, SystemCallError
      clear_pending
      nil
    end

    def write_pending(count)
      ensure_state_dir
      tmp = "#{pending_path}.tmp"
      File.open(tmp, File::WRONLY | File::CREAT | File::TRUNC, 0o600) do |f|
        f.write(JSON.generate('requested_at' => @clock.call, 'count' => count))
      end
      File.rename(tmp, pending_path)
    end

    def clear_pending
      FileUtils.rm_f(pending_path)
    end

    def expired?(pending)
      age = @clock.call - pending['requested_at']
      age.negative? || age > config.confirm_timeout
    end

    def speak(text)
      log("Speak: #{text}")
      nodes = announce_nodes
      if nodes.empty?
        log('WARNING: No local node found and NODE is not set; skipping announcement.')
        return false
      end

      nodes.map { |node| speak_on(node, text) }.all?
    end

    # An OS upgrade affects every node on the box, so with no NODE set every
    # local node hears the announcements.
    def announce_nodes
      config.node ? [config.node] : local_nodes
    end

    def parse_local_nodes(output)
      output.each_line.map(&:strip).grep(/\A\d{1,10}\z/).uniq
    end

    def log(message)
      log_io.puts("#{Time.now.iso8601} #{message}")
      log_io.flush
      $stderr.puts(message) if $stderr.tty? && log_io != $stderr
    end

    private

    def pending_path
      File.join(config.state_dir, 'pending.json')
    end

    def lock_path
      File.join(config.state_dir, 'apt.lock')
    end

    def ensure_state_dir
      FileUtils.mkdir_p(config.state_dir, mode: 0o700)
    end

    # Yields while holding the updater lock. Returns nil without yielding when
    # the lock is held elsewhere and blocking is false.
    def with_lock(blocking: false)
      ensure_state_dir
      File.open(lock_path, File::RDWR | File::CREAT, 0o600) do |lock|
        flags = blocking ? File::LOCK_EX : (File::LOCK_EX | File::LOCK_NB)
        return nil unless lock.flock(flags)

        yield
      end
    end

    def report_busy(what)
      speak('An update is already in progress. Try again later.')
      log("#{what} refused; updater lock or upgrade unit busy.")
      1
    end

    def reject_no_pending
      speak('No upgrade is waiting for approval. Run an update check first.')
      log('Approve ignored; nothing pending.')
      1
    end

    def reject_expired(pending)
      clear_pending
      speak('Approval window closed. Run an update check again.')
      log("Approve refused; request is #{@clock.call - pending['requested_at']} seconds old.")
      1
    end

    def announce_up_to_date
      speak('All packages are current. Nothing to install.')
      0
    end

    def announce_upgrade_complete
      if File.exist?(REBOOT_REQUIRED)
        speak('Upgrade finished. Reboot required.')
        log('Upgrade finished; /var/run/reboot-required present.')
      else
        speak('Upgrade finished. No reboot needed.')
        log('Upgrade finished; no reboot needed.')
      end
    end

    def node_status
      return "Node: #{config.node}" if config.node

      nodes = local_nodes
      "Nodes: all local (#{nodes.empty? ? 'none found' : nodes.join(', ')})"
    end

    def pending_status(pending)
      return 'Pending request: none' unless pending

      remaining = config.confirm_timeout - (@clock.call - pending['requested_at'])
      return 'Pending request: expired' if remaining.negative?

      "Pending request: #{plural(pending['count'], 'update')}, #{remaining} seconds left to approve"
    end

    def count_wording(count)
      count == 1 ? 'One package can be upgraded.' : "#{count} packages can be upgraded."
    end

    def approval_instructions
      codes = config.dtmf_codes
      "Press #{spoken_code(codes['approve'])} within #{config.confirm_timeout} seconds to install, " \
        "or #{spoken_code(codes['cancel'])} to cancel."
    end

    def plural(count, noun)
      count == 1 ? "1 #{noun}" : "#{count} #{noun}s"
    end

    def local_nodes
      output, status = Open3.capture2e('asterisk', '-rx', 'rpt localnodes', stdin_data: '')
      return parse_local_nodes(output) if status.success?

      log("asterisk -rx 'rpt localnodes' failed:\n#{output}")
      []
    rescue SystemCallError => e
      log("asterisk -rx 'rpt localnodes' failed: #{e.message}")
      []
    end

    def speak_on(node, text)
      ok = system(*tts_command(node, text), in: File::NULL, out: log_io, err: log_io)
      log("WARNING: TTS failed on node #{node}: #{text}") unless ok
      ok
    end

    def tts_command(node, text)
      cmd = [ASL_TTS, '-n', node, '-t', text]
      Process.euid.zero? ? ['runuser', '-u', 'asterisk', '--', *cmd] : cmd
    end

    def apt_lock_options
      ['-o', "DPkg::Lock::Timeout=#{config.apt_lock_timeout}"]
    end

    def apt_update
      run_logged([APT_GET, '-q', *apt_lock_options, 'update'])
    end

    def apt_upgrade
      run_logged([APT_GET, '-q', '-y', *apt_lock_options, *DPKG_CONF_OPTIONS, config.upgrade_mode])
    end

    def available_upgrades
      output, status = Open3.capture2e(APT_ENV, APT_GET, '-s', '-q', config.upgrade_mode, stdin_data: '')
      unless status.success?
        log("apt-get -s #{config.upgrade_mode} failed:\n#{output}")
        return nil
      end
      count_upgrades(output)
    rescue SystemCallError => e
      log("apt-get -s #{config.upgrade_mode} failed: #{e.message}")
      nil
    end

    def run_logged(cmd)
      system(APT_ENV, *cmd, in: File::NULL, out: log_io, err: log_io)
      $CHILD_STATUS
    end

    def apt_success?(status)
      status&.success? || false
    end

    def upgrade_running?
      system(SYSTEMCTL, 'is-active', '--quiet', "#{UPGRADE_UNIT}.service", out: File::NULL, err: File::NULL)
    end

    # Upgrading asl3-asterisk restarts asterisk.service. DTMF commands run in
    # that service's cgroup, so apt must run in its own unit or systemd kills
    # dpkg mid-upgrade.
    def start_upgrade_unit
      ok = system(SYSTEMD_RUN, "--unit=#{UPGRADE_UNIT}", '--collect', '--quiet',
                  "--description=#{UPGRADE_UNIT}", Config::BIN_PATH, 'run-upgrade',
                  in: File::NULL, out: log_io, err: log_io)
      if ok
        log("Started #{UPGRADE_UNIT}.service.")
        return 0
      end

      speak('Upgrade could not start. See the updater log.')
      log("systemd-run failed to start #{UPGRADE_UNIT}.service.")
      1
    end

    # Returns true if Asterisk answered immediately, false if we had to wait.
    def wait_for_asterisk
      deadline = Time.now + config.asterisk_wait
      first = true
      loop do
        return first if asterisk_ready?
        return false if Time.now >= deadline

        first = false
        sleep(ASTERISK_POLL_INTERVAL)
      end
    end

    def asterisk_ready?
      system('asterisk', '-rx', 'core waitfullybooted', out: File::NULL, err: File::NULL)
    end

    def log_banner(title)
      log('-' * 60)
      log(title)
    end

    def log_io
      @log_io ||= open_log
    end

    def open_log
      File.open(config.log_file, File::WRONLY | File::APPEND | File::CREAT, 0o640)
    rescue SystemCallError
      $stderr
    end
  end
end
