# frozen_string_literal: true

#
# Runtime configuration for asl3-rf-updater.
# Copyright (c) 2026 Jory A. Pratt, W5GLE <geekypenguin@gmail.com>
#

module ASL3RFUpdater
  class Config
    PATH = '/etc/default/asl3-rf-updater'
    DTMF_CONF = '/etc/asterisk/custom/rpt/asl3-rf-updater.conf'
    BIN_PATH = '/usr/sbin/asl3-rf-updater'

    DEFAULT_CODES = {
      'check' => '860',
      'approve' => '861',
      'cancel' => '862'
    }.freeze

    UPGRADE_MODES = {
      'upgrade' => 'upgrade',
      'dist-upgrade' => 'dist-upgrade',
      'full-upgrade' => 'dist-upgrade'
    }.freeze

    MIN_CONFIRM_TIMEOUT = 30
    MAX_CONFIRM_TIMEOUT = 900

    DEFAULTS = {
      node: nil,
      confirm_timeout: 120,
      upgrade_mode: 'upgrade',
      log_file: '/var/log/asl3-rf-updater.log',
      state_dir: '/run/asl3-rf-updater',
      apt_lock_timeout: 120,
      asterisk_wait: 180,
      dtmf_conf: DTMF_CONF
    }.freeze

    def self.load(path = PATH, overrides = {})
      new(DEFAULTS.merge(read_file(path)).merge(overrides))
    end

    def self.read_file(path)
      return {} unless File.readable?(path)

      config = {}
      File.readlines(path, chomp: true).each do |line|
        line = line.strip
        next if line.empty? || line.start_with?('#')

        key, value = line.split('=', 2)
        next unless key && value

        apply_setting(config, key.strip, unquote(value.strip))
      end
      config
    rescue StandardError => e
      warn "Warning: Could not read #{path}: #{e.message}"
      {}
    end

    def self.unquote(value)
      value.sub(/\A(["'])(.*)\1\z/, '\2')
    end

    def self.apply_setting(config, key, value)
      case key
      when 'NODE'
        config[:node] = value
      when 'CONFIRM_TIMEOUT'
        config[:confirm_timeout] = Integer(value, exception: false)
      when 'UPGRADE_MODE'
        config[:upgrade_mode] = value.downcase
      when 'LOG_FILE'
        config[:log_file] = value
      when 'APT_LOCK_TIMEOUT'
        config[:apt_lock_timeout] = Integer(value, exception: false)
      when 'ASTERISK_WAIT'
        config[:asterisk_wait] = Integer(value, exception: false)
      end
    end

    def self.valid_node?(node)
      node.is_a?(String) && node.match?(/\A\d{1,10}\z/)
    end

    def initialize(settings)
      @settings = settings
    end

    def [](key)
      @settings[key]
    end

    def node
      node = @settings[:node].to_s.strip
      self.class.valid_node?(node) ? node : nil
    end

    def confirm_timeout
      value = @settings[:confirm_timeout] || DEFAULTS[:confirm_timeout]
      value.clamp(MIN_CONFIRM_TIMEOUT, MAX_CONFIRM_TIMEOUT)
    end

    def apt_lock_timeout
      [@settings[:apt_lock_timeout] || DEFAULTS[:apt_lock_timeout], 0].max
    end

    def asterisk_wait
      [@settings[:asterisk_wait] || DEFAULTS[:asterisk_wait], 0].max
    end

    def upgrade_mode
      UPGRADE_MODES.fetch(@settings[:upgrade_mode].to_s, 'upgrade')
    end

    def log_file
      @settings[:log_file]
    end

    def state_dir
      @settings[:state_dir]
    end

    # DTMF codes are read from the rpt include so spoken instructions always
    # match what the node actually listens for.
    def dtmf_codes
      @dtmf_codes ||= DEFAULT_CODES.merge(self.class.parse_dtmf_codes(dtmf_conf_text))
    end

    def self.parse_dtmf_codes(text)
      codes = {}
      text.each_line do |line|
        body = line.sub(/;.*/, '').strip
        match = body.match(%r{\A([0-9A-D*#]+)\s*=\s*cmd\s*,\s*\S*/asl3-rf-updater\s+(check|approve|cancel)\s*\z}i)
        codes[match[2].downcase] ||= match[1] if match
      end
      codes
    end

    private

    def dtmf_conf_text
      path = @settings[:dtmf_conf]
      File.readable?(path) ? File.read(path) : ''
    rescue StandardError
      ''
    end
  end
end
