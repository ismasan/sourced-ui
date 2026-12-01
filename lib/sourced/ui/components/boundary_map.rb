# frozen_string_literal: true

require 'sidereal'
require 'json'
require 'sourced/ui/stress_layout'
require 'sourced/ui/boundaries'

module Sourced
  module UI
    module Components
      # Draws Boundaries as a map of the reactors, in SVG: a box for each
      # reactor a message crosses into or out of, and an arrow for each
      # Boundaries::Link, the way the messages go, labelled with them. Commands
      # dispatched (and children started) are blue, events reacted to orange,
      # and events projected or evolved from, the quietest, green and dashed.
      #
      # Without +projections+, it leaves out what's only read: projection
      # links, and the reactors only they link (most read models), so the
      # reactors that drive each other stand out.
      #
      # With +clients+, each reactor (or collapsed namespace) taking commands
      # from outside (Reactor#entries: no reactor dispatches them, so a UI,
      # an API or a script does) gets a client box of its own beside it, an
      # arrow from it labelled with them. Laid out as a stub (StressLayout),
      # it hangs just off its reactor, on the side away from the rest.
      #
      # Hovering a reactor dims every arrow but its own.
      #
      # Laid out by StressLayout, with no direction to it, on two levels:
      # +frames+ draws the reactors of each namespace given (an expanded one,
      # where the others are collapsed into a box each: Boundaries#view) in a
      # hull of their own, laid out together, and the namespaces (and the
      # reactors in none) are laid out around each other, those that send
      # each other messages near. Inside a namespace, the reactors linked
      # outside it face the way their lines go; the rest keep out of it.
      # Arrows run straight between boxes; those between the same two bow
      # apart.
      #
      # +seed+ is where boxes are now, as drawn (a group_id => its middle):
      # the same map lays out the same way whatever it is, but mirrored,
      # across or down, to keep nearest it. A namespace's reactors count as
      # where its box was, and its box as where they were.
      class BoundaryMap < Sidereal::Components::BaseComponent
        BOX_W = 184
        BOX_H = 50
        MARGIN = 16
        CHAR_W = 6.3       # average glyph width of a box's name
        LABEL_CHAR_W = 5.9 # the same, for an arrow's label
        LINE_H = 13
        MAX_LINES = 3      # of an arrow's label: then the first two, and how many more
        FRAME_PAD = 16     # inside a frame, around its members
        FRAME_HEAD = 22    # a frame's title strip, above its members
        BUTTON = 18        # a frame's collapse button, square
        SPREAD = 26        # between arrows joining the same two boxes, at their middles
        CLIENT_W = 92      # a client's box
        CLIENT_H = 30
        CLIENT = 'client:' # a client's id, before its reactor's

        KINDS = %i[command event projection].freeze

        # @param boundaries [Boundaries, Boundaries::Grouped]
        # @param href [#call, nil] a reactor's URL from its group_id, or nil for none
        # @param projections [Boolean] whether to draw what's only read
        # @param title [String] accessible name for the drawing
        # @param node_data [#call, nil] a reactor's (or a group's) box => more
        #   +data-+ attributes for it, such as a Datastar click handler
        # @param frames [Hash{String => Hash}] namespace key => {label:, members:
        #   [group_id]}, the namespaces to frame
        # @param frame_data [#call, nil] a frame's key => +data-+ attributes for
        #   its collapse button
        # @param seed [Hash{String => Array}] group_id => [x, y], where its box's
        #   middle is drawn now (a client's id is CLIENT and its reactor's)
        # @param clients [Boolean] whether to draw where commands from outside come in
        # @param client_href [#call, nil] a client's URL from its reactor's
        #   group_id (or its collapsed namespace's key), or nil for none
        def initialize(boundaries, href: nil, projections: true, title: 'Reactor boundaries', node_data: nil,
                       frames: {}, frame_data: nil, seed: {}, clients: false, client_href: nil)
          @boundaries = boundaries
          @client_href = client_href
          @seed = seed
          @href = href
          @node_data = node_data
          @frame_data = frame_data
          @title = title
          # Marker ids of its own: a page may draw more than one map, and
          # url(#id) finds the first.
          @arrow = ['bm-arrow', ('ns' if Boundaries::Grouped === boundaries), (projections ? 'all' : 'driving')].compact.join('-')
          @links = self.class.links(boundaries, projections)
          shown = self.class.shown(boundaries, projections)
          # A collapsed namespace is drawn linked or not: it's there to open.
          @reactors = boundaries.reactors.select { shown.include?(it.group_id) || Boundaries::Group === it }
          drawn = @reactors.map(&:group_id).to_set
          @clients = clients ? @reactors.select { it.entries.any? }.to_h { ["#{CLIENT}#{it.group_id}", it] } : {}
          @links += @clients.each_with_index.map do |(id, reactor), i|
            crossings = reactor.entries.uniq.map do |message|
              Boundaries::Crossing.new(from: id, to: reactor.group_id, message:, name: boundaries.name_of(message),
                                       kind: :command, relation: :dispatches, via: nil)
            end
            Boundaries::Link.new(id: "client-link-#{i + 1}", from: id, to: reactor.group_id, kind: :command, crossings:)
          end
          @size = @reactors.to_h { [it.group_id, [BOX_W, BOX_H]] }.merge(@clients.keys.to_h { [it, [CLIENT_W, CLIENT_H]] })
          @frames = frames.filter_map do |key, frame|
            members = frame[:members].select { drawn.include?(it) }
            [key, frame.merge(members:)] if members.any?
          end.to_h
          @short = short_names(@links.flat_map(&:crossings).map(&:name).uniq)
          @labels = @links.to_h { [it.id, label_lines(it)] }
          compose
          @placed = place_labels
        end

        def empty? = @reactors.empty?

        # The links drawn: every one, or none of the reads.
        def self.links(boundaries, projections)
          boundaries.links.select { projections || it.kind != :projection }
        end

        # The group_ids of the reactors drawn: every one, linked or not, but
        # without reads, a read model only if it's linked otherwise (as one
        # dispatching commands is). Collapsed namespaces aside.
        def self.shown(boundaries, projections)
          linked = links(boundaries, projections).flat_map { [it.from, it.to] }.to_set
          boundaries.reactors.filter_map do |reactor|
            next if Boundaries::Group === reactor
            next unless projections || linked.include?(reactor.group_id) || !(Module === reactor.reactor && reactor.reactor <= Sourced::Projector)

            reactor.group_id
          end.to_set
        end

        def view_template
          return if empty?

          # Labels may reach past the boxes, beside a line on the edge.
          x1 = [0, *@placed.values.map { it[:x] }].min - MARGIN
          x2 = [@width, *@placed.values.map { it[:x] + it[:w] }].max + MARGIN
          w = (x2 - x1).ceil
          h = (@height + MARGIN * 2).ceil
          svg(
            class: 'boundary-map',
            viewBox: "#{f x1} #{-MARGIN} #{w} #{h}",
            width: w,
            height: h,
            style: "--bm-w: #{w}px",
            role: 'img',
            aria: { label: @title }
          ) do |s|
            s.title { @title }
            s.style { highlight_rules }
            s.defs do
              KINDS.each do |kind|
                s.marker(id: "#{@arrow}-#{kind}", viewBox: '0 0 10 10', refX: 9, refY: 5,
                         markerWidth: 7, markerHeight: 7, orient: 'auto-start-reverse') do
                  s.path(d: 'M 0 1 L 9 5 L 0 9 z', class: "boundary-map__arrow boundary-map__arrow--#{kind}")
                end
              end
            end

            # Frames under everything; lines under the boxes, labels over both.
            @frames.each { |key, frame| draw_frame(s, key, frame) }
            @links.each { draw_line(s, it) }
            @reactors.each { draw_reactor(s, it) }
            @clients.each { |id, reactor| draw_client(s, id, reactor) }
            @links.each { draw_label(s, it) }
          end
        end

        private

        # Lays the map out: sets @boxes (each drawn reactor's or group's box,
        # by group_id, its top left), @hulls and @titles (each frame's outline,
        # and its title strip's top left), @paths (each link's SVG path) and
        # @width and @height.
        def compose
          stubs = @clients.transform_values(&:group_id)
          # A framed reactor's client is framed with it.
          groups = @frames.transform_values { |frame| frame[:members] + stubs.select { |_, owner| frame[:members].include?(owner) }.keys }
          layout = StressLayout.new(
            @size.map { |id, (w, h)| StressLayout::Node.new(id:, w:, h:) }, @links.map { [it.from, it.to] },
            groups:, seed: seeds, pad: FRAME_PAD, head: FRAME_HEAD,
            head_w: @frames.keys.to_h { [it, frame_title_w(it)] }, stubs:
          )
          @width = layout.width
          @height = layout.height
          @boxes = layout.boxes
          @hulls = layout.hulls
          @titles = layout.titles
          @paths = {}
          # Arrows between the same two boxes, either way, bowed apart: by
          # the way from the one to the other, so each way bows its own side.
          @links.group_by { [it.from, it.to].sort }.each do |(a, b), list|
            list = list.sort_by { [it.from == a ? 0 : 1, KINDS.index(it.kind) || 0] }
            list.each_with_index do |link, i|
              @paths[link.id] = curve(link.from, link.to, a, b, (i - (list.size - 1) / 2.0) * SPREAD)
            end
          end
        end

        # Where each box is drawn now (StressLayout's seed, to mirror the map
        # to): or, newly drawn, where its namespace's box was, or a
        # namespace's box where its reactors were.
        def seeds
          return {} if @seed.empty?

          @reactors.each_with_object({}) do |reactor, out|
            id = reactor.group_id
            at = @seed[id] || @seed[Boundaries::Grouped.key(id)]
            if !at && Boundaries::Group === reactor
              members = reactor.members.filter_map { @seed[it.group_id] }
              at = [members.sum(&:first) / members.size, members.sum(&:last) / members.size] if members.any?
            end
            out[id] = at if at
          end.merge(@seed.slice(*@clients.keys))
        end

        def centre(id)
          box = @boxes.fetch(id)
          w, h = @size.fetch(id)
          [box.x + w / 2.0, box.y + h / 2.0]
        end

        # From +from+'s box to +to+'s, bowed +offset+ out from straight, to
        # the side of the way from +a+ to +b+ (the two, in order).
        def curve(from, to, a, b, offset)
          p0 = centre(from)
          p2 = centre(to)
          ca = centre(a)
          cb = centre(b)
          len = Math.hypot(cb[0] - ca[0], cb[1] - ca[1])
          nx, ny = len.zero? ? [0, 1] : [-(cb[1] - ca[1]) / len, (cb[0] - ca[0]) / len]
          # A quadratic's middle is halfway to its control point.
          c = [(p0[0] + p2[0]) / 2.0 + nx * offset * 2, (p0[1] + p2[1]) / 2.0 + ny * offset * 2]
          s = rim(p0, c, @size.fetch(from))
          e = rim(p2, c, @size.fetch(to))
          c1 = [s[0] + (c[0] - s[0]) * 2 / 3.0, s[1] + (c[1] - s[1]) * 2 / 3.0]
          c2 = [e[0] + (c[0] - e[0]) * 2 / 3.0, e[1] + (c[1] - e[1]) * 2 / 3.0]
          "M #{f s[0]} #{f s[1]} C #{f c1[0]} #{f c1[1]} #{f c2[0]} #{f c2[1]} #{f e[0]} #{f e[1]}"
        end

        # Where a line from a box's middle towards +towards+ leaves the box,
        # +w+ by +h+.
        def rim(middle, towards, (w, h))
          dx = towards[0] - middle[0]
          dy = towards[1] - middle[1]
          return middle if dx.zero? && dy.zero?

          t = [dx.zero? ? Float::INFINITY : w / 2.0 / dx.abs, dy.zero? ? Float::INFINITY : h / 2.0 / dy.abs].min
          [middle[0] + dx * t, middle[1] + dy * t]
        end

        # Room for a frame's title and its collapse button.
        def frame_title_w(key) = @frames.fetch(key)[:label].length * CHAR_W + BUTTON + 24

        # The namespace's hull, its title above its reactors, and a button
        # beside the title collapsing it.
        def draw_frame(s, key, frame)
          hull = @hulls.fetch(key)
          tx, ty = @titles.fetch(key)
          s.g(class: 'boundary-map__frame', data: { frame: key }) do
            s.path(d: "M #{hull.map { |x, y| "#{f x} #{f y}" }.join(' L ')} Z", class: 'boundary-map__frame-box')
            s.text(x: f(tx), y: f(ty + FRAME_HEAD - 7), class: 'boundary-map__frame-title') { frame[:label] }
            bx = tx + frame[:label].length * CHAR_W + 10
            by = ty + (FRAME_HEAD - BUTTON) / 2.0
            s.g(class: 'boundary-map__collapse', role: 'button', tabindex: 0, data: @frame_data&.call(key) || {}) do
              s.title { "Collapse #{frame[:label]}" }
              s.rect(x: f(bx), y: f(by), width: BUTTON, height: BUTTON, rx: 4)
              s.path(d: "M #{f bx + 5} #{f by + BUTTON / 2.0} H #{f bx + BUTTON - 5}")
            end
          end
        end

        def draw_reactor(s, reactor)
          box = @boxes.fetch(reactor.group_id)
          kind = kind_of(reactor)
          url = @href&.call(reactor.group_id)
          group = lambda do
            data = { node: reactor.group_id }.merge(@node_data&.call(reactor) || {})
            # A collapsed namespace's box is a button, expanding it.
            button = Boundaries::Group === reactor ? { role: 'button', tabindex: 0, aria: { label: "Expand #{reactor.label}" } } : {}
            s.g(class: "boundary-map__node boundary-map__node--#{kind}", data:, **button) do
              s.title { tooltip(reactor) }
              s.rect(x: box.x, y: box.y, width: BOX_W, height: BOX_H, rx: 6, class: 'boundary-map__box')
              s.rect(x: box.x, y: box.y + 6, width: 3, height: BOX_H - 12, rx: 1.5, class: 'boundary-map__stripe')
              s.text(x: box.x + 14, y: box.y + 19, class: 'boundary-map__kind') do
                kind_line(reactor, kind)
              end
              s.text(x: box.x + 14, y: box.y + 36, class: 'boundary-map__name') do
                truncate(reactor.label, BOX_W - 24, CHAR_W)
              end
            end
          end
          url ? s.a(href: url, class: 'boundary-map__link') { group.call } : group.call
        end

        def kind_line(reactor, kind)
          if Boundaries::Group === reactor
            count = reactor.members.size
            return "#{count} reactor#{'s' unless count == 1} · #{reactor.inside} inside"
          end

          entries = reactor.entries.size
          # A client beside it says so.
          entries.zero? || @clients.any? ? kind.to_s : "#{kind} · #{entries} from outside"
        end

        # Where +reactor+'s commands from outside come in: a box of its own,
        # lit and dimmed along with its line.
        def draw_client(s, id, reactor)
          box = @boxes.fetch(id)
          url = @client_href&.call(reactor.group_id)
          group = proc do
            s.g(class: 'boundary-map__client', data: { node: id, ends: "#{id} #{reactor.group_id}" }) do
              s.title { "Commands sent to #{reactor.label} from outside its reactors: a UI, an API or a script#{' (their flows)' if url}" }
              s.rect(x: box.x, y: box.y, width: CLIENT_W, height: CLIENT_H, rx: CLIENT_H / 2.0, class: 'boundary-map__box')
              # A person: a head and shoulders.
              cx = box.x + 18
              cy = box.y + CLIENT_H / 2.0
              s.circle(cx: f(cx), cy: f(cy - 4), r: 3.5, class: 'boundary-map__client-icon')
              s.path(d: "M #{f cx - 6} #{f cy + 8} a 6 6 0 0 1 12 0", class: 'boundary-map__client-icon')
              s.text(x: f(box.x + 30), y: f(cy + 4), class: 'boundary-map__client-name') { 'Client' }
            end
          end
          url ? s.a(href: url, class: 'boundary-map__link') { group.call } : group.call
        end

        def tooltip(reactor)
          if Boundaries::Group === reactor
            return [reactor.label, *reactor.members.map { "  #{it.label}" },
                    "#{reactor.inside} crossings between them"].join("\n")
          end

          lines = [reactor.reactor&.name || reactor.group_id]
          lines << "Commands from outside: #{reactor.entries.join(', ')}" if reactor.entries.any?
          lines.join("\n")
        end

        def draw_line(s, link)
          d = @paths.fetch(link.id)
          s.path(d:, class: "boundary-map__edge boundary-map__edge--#{link.kind}", data: { ends: "#{link.from} #{link.to}" },
                 'marker-end': "url(##{@arrow}-#{link.kind})") do
            s.title { messages_title(link) }
          end
        end

        def messages_title(link) = link.crossings.map { "#{it.name} (#{it.relation})" }.join("\n")

        def draw_label(s, link)
          spot = @placed[link.id] or return

          lines = @labels.fetch(link.id)
          list = list?(lines)
          # A list reads down its bullets, from the left whichever side it's on.
          anchor = list ? 'start' : spot[:anchor]
          x = anchor == 'end' ? spot[:x] + spot[:w] : spot[:x]
          s.text(class: "boundary-map__label boundary-map__label--#{link.kind}", 'text-anchor': anchor,
                 data: { ends: "#{link.from} #{link.to}" }) do
            s.title { messages_title(link) }
            lines.each_with_index do |line, i|
              y = f(spot[:y] + LINE_H - 3 + i * LINE_H)
              if !list
                s.tspan(x: f(x), y:) { line }
              elsif more?(line)
                s.tspan(x: f(x + BULLET_W), y:, class: 'boundary-map__more') { line }
              else
                s.tspan(x: f(x), y:, class: 'boundary-map__bullet', aria: { hidden: 'true' }) { '•' }
                s.tspan(x: f(x + BULLET_W), y:) { line }
              end
            end
          end
        end

        BULLET_W = 8 # a listed message's bullet, and the space after it

        # Two messages or more: drawn as a list, each bulleted.
        def list?(lines) = lines.size > 1

        def more?(line) = line.match?(/\A\+\d+ more\z/)

        LABEL_GAP = 5   # between a line and its label
        CLEARANCE = 3   # around labels and boxes, kept free of other labels
        SLIDES = [0, 16, 32].freeze # how far out from its line a label may go, when there's no room by it

        # Each label beside its own line, where it overlaps no box, title and
        # no other label: the spot nearest the middle of the line, on its
        # right if there's room, else its left, else above or below it;
        # failing those, a little further out (SLIDES). The most lines first,
        # they're hardest to fit. A label with no free spot goes where it
        # covers least.
        #
        # @return [Hash{String => Hash}] link id => {x:, y:, w:, h:, anchor:}, its box's top left
        def place_labels
          taken = @boxes.map { |id, box| w, h = @size.fetch(id); [box.x, box.y, box.x + w, box.y + h] } +
                  @titles.map { |key, (x, y)| [x, y, x + frame_title_w(key), y + FRAME_HEAD] }
          labelled = @links.select { @labels.fetch(it.id).any? }
          labelled.sort_by { -@labels.fetch(it.id).size }.to_h do |link|
            lines = @labels.fetch(link.id)
            w = lines.map(&:length).max * LABEL_CHAR_W + (list?(lines) ? BULLET_W : 0)
            h = lines.size * LINE_H
            points = candidates(@paths.fetch(link.id))
            # Right beside the line first; then further out, still on its side.
            spots = SLIDES.flat_map do |out|
              points.flat_map do |px, py|
                [[px + LABEL_GAP + out, py - h / 2.0, 'start'], [px - LABEL_GAP - out - w, py - h / 2.0, 'end'],
                 [px - w / 2.0, py - LABEL_GAP - out - h, 'start'], [px - w / 2.0, py + LABEL_GAP + out, 'start']]
              end
            end
            free = spots.find { |x, y, _| taken.none? { overlap?(it, [x, y, x + w, y + h]) } }
            # None free: where it covers least of what's there.
            free ||= spots.min_by { |x, y, _| taken.sum { overlap_area(it, [x, y, x + w, y + h]) } }
            x, y, anchor = free || [0, 0, 'start']
            taken << [x, y, x + w, y + h]
            [link.id, { x:, y:, w:, h:, anchor: }]
          end
        end

        # Points along a path's run between its boxes, the middle first, then
        # out towards its ends.
        def candidates(d)
          points = sample(d)
          return points if points.size < 3

          # Labels keep off the boxes themselves (#place_labels), so any point
          # down the run will do.
          ys = points.map(&:last)
          middle = (ys.min + ys.max) / 2.0
          points.sort_by { (it[1] - middle).abs }
        end

        STEP = 1.5 # pixels between the points tried along a line

        # Points every STEP pixels or so along an SVG path of M, L and C commands.
        def sample(d)
          points = []
          at = nil
          d.scan(/([MLC])([^MLC]*)/).each do |cmd, args|
            nums = args.scan(/-?\d+(?:\.\d+)?/).map(&:to_f).each_slice(2).to_a
            case cmd
            in 'M' then at = nums.first
            in 'L'
              nums.each do |to|
                n = [(Math.hypot(to[0] - at[0], to[1] - at[1]) / STEP).ceil, 1].max
                points.concat((1..n).map { |i| t = i.fdiv(n); [at[0] + (to[0] - at[0]) * t, at[1] + (to[1] - at[1]) * t] })
                at = to
              end
            in 'C'
              nums.each_slice(3) do |c1, c2, to|
                # The control polygon is at least as long as the curve.
                n = [[at, c1, c2, to].each_cons(2).sum { |p, q| Math.hypot(q[0] - p[0], q[1] - p[1]) }.fdiv(STEP).ceil, 1].max
                points.concat((1..n).map { |i| bezier(at, c1, c2, to, i.fdiv(n)) })
                at = to
              end
            end
          end
          points
        end

        def bezier(p0, p1, p2, p3, t)
          u = 1 - t
          [0, 1].map { |k| u**3 * p0[k] + 3 * u**2 * t * p1[k] + 3 * u * t**2 * p2[k] + t**3 * p3[k] }
        end

        def overlap_area((ax1, ay1, ax2, ay2), (bx1, by1, bx2, by2))
          [[ax2, bx2].min - [ax1, bx1].max + CLEARANCE, 0].max * [[ay2, by2].min - [ay1, by1].max + CLEARANCE, 0].max
        end

        def overlap?((ax1, ay1, ax2, ay2), (bx1, by1, bx2, by2))
          ax1 < bx2 + CLEARANCE && bx1 < ax2 + CLEARANCE && ay1 < by2 + CLEARANCE && by1 < ay2 + CLEARANCE
        end

        # A line for each message, at most MAX_LINES: past that, the first
        # two and how many more. Reads go unlabelled: there are many, and a
        # label slot each crowds the gaps they cross, pushing other lines'
        # labels, and so their lines, aside. Their messages are in the
        # line's tooltip, and the table.
        def label_lines(link)
          return [] if link.kind == :projection

          names = link.crossings.map { @short.fetch(it.name) }.uniq
          # A client's, all one way in: how many, past a few.
          return ["#{names.size} commands"] if @clients.key?(link.from) && names.size > MAX_LINES

          names = names.first(MAX_LINES - 1) + ["+#{names.size - MAX_LINES + 1} more"] if names.size > MAX_LINES
          names
        end

        # Each message's class name, as short as it can be without two of them
        # reading the same: Parcel::Started next to Trip::Started, just
        # OrderPlaced when it's the only one.
        def short_names(names)
          names.to_h do |name|
            parts = name.split('::')
            others = (names - [name]).map { it.split('::') }
            size = (1..parts.size).find { |n| others.none? { it.last(n) == parts.last(n) } } || parts.size
            [name, parts.last(size).join('::')]
          end
        end

        # Two rules per reactor: hovering it dims every line and label but its
        # own, and so does picking it (its box lit, .is-selected, as the full
        # screen map does), while no box is hovered.
        def highlight_rules
          rules = @reactors.flat_map do |reactor|
            id = reactor.group_id.gsub(/["\\]/) { "\\#{it}" }
            others = "[data-ends]:not([data-ends~=\"#{id}\"]) { opacity: 0.12; }"
            [
              ".boundary-map:has([data-node=\"#{id}\"]:hover) #{others}",
              ".boundary-map:not(:has([data-node]:hover)):has([data-node=\"#{id}\"].is-selected) #{others}"
            ]
          end
          raw safe(rules.join("\n"))
        end

        def kind_of(reactor)
          return 'namespace' if Boundaries::Group === reactor

          klass = reactor.reactor
          return 'reactor' unless Module === klass

          Boundaries::KINDS.find { |base, _| klass <= base }&.last || 'reactor'
        end

        def truncate(text, width, char_w)
          max = (width / char_w).floor
          text.length > max ? "#{text[0, max - 1]}…" : text
        end

        def f(n) = n.round(1)
      end
    end
  end
end
