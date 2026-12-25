# Simulate model state and host errors with real operations and a private journal.
require_relative 'host'
m = Sketchup.active_model
class << m
  attr_accessor :bodies, :commits, :aborts

  def start_operation(*)
    @prior = @bodies.dup
    true
  end
  def commit_operation
    @commits += 1
    true
  end
  def abort_operation
    @bodies = @prior
    @aborts += 1
    true
  end
end
m.bodies, m.commits, m.aborts = [:protected], 0, 0
op = TielSketch::Operations.new(m, 'a', 'b')
32.times do |i|
  key = format('%032x', i+1)
  journal = TielSketch::Journal.new(key)
  journal.record('pending', 'a')
  prior = m.bodies.dup
  begin
    op.transaction('fixture') do
      m.bodies << i
      case i % 4
      when 0 then raise NoMemoryError, 'injected allocator failure'
      when 1 then raise IOError, 'injected write failure'
      when 2 then { response: 'x' * 650_001 }
      else { ok: true }
      end
    end
    journal.record('committed', 'a')
    raise IOError, 'lost acknowledgement'
  rescue NoMemoryError, IOError, TielSketch::Fault
    # Reconcile a lost acknowledgement by journal lookup and native-state comparison.
    if i % 4 == 3
      raise unless journal.status['status'] == 'committed' && m.bodies == prior + [i]
    else
      raise unless m.bodies == prior && journal.status['status'] == 'pending'
      journal.record('refused_or_aborted', 'a')
    end
  end
  begin
    TielSketch::Journal.new(key).record('pending', 'a')
    raise 'duplicate not refused'
  rescue TielSketch::Fault => e
    raise unless e.message == 'DUPLICATE'
  end
end
raise unless m.commits == 8 && m.aborts == 24 && m.bodies.size == 9 && m.bodies.first == :protected
puts 'PASS 8 reconciled, 24 aborted, 32 duplicates refused'
