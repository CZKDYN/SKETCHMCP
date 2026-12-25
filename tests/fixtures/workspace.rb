require 'tmpdir'
%w[settings geometry project_files workspace revisions].each { |f| require_relative "../../sketchup_extension/tielsketch/#{f}" }
module Sketchup
  def self.active_model = @active
  def self.activate(m) = @active = m
end
class Saved
  attr_accessor :path, :dirty, :checkpoint_serial
  def initialize(path)
    @path = path
  end
  def active_path = nil
  def modified? = !!dirty
  def saving_copy = yield
  def save_copy(path) = File.binwrite(path, 'snapshot' * 100)
end
def refused(code)
  yield
  raise "expected #{code}"
rescue TielSketch::Fault => e
  raise unless e.message == code
end
def workspace(m)
  Sketchup.activate(m)
  TielSketch::Workspace.new(m, 'abc', m)
end
f = TielSketch::ProjectFiles
TielSketch::Storage.check!
Dir.mktmpdir do |d|
  root = "#{d}/Projects"
  File.write(File.join(TielSketch::Storage.runtime, 'workspace-root.txt'), root, mode: 'wx')
  path = "#{d}/Shelter.skp"
  bytes = 'clean' * 100
  File.binwrite(path, bytes)
  m = Saved.new(path)
  w = workspace(m)
  refused('WORKING_REQUIRED') { w.authorize! }
  a = w.enroll
  raise unless a == workspace(m).enroll && File.binread(a[:working]) == bytes
  refused('WORKING_REQUIRED') { w.authorize! }
  copy = Saved.new(a[:working])
  raise unless workspace(copy).authorize!.working?
  raise unless f.slug('NUL') == '_NUL' && f.slug('A? B.') == 'A_ B'
  ['../x', 'a:b', '/outside', 'CON', 'dir/..', 'LPT2.txt', 'dir\\escape'].each do |n|
    refused('PROJECT_CONFLICT') { w.file(n) }
  end
  refused('UNSAFE_ROOT') { w.file('a' * 255) }
  target = w.file(w.revision_path(1))
  File.binwrite(target, bytes)
  raise unless w.next_number == 2 && w.revision_path(1002).end_with?('_v1002.skp')
  refused('NAME_CONFLICT') { w.publish(w.revision_path(1).upcase.sub('REVISIONS','Revisions'), from: path) }
  raise unless w.summary[:bytes] >= bytes.size * 3
  w.locked { refused('BUSY') { workspace(copy).locked { raise 'concurrent writer' } } }
  Dir.mkdir("#{d}/two")
  twin = "#{d}/two/Shelter.skp"
  File.binwrite(twin,bytes)
  other = Saved.new(twin)
  enrolled = workspace(other).enroll
  raise if enrolled[:project_id] == a[:project_id]
  File.rename(enrolled[:project], "#{root}/Renamed 台")
  raise unless workspace(other).enroll[:project_id] == enrolled[:project_id]
  File.binwrite(twin,'external change')
  refused('PROJECT_CONFLICT') { workspace(other) }
  unicode = "#{d}/São José 配電.skp"
  File.binwrite(unicode,bytes)
  raise unless workspace(Saved.new(unicode)).enroll[:working].include?('配電')
  Sketchup.activate(m)
  m.dirty = true
  refused('SNAPSHOT_REQUIRED') { workspace(m).enroll }
  b = workspace(m).enroll(snapshot: true)
  raise unless File.binread(path) == bytes && File.binread(b[:working]) == 'snapshot' * 100
  refused('WORKING_REQUIRED') { workspace(copy).authorize! }
  mounted = Saved.new(b[:working])
  def mounted.revision = 1
  wr = workspace(mounted)
  key = SecureRandom.hex(16)
  out = wr.edit(key, 'fixture', nil, nil, [], -> { true }) { { validation: true } }
  raise unless out[:state] == 'REVISION_VERIFIED' && out[:number] == 2 && wr.revision(2)['parent'] == 0
  raise unless workspace(mounted).recover(key)[:number] == 2
  refused('NAME_CONFLICT') { wr.edit(key, 'fixture', nil, nil, [], -> { true }) { raise 'duplicate' } }
  mounted.dirty = true
  def mounted.serial = 2
  def mounted.dirty_at = TielSketch.now - 601
  def mounted.transaction = true
  raise if wr.due?
  refused('BUSY') { wr.checkpoint! }
  def mounted.transaction = false
  raise unless wr.due? && wr.checkpoint!['kind'] == 'checkpoint'
  raise if wr.due?
  raise unless wr.checkpoint![:state] == 'UNCHANGED'
  File.rename(wr.file('Backups'), wr.file('Backups.held'))
  refused('BACKUP_FAILED') do
    wr.edit(SecureRandom.hex(16), 'fixture', nil, nil, [], -> { true }) { raise 'must not mutate' }
  end
  File.rename(wr.file('Backups.held'), wr.file('Backups'))
  run = SecureRandom.hex(16)
  r = wr.edit(run, 'fixture', nil, nil, [], -> { true }) do
    File.rename(wr.file('Metadata/revisions'), wr.file('Metadata/revisions.held'))
    { validation: true }
  end
  raise unless r[:state] == 'RECOVERY_REQUIRED' && r[:number] == 3
  original = f.hash_file(wr.file(wr.revision_path(3)))
  File.rename(wr.file('Metadata/revisions.held'), wr.file('Metadata/revisions'))
  fresh = TielSketch::Workspace.new(mounted, 'after_restart', mounted)
  raise unless fresh.recover(run)[:number] == 3 && fresh.revision(3)['output']['sha256'] == original
  raise unless fresh.recover(run)[:number] == 3 && fresh.index['revisions'] == [2, 3]
  manifest = wr.file(wr.manifest_path(2))
  File.binwrite(manifest, '{}')
  refused('PROJECT_CONFLICT') { wr.revision(2) }
  File.binwrite(b[:working], 'conflict')
  refused('PROJECT_CONFLICT') { workspace(m) }
end
