# frozen_string_literal: true

module TielSketch
  module Geometry
    MM = { 'mm' => 1.0, 'cm' => 10.0, 'm' => 1000.0, 'in' => 25.4, 'ft' => 304.8 }.freeze
    MIN = 0.1 / 25.4
    ZERO = [0, 0, 0].freeze
    Z = [0, 0, 1].freeze
    X = [1, 0, 0].freeze
    Y = [0, 1, 0].freeze
    TAU = 2 * Math::PI
    module_function

    def check(ok, code = 'INVALID_GEOMETRY')
      raise Fault, code unless ok
    end

    def number(n)
      check(n.is_a?(Numeric) && n.to_f.finite? && n.abs <= 1e12)
      n.to_f
    end

    def inches(value, units = 'mm', power = 1)
      number(value) * (MM.fetch(units) / 25.4)**power
    end

    def external(value, units = 'mm', power = 1)
      value.to_f * (25.4 / MM.fetch(units))**power
    end

    def radians(value, units = 'deg')
      number(value) * (units == 'deg' ? Math::PI / 180 : 1)
    end

    def sub(a, b) = a.zip(b).map { |x, y| x - y }
    def mul(a, t) = a.map { |x| x * t }
    def dot(a, b) = a.zip(b).sum { |x, y| x * y }
    def norm(a) = Math.sqrt(dot(a, a))
    def cross(a, b) = 3.times.map { |i| a[i - 2] * b[i - 1] - a[i - 1] * b[i - 2] }
    def determinant(a, b, c) = dot(cross(a, b), c)

    def unit(a)
      check(a.is_a?(Array) && a.size == 3)
      size = norm(a.map { |x| number(x) })
      check(size > 1e-12)
      mul(a, 1.0 / size)
    end

    def basis!(axes)
      sizes = axes.map { |axis| norm(axis) }
      det = determinant(*axes)
      check(sizes.min > 1e-9 && sizes.max / sizes.min < 1e9 &&
            det.finite? && det.abs / sizes.inject(:*) > 1e-9, 'BAD_TRANSFORM')
      det
    end

    def verify(expected, actual, tolerance)
      error = sub(actual, expected).map(&:abs).max
      { expected_mm: expected, actual_mm: actual, maximum_error_mm: error, within_tolerance: error <= tolerance }
    end

    # All point lists are in internal inches by this stage.
    def chain(points, closed = false)
      check(points.size.between?(closed ? 3 : 2, 128))
      points.combination(2) { |a, b| check(norm(sub(a, b)) >= MIN) }
      (closed ? points + points.first(2) : points).each_cons(3) do |a, b, c|
        check(norm(cross(unit(sub(b, a)), unit(sub(c, b)))) > 1e-8)
      end
    end

    def polygon(points)
      chain(points, true)
      a, b, c = points
      normal = unit(cross(sub(b, a), sub(c, a)))
      check(points.all? { |v| dot(normal, sub(v, a)).abs < 1e-6 })
      edges = (points + [a]).each_cons(2).to_a
      edges.combination(2) do |(p, q), (r, s)|
        next if p == s || q == r
        separated = [[p, q, r, s], [r, s, p, q]].any? do |u, v, w, x|
          axis = unit(sub(v, u))
          side = cross(axis, normal)
          d, e = [w, x].map { |pt| dot(sub(pt, u), side) }
          (d * e > 0 && [d.abs, e.abs].min >= MIN) ||
            [w, x].all? { |pt| dot(sub(pt, v), axis) >= MIN } ||
            [w, x].all? { |pt| dot(sub(pt, u), axis) <= -MIN }
        end
        check(separated)
      end
      normal
    end
  end
end
