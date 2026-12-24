#!/usr/bin/ruby
# frozen_string_literal: true

#
# asl3-rf-updater - Check for and approve system updates over RF via DTMF
# Copyright (c) 2026 Jory A. Pratt, W5GLE <geekypenguin@gmail.com>
#

lib_dir = File.expand_path('lib', __dir__)
lib_dir = '/usr/lib/asl3-rf-updater' unless File.directory?(File.join(lib_dir, 'asl3_rf_updater'))
$LOAD_PATH.unshift(lib_dir)

require 'asl3_rf_updater/config'
require 'asl3_rf_updater/updater'

# Only these actions are granted to the asterisk user in sudoers.
DTMF_ACTIONS = %w[check approve cancel].freeze

def print_usage(program_name)
  $stderr.puts "Usage: #{program_name} <action> [arguments]"
  $stderr.puts ''
  $stderr.puts 'DTMF actions (run as root; the asterisk user is re-run through sudo):'
  $stderr.puts '  check            - Refresh package lists and announce available updates'
  $stderr.puts '  approve          - Install updates found by the last check'
  $stderr.puts '  cancel           - Discard the pending upgrade request'
  $stderr.puts ''
  $stderr.puts 'Administration (root only):'
  $stderr.puts '  status           - Show configuration and any pending request'
end

def escalate!(action)
  return if Process.euid.zero?

  exec('sudo', '-n', ASL3RFUpdater::Config::BIN_PATH, action)
rescue SystemCallError => e
  $stderr.puts "Failed to run sudo #{ASL3RFUpdater::Config::BIN_PATH} #{action}: #{e.message}"
  exit 1
end

def require_root!(action)
  return if Process.euid.zero?

  $stderr.puts "#{action} must be run as root"
  exit 1
end

def main
  program_name = File.basename($PROGRAM_NAME)
  action = ARGV.shift

  case action
  when *DTMF_ACTIONS
    escalate!(action)
    exit ASL3RFUpdater::Updater.new.public_send(action)
  when 'run-upgrade'
    require_root!(action)
    exit ASL3RFUpdater::Updater.new.run_upgrade
  when 'status'
    require_root!(action)
    puts ASL3RFUpdater::Updater.new.status
  else
    print_usage(program_name)
    exit 1
  end
end

main if __FILE__ == $PROGRAM_NAME
