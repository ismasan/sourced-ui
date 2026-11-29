# frozen_string_literal: true

require 'set'

module Sourced
  module UI
    # A force-directed layout of boxes, with no direction to it: nodes that
    # are linked end up near each other, and groups of nodes that are linked
    # among themselves in clumps. By stress majorization (Gansner, Koren and
    # North, "Graph Drawing by Stress Majorization", 2004; Graphviz's neato):
    #
    # 1. Each pair of nodes has an ideal distance: how many links apart they
    #    are (as if the links had no direction), times UNIT. Two nodes of the
    #    same group are ideally closer, and two of different groups further
    #    apart, so groups clump. A stub (a node hanging off one other, its
    #    owner) is ideally STUB from its owner, and STUB further than it from
    #    everything else: just beside it, on its far side from the rest.
    # 2. Positions start where +seed+ has them (a drawing being redrawn, so
    #    what's there stays put), or else from classical multidimensional
    #    scaling of the ideal distances: the same every time.
    # 3. Each node moves, in turn, to where its distances to all the others
    #    are closest to ideal (weighted by 1 / ideal², so near ones count
    #    most), until nothing moves much.
    # 4. Boxes that overlap are pushed apart, the least way, keeping where
    #    they are to each other.
    # 5. Each group gets a hull: round-cornered, around its nodes and a
    #    title strip above them. A node outside a group inside its hull is
    #    pushed out, and hulls that overlap pushed apart, until none do.
    #
    # Positions come out with the drawing's top left at 0, 0.
    class StressLayout
      Node = Data.define(:id, :w, :h)
      Placed = Data.define(:x, :y) # a box's top left

      UNIT = 220.0          # ideal distance between linked boxes' middles
      SAME_GROUP = 0.75     # ideal distances within a group, scaled
      APART = 0.8           # and between two groups, UNITs more
      GAP = 22.0            # between boxes, at least
      HULL_GAP = 18.0       # between a hull and what's not in it
      ITERATIONS = 400
      SPREAD_X = 1.25       # boxes are wide: room across rather than down
      ROUNDS = 40           # of separating boxes and hulls
      STUB = 0.75 * UNIT    # a stub's ideal distance from its owner
      UNLINKED = 2          # links apart, as far as stress goes, for nodes not linked at all
      LOOSE = 0.05          # how hard those are drawn together, further than that

      attr_reader :boxes, :hulls, :titles, :width, :height

      # @param nodes [Array<Node>]
      # @param edges [Array<Array>] [from, to] pairs of node ids, either way
      # @param groups [Hash{Object => Array}] group id => its nodes' ids, a
      #   node in one at most
      # @param seed [Hash{Object => Array<Float>}] node id => [x, y] for its
      #   middle, where to start from
      # @param pad [Numeric] inside a hull, around its nodes
      # @param head [Numeric] a hull's title strip's height
      # @param head_w [Hash{Object => Numeric}] group id => its title strip's width
      # @param stubs [Hash{Object => Object}] stub node id => its owner's, a
      #   node that isn't a stub itself; linked to it, whatever +edges+ say
      def initialize(nodes, edges, groups: {}, seed: {}, pad: 16, head: 24, head_w: {}, stubs: {})
        @nodes = nodes
        @ids = nodes.map(&:id)
        @index = @ids.each_with_index.to_h
        @size = nodes.to_h { [it.id, [it.w, it.h]] }
        @groups = groups.transform_values { |members| members.select { @index.key?(it) } }.reject { |_, m| m.empty? }
        @group_of = @groups.flat_map { |g, members| members.map { [it, g] } }.to_h
        @pad = pad
        @head = head
        @head_w = head_w
        @stubs = stubs.filter_map { |s, o| [@index[s], @index[o]] if @index.key?(s) && @index.key?(o) && !stubs.key?(o) }.to_h
        edges = edges.reject { |a, b| stubs.key?(a) || stubs.key?(b) } + stubs.to_a
        @links = edges.filter_map { |a, b| [@index[a], @index[b]] if @index.key?(a) && @index.key?(b) && a != b }.uniq
        @boxes = {}
        @hulls = {}
        @titles = {}
        @width = @height = 0
        return if nodes.empty?

        ideal_distances
        # Laid out narrower across than it's drawn, then widened: boxes are
        # wide. A seed (as drawn) is narrowed to match.
        @x, @y = start(seed.transform_values { |(x, y)| [x.to_f / SPREAD_X, y.to_f] })
        majorize
        @x.map! { it * SPREAD_X }
        separate
        finish
      end

      private

      # Links apart, by breadth first from each node; a node it doesn't
      # reach, UNLINKED: near, not as far as the graph is wide, so what's
      # linked to nothing sits by the rest (its group's, in a group).
      def ideal_distances
        n = @ids.size
        near = Array.new(n) { [] }
        # Stubs' distances are their owners' (#hang_stubs): not counted here.
        @links.each do |a, b|
          next if @stubs.key?(a) || @stubs.key?(b)

          near[a] << b
          near[b] << a
        end
        hops = Array.new(n) do |i|
          seen = Array.new(n)
          seen[i] = 0
          queue = [i]
          while (at = queue.shift)
            near[at].each do |j|
              next if seen[j]

              seen[j] = seen[at] + 1
              queue << j
            end
          end
          seen
        end
        far = UNLINKED
        # Pairs that aren't linked, nor in one group: kept at least their
        # distance apart, but drawn together only weakly (LOOSE, #majorize),
        # else a node with no links is pulled to the middle of everything.
        @loose = Array.new(n) { |i| Array.new(n) { |j| i != j && hops[i][j].nil? && !(@group_of[@ids[i]] && @group_of[@ids[i]] == @group_of[@ids[j]]) } }
        @d = Array.new(n) do |i|
          Array.new(n) do |j|
            next 0.0 if i == j

            d = UNIT * (hops[i][j] || far)
            gi = @group_of[@ids[i]]
            gj = @group_of[@ids[j]]
            if gi && gi == gj then d * SAME_GROUP
            elsif gi && gj then d + UNIT * APART
            else d
            end
          end
        end
        hang_stubs
      end

      # A stub's distances: its owner's, and STUB more; STUB from its owner.
      def hang_stubs
        return if @stubs.empty?

        base = ->(j) { @stubs.fetch(j, j) }
        @stubs.each do |s, owner|
          @ids.each_index do |j|
            next if j == s

            d = j == owner ? STUB : (base.(j) == owner ? 0 : @d[owner][base.(j)]) + STUB + (@stubs.key?(j) ? STUB : 0)
            @d[s][j] = @d[j][s] = d
            @loose[s][j] = @loose[j][s] = j != owner && base.(j) != owner && @loose[owner][base.(j)]
          end
        end
      end

      # Where each node starts: its seed, or, near the seeded ones it's
      # linked to (else the seeded ones' middle), a little apart from
      # others starting there; with no seeds at all, by scaling.
      def start(seed)
        seeded = @ids.each_index.select { seed.key?(@ids[it]) }
        return scaled if seeded.empty?

        x = Array.new(@ids.size)
        y = Array.new(@ids.size)
        seeded.each { |i| x[i], y[i] = seed.fetch(@ids[i]).map(&:to_f) }
        mid = [seeded.sum { x[it] } / seeded.size, seeded.sum { y[it] } / seeded.size]
        taken = Hash.new(0)
        @ids.each_index do |i|
          next if x[i]

          near = @links.filter_map { |a, b| (a == i && x[b] && b) || (b == i && x[a] && a) }
          cx, cy = near.empty? ? mid : [near.sum { x[it] } / near.size, near.sum { y[it] } / near.size]
          k = taken[[cx.round, cy.round]] += 1
          angle = k * 2.399963 # the golden angle: each next one round from the last
          x[i] = cx + Math.cos(angle) * UNIT * 0.5
          y[i] = cy + Math.sin(angle) * UNIT * 0.5
        end
        # Seeds that coincide (a group's nodes, all where it was collapsed)
        # are set apart the same way.
        seen = Hash.new(0)
        seeded.each do |i|
          k = seen[[x[i].round, y[i].round]] += 1
          next if k == 1

          x[i] += Math.cos(k * 2.399963) * UNIT * 0.4
          y[i] += Math.sin(k * 2.399963) * UNIT * 0.4
        end
        [x, y]
      end

      # Classical multidimensional scaling: the top two eigenvectors of the
      # double-centred squared distances, by power iteration from a fixed
      # start, so the same graph lays out the same way every time.
      def scaled
        n = @ids.size
        return [[0.0], [0.0]] if n == 1

        sq = @d.map { |row| row.map { it * it } }
        rows = sq.map { it.sum / n }
        all = rows.sum / n
        b = Array.new(n) { |i| Array.new(n) { |j| -0.5 * (sq[i][j] - rows[i] - rows[j] + all) } }
        first = eigen(b, [])
        second = eigen(b, [first[0]])
        coords = [first, second].map { |vec, value| vec.map { it * Math.sqrt([value, 0].max) } }
        # Points all on one spot (nothing to scale by): a circle.
        if coords.flatten.all? { it.abs < 1e-9 }
          coords = [Array.new(n) { Math.cos(it * 2 * Math::PI / n) * UNIT }, Array.new(n) { Math.sin(it * 2 * Math::PI / n) * UNIT }]
        end
        coords
      end

      def eigen(m, against)
        n = m.size
        v = Array.new(n) { |i| ((i * 7919) % 97 + 1).to_f } # fixed, uneven
        value = 0.0
        200.times do
          against.each do |u|
            dot = v.zip(u).sum { |a, c| a * c }
            v = v.zip(u).map { |a, c| a - dot * c }
          end
          w = m.map { |row| row.zip(v).sum { |a, c| a * c } }
          norm = Math.sqrt(w.sum { it * it })
          break if norm < 1e-12

          value = norm
          v = w.map { it / norm }
        end
        [v, value]
      end

      def majorize
        n = @ids.size
        return if n < 2

        ITERATIONS.times do
          moved = 0.0
          n.times do |i|
            sx = sy = sw = 0.0
            n.times do |j|
              next if i == j

              dx = @x[i] - @x[j]
              dy = @y[i] - @y[j]
              dist = Math.hypot(dx, dy)
              if dist < 1e-6
                # Coincident: apart, a fixed way.
                dx = (i <=> j).to_f
                dy = 0.5
                dist = Math.hypot(dx, dy)
              end
              d = @d[i][j]
              w = 1.0 / (d * d)
              w *= LOOSE if @loose[i][j] && dist >= d
              sx += w * (@x[j] + d * dx / dist)
              sy += w * (@y[j] + d * dy / dist)
              sw += w
            end
            next if sw.zero?

            nx = sx / sw
            ny = sy / sw
            moved += Math.hypot(nx - @x[i], ny - @y[i])
            @x[i] = nx
            @y[i] = ny
          end
          break if moved < 0.05 * n
        end
      end

      # Boxes apart, then hulls clear of what's not theirs and of each other,
      # until nothing needs moving.
      def separate
        ROUNDS.times do
          push_boxes_apart
          break unless push_out_of_hulls
        end
        push_boxes_apart
      end

      def rect(i, pad = 0)
        w, h = @size.fetch(@ids[i])
        [@x[i] - w / 2.0 - pad, @y[i] - h / 2.0 - pad, @x[i] + w / 2.0 + pad, @y[i] + h / 2.0 + pad]
      end

      # Each pair overlapping (with GAP between) moved apart the shorter
      # way, half each.
      def push_boxes_apart
        n = @ids.size
        200.times do
          moved = false
          (0...n).each do |i|
            ((i + 1)...n).each do |j|
              wi, hi = @size.fetch(@ids[i])
              wj, hj = @size.fetch(@ids[j])
              dx = @x[j] - @x[i]
              dy = @y[j] - @y[i]
              ox = (wi + wj) / 2.0 + GAP - dx.abs
              oy = (hi + hj) / 2.0 + GAP - dy.abs
              next unless ox.positive? && oy.positive?

              moved = true
              if ox < oy
                s = dx.zero? ? 1 : dx <=> 0
                @x[i] -= s * ox / 2.0
                @x[j] += s * ox / 2.0
              else
                s = dy.zero? ? 1 : dy <=> 0
                @y[i] -= s * oy / 2.0
                @y[j] += s * oy / 2.0
              end
            end
          end
          break unless moved
        end
      end

      # A node inside a hull not its own, out of it; two hulls overlapping,
      # apart (each group moved whole). Whether anything moved.
      def push_out_of_hulls
        return false if @groups.empty?

        moved = false
        hulls = @groups.to_h { |g, members| [g, hull(g, members)] }
        hulls.each do |g, polygon|
          @ids.each_index do |i|
            next if @group_of[@ids[i]] == g

            box = corners(rect(i, HULL_GAP / 2.0))
            depth, axis = overlap(box, polygon)
            next unless depth

            away = away_from(polygon, box, axis)
            @x[i] += away[0] * (depth + 1)
            @y[i] += away[1] * (depth + 1)
            moved = true
          end
        end
        hulls.keys.combination(2).each do |g, h|
          depth, axis = overlap(grown(hulls[g]), grown(hulls[h]))
          next unless depth

          away = away_from(hulls[g], hulls[h], axis)
          shift = ->(group, sign) { @groups[group].each { |id| i = @index[id]; @x[i] += sign * away[0] * (depth / 2.0 + 1); @y[i] += sign * away[1] * (depth / 2.0 + 1) } }
          shift.(h, 1)
          shift.(g, -1)
          moved = true
        end
        moved
      end

      def grown(polygon)
        cx = polygon.sum(&:first) / polygon.size
        cy = polygon.sum(&:last) / polygon.size
        polygon.map do |x, y|
          d = Math.hypot(x - cx, y - cy)
          d.zero? ? [x, y] : [x + (x - cx) / d * HULL_GAP / 2.0, y + (y - cy) / d * HULL_GAP / 2.0]
        end
      end

      def corners((x1, y1, x2, y2)) = [[x1, y1], [x2, y1], [x2, y2], [x1, y2]]

      # +axis+, pointing from +a+'s middle towards +b+'s.
      def away_from(a, b, axis)
        ca = [a.sum(&:first) / a.size, a.sum(&:last) / a.size]
        cb = [b.sum(&:first) / b.size, b.sum(&:last) / b.size]
        (cb[0] - ca[0]) * axis[0] + (cb[1] - ca[1]) * axis[1] >= 0 ? axis : axis.map(&:-@)
      end

      # How far two convex polygons overlap, along the axis they overlap
      # least on (the separating axis theorem), or nil if they don't.
      def overlap(a, b)
        best = nil
        [a, b].each do |poly|
          poly.each_with_index do |(x1, y1), k|
            x2, y2 = poly[(k + 1) % poly.size]
            nx = y2 - y1
            ny = x1 - x2
            len = Math.hypot(nx, ny)
            next if len < 1e-9

            axis = [nx / len, ny / len]
            pa = a.map { |x, y| x * axis[0] + y * axis[1] }
            pb = b.map { |x, y| x * axis[0] + y * axis[1] }
            depth = [pa.max, pb.max].min - [pa.min, pb.min].max
            return nil if depth <= 0

            best = [depth, axis] if !best || depth < best[0]
          end
        end
        best
      end

      # A group's hull: around its boxes, each with round corners +pad+ out,
      # and its title strip above the topmost.
      def hull(group, members)
        points = []
        arc = ->(cx, cy, from) { 5.times { |k| a = from + k * Math::PI / 8; points << [cx + Math.cos(a) * @pad, cy + Math.sin(a) * @pad] } }
        rects = members.map { rect(@index.fetch(it)) }
        # Over the topmost box, not the corner of them all: members spread
        # corner to corner would leave the hull a wedge of nothing to take
        # the title in.
        left, top = rects.min_by { [it[1], it[0]] }
        title = [left, top - @pad - @head, left + @head_w.fetch(group, 0), top - @pad]
        @titles[group] = [title[0], title[1]]
        (rects + [title]).each do |x1, y1, x2, y2|
          arc.(x2, y2, 0)
          arc.(x1, y2, Math::PI / 2)
          arc.(x1, y1, Math::PI)
          arc.(x2, y1, Math::PI * 1.5)
        end
        convex(points)
      end

      # Andrew's monotone chain.
      def convex(points)
        points = points.uniq.sort
        return points if points.size < 3

        cross = ->(o, a, b) { (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0]) }
        half = lambda do |list|
          list.each_with_object([]) do |p, chain|
            chain.pop while chain.size >= 2 && cross.(chain[-2], chain[-1], p) <= 0
            chain << p
          end
        end
        lower = half.(points)
        upper = half.(points.reverse)
        lower[0...-1] + upper[0...-1]
      end

      def finish
        @hulls = @groups.to_h { |g, members| [g, hull(g, members)] }
        xs = @ids.each_index.flat_map { r = rect(it); [r[0], r[2]] } + @hulls.values.flatten(1).map(&:first)
        ys = @ids.each_index.flat_map { r = rect(it); [r[1], r[3]] } + @hulls.values.flatten(1).map(&:last)
        dx = -xs.min
        dy = -ys.min
        @boxes = @ids.each_index.to_h { |i| r = rect(i); [@ids[i], Placed.new(x: r[0] + dx, y: r[1] + dy)] }
        @hulls.transform_values! { |poly| poly.map { |x, y| [x + dx, y + dy] } }
        @titles.transform_values! { |x, y| [x + dx, y + dy] }
        @width = xs.max + dx
        @height = ys.max + dy
      end
    end
  end
end
