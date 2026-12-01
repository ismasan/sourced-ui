# frozen_string_literal: true

require 'set'

module Sourced
  module UI
    # A force-directed layout of boxes, with no direction to it: nodes that
    # are linked end up near each other, and groups of nodes in clumps of
    # their own. By stress majorization (Gansner, Koren and North, "Graph
    # Drawing by Stress Majorization", 2004; Graphviz's neato), on two levels,
    # as for clustered graphs (Graphviz's fdp):
    #
    # 1. Each group, and each node in none, is a unit; a stub (a node hanging
    #    off one other, its owner, like a client sending it commands) goes
    #    with its owner.
    # 2. Each unit's nodes are laid out on their own: linked ones INNER
    #    apart for each link between them (inside the unit), the rest close
    #    by too, so a group is compact however its links run outside it.
    # 3. The units are laid out as points: two linked ones just far enough
    #    apart for their sizes and the lines between (LINK_GAP), one not
    #    linked to another kept clear of it but drawn to it only weakly.
    # 4. Each unit is laid out again, facing the units it's linked to: a
    #    fixed anchor towards each, its nodes linked to that one drawn to
    #    it, the others (and stubs) pushed to the far side, out of the way.
    # 5. Each unit goes where step 3 put it, boxes that overlap are pushed
    #    apart, and each group gets a hull: round-cornered, around its nodes
    #    and a title strip over the topmost. A node outside a group inside
    #    its hull is pushed out, and hulls that overlap apart, until none do.
    #
    # 6. Given +seed+ (where the boxes are drawn now, being redrawn), it's
    #    mirrored whichever way keeps them nearest that.
    #
    # Each step starts from classical multidimensional scaling of its ideal
    # distances, so the same graph lays out the same way every time: only
    # mirrored to keep to what's drawn.
    # Positions come out with the drawing's top left at 0, 0.
    class StressLayout
      Node = Data.define(:id, :w, :h)
      Placed = Data.define(:x, :y) # a box's top left

      UNIT = 220.0          # ideal distance between linked boxes' middles, at least
      INNER = 0.75 * UNIT    # within a unit, for each link apart
      APART = 1.2           # within a unit, INNERs apart for nodes not linked inside it
      LINK_GAP = 110.0      # between linked units' edges, for the lines and their labels
      GAP = 22.0            # between boxes, at least
      HULL_GAP = 18.0       # between a hull and what's not in it
      ITERATIONS = 400
      SPREAD_X = 1.25       # boxes are wide: room across rather than down
      ROUNDS = 40           # of separating boxes and hulls
      STUB = 0.75 * UNIT    # a stub's ideal distance from its owner
      TUCK = 0.6 * UNIT     # clear enough for a stub of what's around its owner
      TUCK_WAYS = 24        # ways round its owner a stub is tried
      LOOSE = 0.05         # how hard units not linked are drawn together
      SIDE_BY_SIDE = 0.9 * INNER # between the anchors of a unit's nodes linked to another
      CLEARANCE = 95.0      # between a node's middle and the lines out of its unit it's not on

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
        edges = edges.reject { |a, b| stubs.key?(a) || stubs.key?(b) }
        @core_links = edges.filter_map { |a, b| [@index[a], @index[b]] if @index.key?(a) && @index.key?(b) && a != b }.uniq
        @links = (@core_links + @stubs.to_a).uniq
        @boxes = {}
        @hulls = {}
        @titles = {}
        @width = @height = 0
        return if nodes.empty?

        # Laid out narrower across than it's drawn, then widened: boxes are wide.
        @seed = seed.filter_map { |id, (x, y)| [@index[id], [x.to_f, y.to_f]] if @index.key?(id) }.to_h
        @x = Array.new(@ids.size, 0.0)
        @y = Array.new(@ids.size, 0.0)
        two_levels
        @x.map! { it * SPREAD_X }
        separate
        align
        finish
      end

      private

      # Steps 1 to 4: each unit's nodes on their own, the units, each unit's
      # nodes again facing the others, and the units again for their sizes.
      def two_levels
        units
        inner = @units.to_h { |u, members| [u, inside(members, {})] }
        radius = inner.transform_values { reach(it) }
        centres = between(radius, nil)
        inner = @units.to_h do |u, members|
          [u, inside(members, anchors(u, centres, radius), inner[u], partners(u, centres, inner), radius.fetch(u))]
        end
        radius = inner.transform_values { reach(it) }
        centres = between(radius, centres)
        inner.each do |u, at|
          cx, cy = centres.fetch(u)
          at.each { |i, (x, y)| @x[i] = cx + x; @y[i] = cy + y }
        end
      end

      # The units, in the order their first nodes come: unit => its nodes
      # (stubs with their owners). @unit_of: node index => its unit.
      def units
        @unit_of = {}
        @units = {}
        owners = @stubs.group_by { |_, o| o }.transform_values { |list| list.map(&:first) }
        @ids.each_index do |i|
          next if @stubs.key?(i)

          unit = @group_of.key?(@ids[i]) ? [:group, @group_of[@ids[i]]] : [:node, i]
          (@units[unit] ||= []) << i
          @unit_of[i] = unit
        end
        @units.each_value { |members| members.concat(members.flat_map { owners.fetch(it, []) }) }
        @stubs.each { |s, o| @unit_of[s] = @unit_of[o] }
      end

      # How far a unit reaches from its middle, laid out as +at+: half its
      # boxes' extent, and a hull's padding and title.
      def reach(at)
        xs = at.flat_map { |i, (x, _)| w = @size.fetch(@ids[i])[0] / SPREAD_X; [x - w / 2.0, x + w / 2.0] }
        ys = at.flat_map { |i, (_, y)| h = @size.fetch(@ids[i])[1]; [y - h / 2.0, y + h / 2.0] }
        grouped = at.keys.any? { @group_of.key?(@ids[it]) }
        extra = grouped ? @pad * 2 + @head : 0
        Math.hypot(xs.max - xs.min, ys.max - ys.min + extra) / 2.0 * 0.85
      end

      # Step 2 and 4: a unit's nodes, around 0, 0: as their links inside the
      # unit have them, and drawn towards +anchors+ (fixed points, by the unit
      # each is for) as they're linked to it. +from+ is where they were.
      #
      # +partners+ are [node, [x, y]]: where (around this unit's middle) the
      # nodes it's linked to outside are, for the rest to keep clear of the
      # lines to them, as far as +reach+ out.
      def inside(members, anchors, from = nil, partners = [], reach = 0)
        core = members.reject { @stubs.key?(it) }
        n = core.size
        local = core.each_with_index.to_h
        near = Array.new(n) { [] }
        @core_links.each do |a, b|
          next unless local.key?(a) && local.key?(b)

          near[local[a]] << local[b]
          near[local[b]] << local[a]
        end
        hops = bfs(near)
        d = Array.new(n) { |i| Array.new(n) { |j| i == j ? 0.0 : INNER * (hops[i][j] || APART) } }
        ids = core.dup
        # Stubs: their owners' distances, STUB more; STUB from their owners.
        members.select { @stubs.key?(it) }.each do |s|
          o = local.fetch(@stubs[s])
          row = ids.each_index.map { |j| j < n ? (j == o ? STUB : d[o][j] + STUB) : d[o][local.fetch(@stubs[ids[j]])] + STUB * 2 }
          d.each_with_index { |r, j| r << row[j] }
          d << row + [0.0]
          ids << s
        end
        loose = Array.new(ids.size) { Array.new(ids.size, false) }
        fixed = []
        # Anchors: for each unit linked to this one, a fixed point for each
        # node linked to it, side by side along the edge facing it (in the
        # order they were across it), so they line up rather than queue.
        anchor_at = []
        lines = [] # [node, its anchor]: the line it sends out, to keep clear
        local_of = ->(m) { ids.index(m) }
        anchors.each do |unit, (ux, uy, reach, gap)|
          linked = core.select { |m| @core_links.any? { |a, b| (a == m && @unit_of[b] == unit) || (b == m && @unit_of[a] == unit) } }
          px = -uy
          py = ux
          linked = linked.sort_by { |m| at = from&.dig(m) or next [0, m]; [at[0] * px + at[1] * py, m] }
          rank = linked.each_with_index.to_h
          linked.each_with_index do |target, k|
            off = (k - (linked.size - 1) / 2.0) * SIDE_BY_SIDE
            row = ids.map do |m|
              owner = @stubs.fetch(m, m)
              if m == target then gap
              elsif rank.key?(m) then Math.hypot(gap, SIDE_BY_SIDE * (k - rank[m]))
              elsif @stubs.key?(m) && rank.key?(owner) then Math.hypot(gap, SIDE_BY_SIDE * (k - rank[owner])) + STUB
              else gap * 2 + INNER * APART
              end
            end
            lax = ids.map { |m| !rank.key?(m) }
            d.each_with_index { |r, j| r << row[j] }
            d << row + [0.0]
            loose.each_with_index { |r, j| r << lax[j] }
            loose << lax + [false]
            fixed << ids.size
            lines << [local_of.(target), ids.size]
            ids << [:anchor, unit, target]
            anchor_at << [ux * reach + px * off, uy * reach + py * off]
          end
        end

        x, y = place(ids, d, from || {}, fixed, anchor_at)
        out = partners.filter_map { |m, at| [local_of.(m), at, reach * 1.3] if local_of.(m) }
        clear = ids.each_index.to_h do |i|
          [i, (lines + out).reject { |m, *| m == i || @stubs[ids[i]] == ids[m] }]
        end
        members_at = ids.each_index.reject { fixed.include?(it) }
        solve(x, y, d, loose, fixed.to_set, clear)
        tuck_stubs(ids, x, y, fixed, lines + out)
        cx = members_at.sum { x[it] } / members_at.size
        cy = members_at.sum { y[it] } / members_at.size
        members_at.to_h { [ids[it], [x[it] - cx, y[it] - cy]] }
      end

      # Each stub STUB from its owner, the way round it furthest from the
      # unit's other nodes and the lines between them and out of it (+lines+:
      # [node, anchor] or [node, [x, y], limit]), as far as TUCK counts, and
      # then the way nearest where it was. Stress alone can leave a stub
      # out along a line from its owner (pushed on along it, never round), as
      # if what the line links to were reached through the stub.
      def tuck_stubs(ids, x, y, fixed, lines)
        stubs = ids.each_index.select { @stubs.key?(ids[it]) }
        return if stubs.empty?

        inside = ids.each_index.reject { fixed.include?(it) }
        segments = lines.map do |a, b, limit|
          bx, by = b.is_a?(Array) ? b : [x[b], y[b]]
          if limit
            len = Math.hypot(bx - x[a], by - y[a])
            k = len > limit ? limit / len : 1.0
            bx = x[a] + (bx - x[a]) * k
            by = y[a] + (by - y[a]) * k
          end
          [x[a], y[a], bx, by]
        end
        local = ids.each_with_index.to_h
        @core_links.each do |a, b|
          segments << [x[local[a]], y[local[a]], x[local[b]], y[local[b]]] if local.key?(a) && local.key?(b)
        end
        stubs.each do |s|
          o = local.fetch(@stubs[ids[s]])
          others = inside - [s, o]
          was = Math.hypot(x[s] - x[o], y[s] - y[o])
          ox, oy = was < 1e-6 ? [0.0, -1.0] : [(x[s] - x[o]) / was, (y[s] - y[o]) / was]
          ways = TUCK_WAYS.times.map { |k| a = k * 2 * Math::PI / TUCK_WAYS; [Math.cos(a), Math.sin(a)] }
          dx, dy = ways.max_by do |wx, wy|
            px = x[o] + wx * STUB
            py = y[o] + wy * STUB
            near = (segments.map { off_segment(px, py, *it) } + others.map { Math.hypot(px - x[it], py - y[it]) }).min || TUCK
            [[near, TUCK].min.round, wx * ox + wy * oy]
          end
          x[s] = x[o] + dx * STUB
          y[s] = y[o] + dy * STUB
        end
      end

      # How far +px+, +py+ is from the segment +ax+, +ay+ to +bx+, +by+.
      def off_segment(px, py, ax, ay, bx, by)
        dx = bx - ax
        dy = by - ay
        len = dx * dx + dy * dy
        t = len < 1e-9 ? 0.0 : (((px - ax) * dx + (py - ay) * dy) / len).clamp(0.0, 1.0)
        Math.hypot(px - ax - t * dx, py - ay - t * dy)
      end

      # Where a unit's nodes start: where they were (+from+), or scaled;
      # anchors where they're fixed.
      def place(ids, d, from, fixed, anchor_at)
        movable = ids.each_index.reject { fixed.include?(it) }
        x = Array.new(ids.size)
        y = Array.new(ids.size)
        fixed.each_with_index { |k, a| x[k], y[k] = anchor_at[a] }
        if from.any?
          movable.each { |k| x[k], y[k] = from.fetch(ids[k]) }
        else
          sx, sy = scaled(movable.map { |i| movable.map { |j| d[i][j] } })
          movable.each_with_index { |k, m| x[k] = sx[m]; y[k] = sy[m] }
        end
        [x, y]
      end

      # Step 3: the units, as points, from +from+ (their middles before), or
      # scaled.
      def between(radius, from)
        list = @units.keys
        n = list.size
        return { list.first => [0.0, 0.0] } if n == 1

        at = list.each_with_index.to_h
        length = Array.new(n) { Array.new(n, Float::INFINITY) }
        n.times { length[it][it] = 0.0 }
        @core_links.each do |a, b|
          u = at[@unit_of[a]]
          v = at[@unit_of[b]]
          next if u == v

          length[u][v] = length[v][u] = [UNIT, radius[list[u]] + radius[list[v]] + LINK_GAP].max
        end
        # Floyd-Warshall: few units.
        n.times { |k| n.times { |i| n.times { |j| length[i][j] = length[i][k] + length[k][j] if length[i][k] + length[k][j] < length[i][j] } } }
        loose = Array.new(n) { |i| Array.new(n) { |j| i != j && length[i][j].infinite? } }
        d = Array.new(n) do |i|
          Array.new(n) { |j| length[i][j].infinite? ? [UNIT, radius[list[i]] + radius[list[j]] + GAP * 2].max : length[i][j] }
        end

        x = Array.new(n)
        y = Array.new(n)
        if from
          list.each_with_index { |u, i| x[i], y[i] = from.fetch(u) }
        else
          sx, sy = scaled(d)
          n.times { |i| x[i] = sx[i]; y[i] = sy[i] }
        end
        solve(x, y, d, loose, Set.new)
        list.each_with_index.to_h { |u, i| [u, [x[i], y[i]]] }
      end

      # For each unit linked to +unit+: the way to it (a unit vector), how far
      # out +unit+'s anchors for it go (just past its edge), and how far from
      # them the nodes linked to it want to be.
      def anchors(unit, centres, radius)
        cx, cy = centres.fetch(unit)
        r = radius.fetch(unit)
        linked = @core_links.filter_map do |a, b|
          if @unit_of[a] == unit && @unit_of[b] != unit then @unit_of[b]
          elsif @unit_of[b] == unit && @unit_of[a] != unit then @unit_of[a]
          end
        end.uniq
        linked.to_h do |other|
          ox, oy = centres.fetch(other)
          len = Math.hypot(ox - cx, oy - cy)
          ux, uy = len < 1e-6 ? [0.0, -1.0] : [(ox - cx) / len, (oy - cy) / len]
          [other, [ux, uy, r + LINK_GAP / 2.0, LINK_GAP / 2.0 + INNER / 2.0]]
        end
      end

      # Each of +unit+'s nodes linked outside it, and where (around +unit+'s
      # middle) each node it's linked to is, as +centres+ and +inner+ have them.
      def partners(unit, centres, inner)
        cx, cy = centres.fetch(unit)
        @core_links.filter_map do |a, b|
          mine, theirs = @unit_of[a] == unit ? [a, b] : [b, a]
          next if @unit_of[mine] != unit || @unit_of[theirs] == unit

          ox, oy = centres.fetch(@unit_of[theirs])
          rx, ry = inner.fetch(@unit_of[theirs]).fetch(theirs)
          [mine, [ox + rx - cx, oy + ry - cy]]
        end.uniq
      end

      # Links apart, by breadth first, from each node to each (nil: never).
      def bfs(near)
        n = near.size
        Array.new(n) do |i|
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
      end

      # Classical multidimensional scaling of distances +d+: the top two
      # eigenvectors of the double-centred squared distances, by power
      # iteration from a fixed start, so the same graph lays out the same way
      # every time.
      def scaled(d)
        n = d.size
        return [[0.0], [0.0]] if n == 1

        sq = d.map { |row| row.map { it * it } }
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

      # Each point not +fixed+ moves, in turn, to where its distances to the
      # others are closest to +d+ (weighted by 1 / d², so near ones count
      # most; a +loose+ pair further apart than that only weakly), until
      # nothing moves much.
      #
      # +clear+ is, for each point, the lines (pairs of points) it keeps
      # CLEARANCE from, wherever they are as it goes.
      def solve(x, y, d, loose, fixed, clear = {})
        n = x.size
        return if n < 2

        ITERATIONS.times do
          moved = 0.0
          n.times do |i|
            next if fixed.include?(i)

            sx = sy = sw = 0.0
            n.times do |j|
              next if i == j

              dx = x[i] - x[j]
              dy = y[i] - y[j]
              dist = Math.hypot(dx, dy)
              if dist < 1e-6
                # Coincident: apart, a fixed way.
                dx = (i <=> j).to_f
                dy = 0.5
                dist = Math.hypot(dx, dy)
              end
              dij = d[i][j]
              w = 1.0 / (dij * dij)
              w *= LOOSE if loose[i][j] && dist >= dij
              sx += w * (x[j] + dij * dx / dist)
              sy += w * (y[j] + dij * dy / dist)
              sw += w
            end
            clear.fetch(i, []).each do |a, b, limit|
              # To a point, as far as +limit+ from the middle; or to a node.
              bx, by = b.is_a?(Array) ? b : [x[b], y[b]]
              if limit
                len = Math.hypot(bx - x[a], by - y[a])
                k = len > limit ? limit / len : 1.0
                bx = x[a] + (bx - x[a]) * k
                by = y[a] + (by - y[a]) * k
              end
              [0.2, 0.4, 0.6, 0.8].each do |t|
                px = x[a] + (bx - x[a]) * t
                py = y[a] + (by - y[a]) * t
                dx = x[i] - px
                dy = y[i] - py
                dist = Math.hypot(dx, dy)
                next if dist >= CLEARANCE || dist < 1e-6

                w = 1.0 / (CLEARANCE * CLEARANCE)
                sx += w * (px + CLEARANCE * dx / dist)
                sy += w * (py + CLEARANCE * dy / dist)
                sw += w
              end
            end
            next if sw.zero?

            nx = sx / sw
            ny = sy / sw
            moved += Math.hypot(nx - x[i], ny - y[i])
            x[i] = nx
            y[i] = ny
          end
          break if moved < 0.05 * n
        end
      end

      # Step 6: mirrored, across and or down, whichever way puts the boxes
      # nearest where +seed+ has them (as drawn now): the layout itself is
      # the same every time, and only turns to keep to what's on the screen.
      # Mirrored, not turned: boxes are wide, and keep their room across.
      def align
        seeded = @seed.keys
        return if seeded.empty?

        best = [[1, 1], [-1, 1], [1, -1], [-1, -1]].min_by do |fx, fy|
          tx = seeded.sum { @seed[it][0] - fx * @x[it] } / seeded.size
          ty = seeded.sum { @seed[it][1] - fy * @y[it] } / seeded.size
          seeded.sum { (@seed[it][0] - fx * @x[it] - tx)**2 + (@seed[it][1] - fy * @y[it] - ty)**2 }
        end
        @x.map! { it * best[0] }
        @y.map! { it * best[1] }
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
