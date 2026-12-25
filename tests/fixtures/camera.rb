require_relative '../../sketchup_extension/tielsketch/settings'
require_relative '../../sketchup_extension/tielsketch/geometry'
require_relative '../../sketchup_extension/tielsketch/camera'
g = TielSketch::Geometry
lens = TielSketch::Lens
corners = [-7,7].product([-2,2],[-3,3])
count = 0
lens::VIEWS.each do |name, off|
  up = %w[top bottom].include?(name) ? g::Y : g::Z
  right, vertical, forward = lens.basis(off, g::ZERO, up)
  [0.6,1,16.0/9].product([true,false]).each do |ratio, y|
    slope = lens.slopes(36,y,ratio)
    distance, height, = lens.fit(corners,g::ZERO,off,up,ratio,12,slope)
    corners.each do |v|
      z = g.dot(v,forward)+distance
      raise unless z > 0
      x, v_y = g.dot(v,right).abs,g.dot(v,vertical).abs
      raise unless [x/z/slope[0],v_y/z/slope[1],x*2/height/ratio,v_y*2/height].max <= 0.760001
      count+=1
    end
  end
end
raise unless count == 576
begin
  lens.basis(g::Z,g::ZERO,g::Z)
  raise
rescue TielSketch::Fault => e
  raise unless e.message=='BAD_CAMERA'
end
class FakeView
  attr_accessor :camera
  def refresh = true
end
class MockCamera < TielSketch::CameraRig
  def state(c = @view.camera) = { eye_mm: [c,0,0] }
  def rebuild(data) = data.fetch(:eye_mm).first
  def frame(*)
    @view.camera = 5
    state
  end
end
view = FakeView.new
view.camera = 2
rig = MockCamera.new(view)
begin
  rig.temporary({'view'=>'top'},nil){ raise 'simulated writer error' }
rescue RuntimeError => e
  raise unless e.message == 'simulated writer error' && view.camera == 2
end
raise unless rig.temporary({'view'=>'top'},nil){ {} }[:restored] && view.camera == 2

vp = [1378.0,858.0]
raise unless lens.raster_frame(vp,16.0/9,true,640,360)==[1378.0,775.125]
raise unless lens.raster_frame(vp,0,true,400,600)==[572.0,858.0]
raise unless lens.raster_frame(vp,16.0/9,false,1920,1080).last==858

# Standalone fixture only. No extension test hooks.
require_relative '../../sketchup_extension/tielsketch/capture'
module TielSketch::Storage
  def self.check! = true
  def self.runtime = __dir__
end
def view.write_image(_options) = false
spec = {'width'=>640,'height'=>360,'format'=>'PNG','quality'=>92,'transparent'=>false,
        'antialias'=>true,'capture_id'=>SecureRandom.hex(16),'view'=>'front','preserve_camera'=>false}
begin
  rig.temporary(spec,nil){ TielSketch::Capture.export(view,spec) }
  raise 'expected writer failure'
rescue TielSketch::Fault => e
  raise unless e.message=='EXPORT_FAILED' && view.camera==2
end
