require_relative '../../sketchup_extension/tielsketch/settings'
require_relative '../../sketchup_extension/tielsketch/geometry'
g = TielSketch::Geometry
values = [1000, -0.125, 1_234_567.89]
g::MM.keys.each do |u|
  (1..3).each do |power|
    values.each do |v|
      raise unless (g.external(g.inches(v, u, power), u, power) - v).abs < 1e-8
    end
  end
end
poly = [[0,0,0], [0,1,0], [1,1,0], [1,0,0]]
raise unless g.polygon(poly) == [0,0,-1]
[poly.values_at(0, 2, 1, 3), poly + [[2,2,1]], poly + [poly[0]], poly + [[1,0.0001,0]],
 [[0,0,0],[1,0,0],[2,0,0]]].each do |bad|
  begin
    g.polygon(bad)
    raise 'invalid polygon accepted'
  rescue TielSketch::Fault
  end
end
pivot = [3, 2, -1]
rotated = g.sub(g.cross(g::Z, g.sub([4, 2, -1], pivot)), g.mul(pivot, -1))
puts JSON.generate([g.external(g.inches(1000), 'm'), g.inches(25.4), g.external(g.inches(304.8), 'ft'),
  g.external(g.inches(1000)**2, 'm', 2), g.external(g.inches(1000)**3, 'm', 3),
  *[90,180,360].map { |v| g.radians(v) }, *rotated,
  g.basis!([[2,0,0],[0,1.5,0],[0,0,0.5]]) * g.basis!([g::Y, [-1,0,0], g::Z])])
