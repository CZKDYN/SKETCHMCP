# frozen_string_literal: true
require 'tmpdir'
%w[settings geometry project_files workspace revisions projects].each do |file|
  require_relative "../../sketchup_extension/tielsketch/#{file}"
end

module Sketchup
  def self.active_model = @active
  def self.activate(model) = @active = model
end

class AuditFile
  attr_accessor :dirty, :checkpoint_serial
  attr_reader :path
  def initialize(path)
    @path = path
  end
  def active_path = nil
  def modified? = !!dirty
  def saving_copy = yield
  def save_copy(path) = File.binwrite(path, 'edited' * 100)
  def transaction = false
  def revision = 3
  def serial = 2
  def dirty_at = TielSketch.now - 601

  def mount
    Sketchup.activate(self)
    TielSketch::Workspace.new(self, 'same-document', self)
  end
end

TielSketch::Storage.check!
Dir.mktmpdir do |dir|
  File.write(File.join(TielSketch::Storage.runtime, 'workspace-root.txt'), "#{dir}/Projects", mode: 'wx')
  source = AuditFile.new("#{dir}/Audit.skp")
  File.binwrite(source.path, 'original' * 100)
  working = AuditFile.new(source.mount.enroll[:working])
  w = working.mount
  edit = lambda do
    w.edit(SecureRandom.hex(16), 'probe', nil, nil, [], -> { true }) { { validation: true } }
  end
  case ARGV.fetch(0)
  when 'preview'
    class TielSketch::Visual
      def initialize(_model, params, _grant)
        @id = params.fetch('capture_id')
      end

      def execute_visual(_name)
        path = File.join(TielSketch::Storage.runtime, "view-#{@id}.png")
        File.binwrite(path, 'preview' * 100)
        { restored: true, sha256: TielSketch::ProjectFiles.hash_file(path) }
      end
    end
    grant = Object.new
    def grant.session = 'test'
    def grant.valid?(*args) = true
    other = File.join(TielSketch::Storage.runtime, 'view-other.png')
    File.binwrite(other, 'other image')
    File.rename(w.file('Screenshots/After'), w.file('Screenshots/held'))
    result = w.image({ 'number' => 1 }, 'After', grant, nil)
    raise unless result['warning'] == 'IMAGE_IO'
    raise 'temporary image leaked' unless Dir.children(TielSketch::Storage.runtime).grep(/\Aview-.*\.png\z/) == [File.basename(other)]
    raise unless File.binread(other) == 'other image'
  when 'report'
    report = w.file('Reports/Audit_v001_report.json')
    File.write(report, '{}', mode: 'wx')
    receipt = edit.call
    raise "occupied report: #{receipt.values_at(:state, :reason, :number)}" unless
      receipt[:state] == 'REVISION_VERIFIED' && receipt[:number] == 2
    raise unless File.read(report) == '{}' && !File.exist?(w.file(w.revision_path(1)))
  when 'checkpoint'
    raise if w.due?
    working.dirty = true
    def working.tools = self
    def working.active_tool_name = 'MoveTool'
    raise unless w.due?
    w.idle!
    raise 'busy tool checkpoint' unless working.mount.index['backups'].empty?
    w.index['pending'] = 'fixture'
    raise if w.due?
    w.index.delete('pending')
    raise unless w.due? && w.checkpoint!['kind'] == 'checkpoint'
    again = working.mount
    raise 'duplicate after re-grant' if again.due? || again.checkpoint![:state] != 'UNCHANGED'
    raise unless again.index['backups'].size == 1
    def working.serial = 3
    raise unless again.due?
  when 'source', 'branch'
    2.times { raise unless edit.call[:state] == 'REVISION_VERIFIED' }
    original = ARGV.first == 'source'
    file = original ? source : AuditFile.new(w.file(w.revision_path(1)))
    file.dirty = true
    result = file.mount.enroll(snapshot: true)
    raise "wrong snapshot parent #{result[:parent]}" unless result[:parent] == (original ? 0 : 1)
    raise unless File.binread(result[:working]) == 'edited' * 100
    raise unless File.binread(source.path) == 'original' * 100
  else raise 'unknown case'
  end
end
