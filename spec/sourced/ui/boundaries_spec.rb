# frozen_string_literal: true

require 'spec_helper'
require 'nokogiri'
require 'sourced/ui/components'
require_relative '../../support/spec_shop'
require_relative '../../support/spec_light'
require_relative '../../support/spec_alarm'

RSpec.describe Sourced::UI::Boundaries do
  subject(:boundaries) { described_class.build(Sourced::Topology.build(SpecShop::REACTORS), SpecShop::REACTORS) }

  def crossing(from, to, name)
    boundaries.crossings.find { it.from == from.group_id && it.to == to&.group_id && it.name == name.name }
  end

  it 'takes events from the decider appending them, not whichever reactor registered first' do
    # Listings registers first, so the topology's event node names it.
    expect(Sourced::Topology.build(SpecShop::REACTORS).find { it.id == SpecShop::OrderPlaced.type }.group_id)
      .to eq(SpecShop::Listings.group_id)

    expect(crossing(SpecShop::Orders, SpecShop::Listings, SpecShop::OrderPlaced).relation).to eq(:projects)
    expect(boundaries.crossings.select { it.from == SpecShop::Listings.group_id }).to be_empty
  end

  it 'has events reacted to and commands dispatched cross the way the message goes' do
    expect(crossing(SpecShop::Orders, SpecShop::Checkout, SpecShop::OrderPlaced))
      .to have_attributes(kind: :event, relation: :reacts, via: 'reaction(SpecShop::OrderPlaced)')
    expect(crossing(SpecShop::Checkout, SpecShop::Payments, SpecShop::ChargePayment))
      .to have_attributes(kind: :command, relation: :dispatches)
    expect(crossing(SpecShop::Checkout, SpecShop::Orders, SpecShop::ConfirmOrder).relation).to eq(:dispatches)
  end

  it 'has a parent machine start its child, and the child finish back into it' do
    expect(crossing(SpecShop::Shipment, SpecShop::Parcel, SpecShop::Parcel::Started).relation).to eq(:starts)
    expect(crossing(SpecShop::Parcel, SpecShop::Shipment, SpecShop::Parcel::Finished).relation).to eq(:reacts)
  end

  it "leaves out what goes on inside a reactor" do
    expect(boundaries.crossings).to all(satisfy { it.from != it.to })
    expect(boundaries.crossings.map(&:name)).not_to include(SpecShop::PlaceOrder.name, SpecShop::OrderConfirmed.name)
  end

  it 'links each pair of reactors one way, by kind' do
    links = boundaries.links.to_h { [[it.from, it.to], it.kind] }
    expect(links).to include(
      [SpecShop::Orders.group_id, SpecShop::Listings.group_id] => :projection,
      [SpecShop::Orders.group_id, SpecShop::Checkout.group_id] => :event,
      [SpecShop::Checkout.group_id, SpecShop::Orders.group_id] => :command,
      [SpecShop::Shipment.group_id, SpecShop::Parcel.group_id] => :command
    )
    expect(boundaries.links.map(&:id).uniq.size).to eq(boundaries.links.size)
  end

  it 'lists the commands each reactor takes from outside' do
    expect(boundaries.reactor(SpecShop::Orders.group_id).entries).to eq([SpecShop::PlaceOrder.type])
    expect(boundaries.reactor(SpecShop::Payments.group_id).entries).to be_empty
    # Its Stop is its parent's to send.
    expect(boundaries.reactor(SpecShop::Parcel.group_id).entries).to eq([SpecShop::Deliver.type])
  end

  describe 'from a topology alone' do
    def node(type, id, group, **rest) = { type:, id:, name: "X::#{id}", group_id: group, group_label: group, produces: [], **rest }

    it 'lists consumed events nobody declares appending, and commands sent to no registered reactor' do
      topology = [
        node('command', 'a.go', 'a', produces: ['a.went']),
        node('automation', 'b-aut', 'b', consumes: ['a.went', 'mystery'], produces: ['elsewhere.do']),
        node('event', 'a.went', 'a'),
        node('event', 'mystery', 'a')
      ]
      boundaries = described_class.build(topology)

      expect(boundaries.unattributed).to eq([['mystery', 'X::mystery', ['b', :reacts, 'X::b-aut']]])
      expect(boundaries.crossings.map { [it.from, it.to, it.message] })
        .to contain_exactly(['a', 'b', 'a.went'], ['b', nil, 'elsewhere.do'])
      expect(boundaries.links.map { [it.from, it.to] }).to eq([['a', 'b']])
    end

    it 'lists the reactors nothing crosses into or out of' do
      boundaries = described_class.build([node('command', 'c.go', 'c', produces: [])])
      expect(boundaries).to be_empty
      expect(boundaries.isolated.map(&:group_id)).to eq(['c'])
    end
  end
end

RSpec.describe Sourced::UI::Components::BoundaryMap do
  let(:boundaries) { Sourced::UI::Boundaries.build(Sourced::Topology.build(SpecShop::REACTORS), SpecShop::REACTORS) }

  it 'draws a box for each linked reactor, linked to its page, and an arrow for each link' do
    html = described_class.new(boundaries, href: ->(id) { "/reactors/#{id}" }).call
    expect(html.scan('class="boundary-map__node ').size).to eq(6)
    expect(html.scan('class="boundary-map__edge ').size).to eq(boundaries.links.size)
    expect(html).to include('href="/reactors/spec_shop.checkout"', '>ChargePayment<', 'decider · 1 from outside')
  end

  it "dims what isn't a reactor's own lines while it's hovered, or picked with nothing hovered" do
    html = described_class.new(boundaries).call
    expect(html).to include(
      '.boundary-map:has([data-node="spec_shop.checkout"]:hover) [data-ends]:not([data-ends~="spec_shop.checkout"])',
      '.boundary-map:not(:has([data-node]:hover)):has([data-node="spec_shop.checkout"].is-selected) [data-ends]:not([data-ends~="spec_shop.checkout"])'
    )
  end

  it 'leaves out reads, and the reactors only they link, without projections' do
    html = described_class.new(boundaries, projections: false).call
    expect(html).not_to include('boundary-map__edge--projection', 'SpecShop::Listings')
    expect(html.scan('class="boundary-map__node ').size).to eq(5)
  end

  it 'draws, with clients, a client sending each reactor its commands from outside, just beside it' do
    map = described_class.new(boundaries, clients: true)
    html = map.call
    client = "#{described_class::CLIENT}#{SpecShop::Orders.group_id}"
    expect(html).to include(%(data-node="#{client}"), %(data-ends="#{client} #{SpecShop::Orders.group_id}"), '>PlaceOrder<')
    expect(html).not_to include('· 1 from outside')
    # One for each reactor taking commands from outside, none for the rest.
    expect(html.scan('class="boundary-map__client"').size).to eq(boundaries.reactors.count { it.entries.any? })
    boxes = map.instance_variable_get(:@boxes)
    middle = ->(id) { boxes.fetch(id).then { [it.x, it.y] } }
    far = ->(a, b) { Math.hypot(middle.(a)[0] - middle.(b)[0], middle.(a)[1] - middle.(b)[1]) }
    others = boxes.keys - [client, SpecShop::Orders.group_id]
    expect(far.(client, SpecShop::Orders.group_id)).to be < others.map { far.(client, it) }.min

    expect(described_class.new(boundaries).call).not_to include('boundary-map__client')
  end

  it 'lists an arrow\'s messages, two or more, each bulleted' do
    html = described_class.new(boundaries, clients: true).call
    label = Nokogiri::HTML(html).css('text.boundary-map__label').find { it['data-ends'].start_with?(described_class::CLIENT + SpecShop::Shipment.group_id) }
    expect(label.css('tspan').map(&:text)).to eq(%w[• Ship • AddParcel])
    expect(label['text-anchor']).to eq('start')
    # One message: just its name.
    single = Nokogiri::HTML(html).css('text.boundary-map__label').find { it.css('tspan').map(&:text) == ['PlaceOrder'] }
    expect(single).not_to be_nil
  end

  it 'draws a reactor linked to none, reads or not: only read models go with the reads' do
    reactors = SpecShop::REACTORS + [SpecLight]
    lonely = Sourced::UI::Boundaries.build(Sourced::Topology.build(reactors), reactors)
    [true, false].each do |projections|
      expect(described_class.new(lonely, projections:).call).to include(%(data-node="#{SpecLight.group_id}"))
    end
  end
end

RSpec.describe Sourced::UI::Components::BoundaryMap, 'drawn twice on a page' do
  it 'gives each drawing arrowheads of its own' do
    boundaries = Sourced::UI::Boundaries.build(Sourced::Topology.build(SpecShop::REACTORS), SpecShop::REACTORS)
    ids = [true, false].map { described_class.new(boundaries, projections: it).call.scan(/<marker id="([^"]+)"/).flatten }
    expect(ids[0] & ids[1]).to be_empty
  end
end

require 'sourced/ui/dashboard'

RSpec.describe Sourced::UI::Dashboard::Components::TopologyCrossings do
  def render(reactors)
    context = Struct.new(:request) { def url(path) = path }.new(Struct.new(:env, :path, :path_info).new({}, '/topology', '/topology'))
    described_class.new(boundaries: Sourced::UI::Boundaries.build(Sourced::Topology.build(reactors), reactors)).call(context:)
  end

  it 'lists the self-contained reactors beside the crossings' do
    html = render(SpecShop::REACTORS + [SpecLight])
    expect(html).to include('Self-contained (1)', 'href="/reactors/spec_light"', 'Crossings (8)')
  end

  it 'says so when nothing crosses' do
    expect(render([SpecLight])).to include('No messages cross between the registered reactors')
  end
end

RSpec.describe Sourced::UI::Components::BoundaryMap, 'around a hub' do
  # A reactor appending events that five others react to, each dispatching
  # commands back, and four read models reading its events: one gap crossed
  # by many lines, half of them labelled. Laid out with a slot per label in
  # the gap, the labels pushed lines out past their ends, up to 160px.
  let(:boundaries) do
    node = ->(type, id, group, **rest) { { type:, id:, name: "Hub::#{id.split('.').last}", group_id: group, group_label: group, produces: [], **rest } }
    topology = (1..5).flat_map do |n|
      events = (1..2).map { "hub.Spoke#{n}Outcome#{it}Recorded" }
      commands = (1..2).map { "hub.RecordSpoke#{n}Outcome#{it}" }
      commands.zip(events).flat_map { |c, e| [node.('command', c, 'hub', produces: [e]), node.('event', e, 'hub')] } +
        [node.('automation', "spoke#{n}-aut", "spoke#{n}", consumes: events, produces: commands), node.('command', "spoke#{n}.Handle", "spoke#{n}")]
    end
    events = topology.select { it[:type] == 'event' }.map { it[:id] }.first(3)
    topology += (1..4).map { { type: 'readmodel', id: "list#{it}-rm", name: "list#{it}", group_id: "list#{it}", group_label: "list#{it}", consumes: events, produces: [] } }
    Sourced::UI::Boundaries.build(topology)
  end
  let(:map) { described_class.new(boundaries) }

  def rect(spot) = [spot[:x], spot[:y], spot[:x] + spot[:w], spot[:y] + spot[:h]]
  def overlap?((ax1, ay1, ax2, ay2), (bx1, by1, bx2, by2)) = ax1 < bx2 && bx1 < ax2 && ay1 < by2 && by1 < ay2

  it 'places every label clear of the others and of the boxes' do
    placed = map.instance_variable_get(:@placed).values.map { rect(it) }
    boxes = map.instance_variable_get(:@boxes).values.map { [it.x, it.y, it.x + described_class::BOX_W, it.y + described_class::BOX_H] }

    expect(placed.size).to eq(10)
    expect(placed.combination(2).count { |a, b| overlap?(a, b) }).to eq(0)
    expect(placed.product(boxes).count { |a, b| overlap?(a, b) }).to eq(0)
  end

end

RSpec.describe Sourced::UI::Boundaries::Grouped do
  def node(type, id, group, **rest) = { type:, id:, name: "X::#{id}", group_id: group, group_label: group, produces: [], **rest }

  # billing.invoices dispatches to billing.payments (inside billing), reacts
  # to orders.cart's event (orders into billing), and audit, a reactor of
  # one segment, reads orders.cart's event.
  let(:boundaries) do
    Sourced::UI::Boundaries.build([
      node('command', 'orders.checkout', 'orders.cart', produces: ['orders.checked_out']),
      node('event', 'orders.checked_out', 'orders.cart'),
      node('automation', 'invoices-aut', 'billing.invoices', consumes: ['orders.checked_out'], produces: ['billing.charge']),
      node('command', 'billing.charge', 'billing.payments', produces: []),
      node('readmodel', 'audit-rm', 'audit', consumes: ['orders.checked_out'])
    ])
  end
  subject(:grouped) { boundaries.grouped }

  it 'puts reactors sharing a group_id prefix together, a reactor of one segment alone' do
    expect(grouped.reactors.map(&:group_id)).to contain_exactly('orders.*', 'billing.*', 'audit')
    billing = grouped.reactor('billing.*')
    expect(billing).to have_attributes(members: contain_exactly(have_attributes(group_id: 'billing.invoices'), have_attributes(group_id: 'billing.payments')),
                                       inside: 1, reactor: nil)
    expect(grouped.reactor('audit')).to be_a(Sourced::UI::Boundaries::Reactor)
  end

  it 'links only what crosses from one namespace to another' do
    expect(grouped.links.map { [it.from, it.to, it.kind] })
      .to contain_exactly(['orders.*', 'billing.*', :event], ['orders.*', 'audit', :projection])
    expect(grouped.crossings.map(&:name)).not_to include('X::billing.charge')
  end

  it 'is drawn like reactors, a box per namespace' do
    html = Sourced::UI::Components::BoundaryMap.new(grouped).call
    expect(html).to include('boundary-map__node--namespace', '2 reactors · 1 inside')
    expect(html.scan(/<marker id="bm-arrow-ns-all/).size).to eq(3)
  end
end

RSpec.describe Sourced::UI::Components::BoundaryMap, 'with namespaces framed or collapsed' do
  def node(type, id, group, **rest) = { type:, id:, name: "X::#{id}", group_id: group, group_label: group, produces: [], **rest }

  # Two namespaces of two reactors each, linked inside and across both ways,
  # read by audit (on its own) and reacted to by c.only (a namespace of one).
  let(:boundaries) do
    Sourced::UI::Boundaries.build([
      node('command', 'a.start', 'a.one', produces: ['a.started']),
      node('event', 'a.started', 'a.one'),
      node('automation', 'two-aut', 'a.two', consumes: ['a.started'], produces: ['b.go']),
      node('command', 'b.go', 'b.one', produces: ['b.gone']),
      node('event', 'b.gone', 'b.one'),
      node('automation', 'b2-aut', 'b.two', consumes: ['b.gone'], produces: ['a.start']),
      node('readmodel', 'audit-rm', 'audit', consumes: ['a.started', 'b.gone']),
      node('automation', 'c-aut', 'c.only', consumes: ['b.gone'])
    ])
  end

  def frames(keys) = keys.to_h { [it, { label: it.delete_suffix('.*'), members: boundaries.namespaces.fetch(it).map(&:group_id) }] }

  def map(collapsed: [])
    view = boundaries.view(collapsed:)
    described_class.new(view, frames: frames(boundaries.namespaces.keys - collapsed))
  end

  def ends(d)
    nums = d.scan(/-?\d+(?:\.\d+)?/).map(&:to_f).each_slice(2).to_a
    [nums.first, nums.last]
  end

  # On the box's outline: its top or bottom, or a side (a line drawn
  # straight across, between boxes side by side).
  def on_box?((x, y), box, w, h)
    across = x.between?(box.x - 0.5, box.x + w + 0.5) && ((y - box.y).abs < 0.6 || (y - box.y - h).abs < 0.6)
    down = y.between?(box.y - 0.5, box.y + h + 0.5) && ((x - box.x).abs < 0.6 || (x - box.x - w).abs < 0.6)
    across || down
  end

  it 'collapses only namespaces of two or more reactors' do
    expect(boundaries.namespaces.keys).to contain_exactly('a.*', 'b.*')
  end

  it 'groups only the namespaces collapsed, leaving the rest reactors' do
    view = boundaries.view(collapsed: ['a.*'])
    expect(view.reactors.map(&:group_id)).to contain_exactly('a.*', 'b.one', 'b.two', 'audit', 'c.only')
    expect(view.links.map { [it.from, it.to] }).to include(['a.*', 'b.one'], ['b.two', 'a.*'], ['b.one', 'b.two'])
  end

  # A point inside a convex polygon (on the inner side of every edge).
  def inside?((px, py), polygon)
    signs = polygon.each_with_index.map do |(x1, y1), k|
      x2, y2 = polygon[(k + 1) % polygon.size]
      (x2 - x1) * (py - y1) - (y2 - y1) * (px - x1)
    end
    signs.all? { it >= -0.01 } || signs.all? { it <= 0.01 }
  end

  def corners(box) = [[box.x, box.y], [box.x + described_class::BOX_W, box.y], [box.x, box.y + described_class::BOX_H],
                      [box.x + described_class::BOX_W, box.y + described_class::BOX_H]]

  def apart?((ax1, ay1, ax2, ay2), (bx1, by1, bx2, by2)) = ax2 <= bx1 || bx2 <= ax1 || ay2 <= by1 || by2 <= ay1

  it "hulls each expanded namespace's reactors, with no other box in it, no two hulls overlapping nor boxes" do
    [[], ['a.*'], ['b.*']].each do |collapsed|
      m = map(collapsed:)
      boxes = m.instance_variable_get(:@boxes)
      hulls = m.instance_variable_get(:@hulls)
      expect(hulls.keys).to match_array(%w[a.* b.*] - collapsed)
      hulls.each do |key, hull|
        members = boundaries.namespaces.fetch(key).map(&:group_id)
        members.each { |id| expect(corners(boxes.fetch(id))).to all(satisfy { inside?(it, hull) }), "#{collapsed}: #{id} out of #{key}" }
        (boxes.keys - members).each do |id|
          expect(corners(boxes.fetch(id)).none? { inside?(it, hull) }).to be(true), "#{collapsed}: #{id} inside #{key}"
        end
      end
      hulls.values.combination(2).each { |g, h| expect(g.none? { inside?(it, h) } && h.none? { inside?(it, g) }).to be(true) }
      rects = boxes.values.map { [it.x, it.y, it.x + described_class::BOX_W, it.y + described_class::BOX_H] }
      expect(rects.combination(2).all? { |a, b| apart?(a, b) }).to be(true), "#{collapsed}: boxes overlap"
    end
  end

  it 'lays the same map out the same way every time' do
    expect(map.call).to eq(map.call)
  end

  it 'redrawn from where its boxes are drawn, lays them out the same, mirrored to keep to them' do
    view = boundaries.view(collapsed: [])
    frames = frames(boundaries.namespaces.keys)
    boxes = map.instance_variable_get(:@boxes)
    middle = ->(b) { [b.x + described_class::BOX_W / 2.0, b.y + described_class::BOX_H / 2.0] }
    # Each box's middle against the drawing's middle.
    shape = ->(set) { mid = set.values.map(&middle).transpose.map { it.sum / it.size }; set.transform_values { m = middle.(it); [m[0] - mid[0], m[1] - mid[1]] } }
    drawn = shape.(boxes)
    # Drawn mirrored across: redrawn, it's mirrored the same way.
    flipped = boxes.transform_values { |b| [-middle.(b)[0], middle.(b)[1]] }
    after = shape.(described_class.new(view, frames:, seed: flipped).instance_variable_get(:@boxes))
    drawn.each { |id, (x, y)| expect(after.fetch(id)[0]).to be_within(1).of(-x); expect(after.fetch(id)[1]).to be_within(1).of(y) }
    # Drawn as it is: the same.
    same = shape.(described_class.new(view, frames:, seed: boxes.transform_values(&middle)).instance_variable_get(:@boxes))
    drawn.each { |id, (x, y)| expect(same.fetch(id)).to match([be_within(1).of(x), be_within(1).of(y)]) }
  end

  it 'runs every line from its own box to the other, through the frames between' do
    [[], ['a.*'], ['a.*', 'b.*']].each do |collapsed|
      m = map(collapsed:)
      boxes = m.instance_variable_get(:@boxes)
      m.instance_variable_get(:@links).each do |link|
        from, to = ends(m.instance_variable_get(:@paths).fetch(link.id))
        expect(on_box?(from, boxes.fetch(link.from), described_class::BOX_W, described_class::BOX_H)).to be(true), "#{collapsed} #{link.from} -> #{link.to} starts at #{from}"
        expect(on_box?(to, boxes.fetch(link.to), described_class::BOX_W, described_class::BOX_H)).to be(true), "#{collapsed} #{link.from} -> #{link.to} ends at #{to}"
      end
    end
  end

  it "draws a namespace collapsed only when it would be framed expanded, with reads or without" do
    context = Struct.new(:request) { def url(path) = path }.new(Struct.new(:env, :path, :path_info).new({}, '/topology', '/topology'))
    diagram = Sourced::UI::Dashboard::Components::BoundaryMaps::Diagram
    # q's reactors are linked only by reads.
    reads_only = Sourced::UI::Boundaries.build([
      node('command', 'p.do', 'p.one', produces: ['p.done']), node('event', 'p.done', 'p.one'),
      node('automation', 'p-aut', 'p.two', consumes: ['p.done']),
      node('readmodel', 'q1-rm', 'q.one', consumes: ['p.done']), node('readmodel', 'q2-rm', 'q.two', consumes: ['p.done'])
    ])
    [boundaries, reads_only].each do |b|
      b.namespaces.each_key do |key|
        [true, false].each do |projections|
          collapsed = diagram.new(boundaries: b, collapsed: [key], projections:).call(context:).include?(%(data-node="#{key}"))
          framed = diagram.new(boundaries: b, collapsed: [], projections:).call(context:).include?(%(data-frame="#{key}"))
          expect(collapsed).to eq(framed), "#{key}, reads #{projections}: collapsed #{collapsed}, framed #{framed}"
        end
      end
    end
  end

  it 'labels lines both ways between two boxes clear of each other and the boxes, bowed apart' do
    # s starts both; m and k each send the other several messages.
    pair = Sourced::UI::Boundaries.build([
      node('command', 's.go', 's.one', produces: ['s.went']), node('event', 's.went', 's.one'),
      node('command', 'm.draft', 'm.one', produces: ['m.drafted', 'm.redrafted', 'm.filed']),
      node('event', 'm.drafted', 'm.one'), node('event', 'm.redrafted', 'm.one'), node('event', 'm.filed', 'm.one'),
      node('command', 'k.start', 'k.one', produces: []),
      node('automation', 's-aut', 's.one', consumes: ['s.went'], produces: ['m.draft', 'k.start']),
      node('command', 'm.suggest', 'm.one', produces: []), node('command', 'm.fail', 'm.one', produces: []),
      node('command', 'm.choose', 'm.one', produces: []),
      node('automation', 'k-aut', 'k.one', consumes: ['m.drafted', 'm.redrafted', 'm.filed'], produces: ['m.suggest', 'm.fail', 'm.choose'])
    ])
    m = described_class.new(pair)
    links = m.instance_variable_get(:@links).select { [it.from, it.to].sort == %w[k.one m.one] }
    expect(links.size).to eq(2)
    paths = links.map { m.instance_variable_get(:@paths).fetch(it.id) }
    expect(paths.uniq.size).to eq(2)
    spots = links.map { m.instance_variable_get(:@placed).fetch(it.id) }.map { [it[:x], it[:y], it[:x] + it[:w], it[:y] + it[:h]] }
    boxes = m.instance_variable_get(:@boxes).values.map { [it.x, it.y, it.x + described_class::BOX_W, it.y + described_class::BOX_H] }
    expect(apart?(*spots)).to be(true)
    expect(spots.product(boxes).all? { |a, b| apart?(a, b) }).to be(true)
  end

  it 'draws a collapsed namespace, linked or not, and a frame with its collapse button' do
    html = map(collapsed: ['a.*']).call
    expect(html).to include('data-node="a.*"', 'data-frame="b.*"', 'boundary-map__collapse')
    lonely = Sourced::UI::Boundaries.build([node('automation', 'x', 'q.one'), node('automation', 'y', 'q.two')])
    expect(described_class.new(lonely.view(collapsed: ['q.*'])).call).to include('data-node="q.*"')
  end
end

RSpec.describe Sourced::UI::Dashboard::Components::TopologyPage do
  let(:boundaries) { Sourced::UI::Boundaries.build(Sourced::Topology.build(SpecShop::REACTORS), SpecShop::REACTORS) }

  def render(**options)
    context = Struct.new(:request) { def url(path) = path }.new(Struct.new(:env, :path, :path_info).new({}, '/topology', '/topology'))
    described_class.new(boundaries:, **options).call(context:)
  end

  it 'fills the page below the nav with the map, to pan and zoom, and its controls' do
    html = render
    expect(html).to include('class="nav"', 'class="topology-full"', 'data-pan-zoom', 'data-zoom="fit"', 'id="reactor-panel"',
                            'id="topology-map"', 'id="topology-map-next" hidden', 'Expand all', 'Collapse all')
    expect(html).not_to include('data-fullscreen', 'Crossings', '/topology/map', 'By namespace')
    # One map, every namespace expanded: its reactors framed.
    expect(html.scan('<svg class="boundary-map"').size).to eq(1)
    expect(html).to include('data-frame="spec_shop.*"', 'data-node="spec_shop.checkout"')
  end

  it 'starts with the namespaces and reads as given' do
    html = render(collapsed: ['spec_shop.*'], projections: false)
    expect(html).to include('{&quot;projections&quot;:false,&quot;clients&quot;:true,&quot;collapsed&quot;:[&quot;spec_shop.*&quot;],&quot;selected&quot;:&quot;&quot;',
                            'data-node="spec_shop.*"')
    expect(html).not_to include('data-frame=', 'data-node="spec_shop.checkout"')
  end

  it 'starts with reads shown, however many there are' do
    # More read models: reads outnumber the other links.
    boards = %w[SpecBoardA SpecBoardB SpecBoardC].map do |name|
      stub_const(name, Class.new(Sourced::Projector::EventSourced) do
        partition_by :order_id
        evolve(SpecShop::OrderPlaced) { |*| nil }
        evolve(SpecShop::PaymentCharged) { |*| nil }
      end)
    end
    reactors = SpecShop::REACTORS + boards
    reads = Sourced::UI::Boundaries.build(Sourced::Topology.build(reactors), reactors)
    context = Struct.new(:request) { def url(path) = path }.new(Struct.new(:env, :path, :path_info).new({}, '/topology', '/topology'))
    html = described_class.new(boundaries: reads).call(context:)
    expect(reads.links.count { it.kind == :projection }).to be > reads.links.count { it.kind != :projection }
    expect(html).to include('{&quot;projections&quot;:true', 'class="switch"')
  end

  it "expands a collapsed namespace with a click on it, and collapses a frame with its button" do
    collapsed = render(collapsed: ['spec_shop.*'])
    refresh = '$positions = JSON.stringify(window.topologyPositions?.() ?? {}); $anchor = &quot;spec_shop.*&quot;; @get(&quot;/topology&quot;)'
    expect(collapsed).to include("$collapsed = $collapsed.filter(key => key !== &quot;spec_shop.*&quot;); #{refresh}")
    expect(render).to include("$collapsed = [...$collapsed, &quot;spec_shop.*&quot;]; #{refresh}")
  end

  it "starts with a box picked and its panel open, closing back to /topology" do
    panel = Sourced::UI::Dashboard::Components::ReactorPanel.new(boundaries:, group_id: SpecShop::Checkout.group_id,
                                                                 topology: Sourced::Topology.build(SpecShop::REACTORS),
                                                                 reactors: SpecShop::REACTORS)
    html = render(panel:)
    expect(html).to include('&quot;selected&quot;:&quot;spec_shop.checkout&quot;', 'class="reactor-panel is-open"',
                            'data-topology-url="/topology"', 'data-on:topology-navigate__window=',
                            "history.pushState(null, '', &quot;/topology&quot; + location.search)")
  end

  it 'says so when nothing crosses' do
    html = described_class.new(boundaries: Sourced::UI::Boundaries.build(Sourced::Topology.build([SpecLight]), [SpecLight]))
                          .call(context: Struct.new(:request) { def url(path) = path }.new(Struct.new(:env, :path, :path_info).new({}, '/topology', '/topology')))
    expect(html).to include('No messages cross between the registered reactors')
  end
end

RSpec.describe Sourced::UI::Dashboard::Components::BoundaryMaps do
  it 'declares its pan and zoom script, from the file beside it' do
    script = described_class.assets.find { it.name == 'topology/boundary_map.js' }
    expect(script).to have_attributes(kind: :js, path: File.expand_path('../../../lib/sourced/ui/dashboard/components/boundary_map.js', __dir__))
    expect(File).to exist(script.path)
  end

  it 'has a click on a box open its panel, rather than its page, and light it' do
    boundaries = Sourced::UI::Boundaries.build(Sourced::Topology.build(SpecShop::REACTORS), SpecShop::REACTORS)
    context = Struct.new(:request) { def url(path) = path }.new(Struct.new(:env, :path, :path_info).new({}, '/topology', '/topology'))
    html = described_class.new(boundaries:).call(context:)
    expect(html).to include('data-on:click__prevent="$selected = &quot;spec_shop.checkout&quot;; @get(&quot;/topology/spec_shop.checkout&quot;)',
                            %(data-class:is-selected="$selected == &quot;spec_shop.checkout&quot;"), 'id="reactor-panel"')
  end
end

RSpec.describe Sourced::UI::Dashboard::Components::ReactorPanel do
  let(:topology) { Sourced::Topology.build(SpecShop::REACTORS) }
  let(:boundaries) { Sourced::UI::Boundaries.build(topology, SpecShop::REACTORS) }
  let(:context) { Struct.new(:request) { def url(path) = path }.new(Struct.new(:env, :path, :path_info).new({}, '/topology', '/topology')) }

  def render(group_id) = described_class.new(boundaries:, group_id:, topology:, reactors: SpecShop::REACTORS).call(context:)

  it "shows a machine's statechart and commands, what it dispatches by state, and who takes its events" do
    html = render(SpecShop::Shipment.group_id)
    expect(html).to include('id="reactor-panel"', 'kind-badge--machine', 'class="statechart"', 'Commands (2)',
                            'AddParcel', '→ shipping', 'href="/reactors/spec_shop.shipment"',
                            'Dispatches, by state (1 state)', '<code class="reactor-panel__group-name">shipping</code>',
                            '<dt>on AddParcel</dt>', 'starts SpecShop::Parcel',
                            'Its events are taken by 1 reactor', 'SpecShop::Parcel</span><span class="muted"> started, 1 event')
    expect(html).to include('class="reactor-panel is-open"')
  end

  it "groups a machine's entry, timer and exit dispatches under each state" do
    alarm_topology = Sourced::Topology.build([SpecAlarm])
    alarm = Sourced::UI::Boundaries.build(alarm_topology, [SpecAlarm])
    html = described_class.new(boundaries: alarm, group_id: SpecAlarm.group_id, topology: alarm_topology, reactors: [SpecAlarm])
                          .call(context:)
    armed = html[%r{<code class="reactor-panel__group-name">armed</code>.*?</dl>}m]
    expect(armed).to include('<dt>on entry</dt>', '<dt>after computed</dt>', '<dt>on exit</dt>', 'Notify', 'SendSOS')
  end

  it "shows another reactor's event model, the events it takes and where from" do
    html = render(SpecShop::Checkout.group_id)
    expect(html).to include('class="flow-diagram flow-diagram--down"', 'Events it takes (2)', 'from SpecShop::Orders',
                            'Dispatches, by what it reacts to (2 reactions)', 'on SpecShop::OrderPlaced',
                            '<dt>to SpecShop::Payments</dt>', 'SpecShop::ChargePayment')
    expect(render(SpecShop::Orders.group_id)).to include('SpecShop::PlaceOrder', '→ SpecShop::OrderPlaced')
    # Its flows top to bottom, a message's box opening its schema.
    expect(html).not_to include('matrix(0 1 1 0 0 0)')
    expect(html).to include(%(data-message-type="#{SpecShop::ChargePayment.type}"), "showMessageSchema(el, 'side')")
  end

  it "has no panel for a namespace: its box expands it" do
    expect(described_class.new(boundaries:, group_id: 'spec_shop.*', topology:, reactors: SpecShop::REACTORS)).not_to be_found
  end

  it 'starts empty and hidden' do
    html = described_class.empty.call(context:)
    expect(html).to include('id="reactor-panel"', 'class="reactor-panel"', %(data-class:is-open="$selected != ''"))
    expect(html).not_to include('<h2>')
  end
end

RSpec.describe Sourced::UI::Dashboard::Components::MessageName do
  let(:context) { Struct.new(:request) { def url(path) = "/sourced#{path}" }.new(Struct.new(:env, :path).new({}, '/')) }

  it "renders a button that opens the layout's dialog beside it, and fetches the schema into it" do
    html = described_class.new(type: SpecShop::ChargePayment.type, kind: :command).call(context:)
    expect(html).to include('<button type="button" class="message-name bm-message bm-message--command"',
                            'data-indicator:message-schema-loading',
                            %(data-on:click="showMessageSchema(el); @get(&quot;/sourced/messages/schema?type=spec_shop.charge_payment&quot;)"),
                            '>SpecShop::ChargePayment</button>')
  end

  it 'declares the script that places the dialog, from the file beside it' do
    script = described_class.assets.find { it.name == 'messages/message_schema.js' }
    expect(File).to exist(script.path)
    expect(File.read(script.path)).to include('window.showMessageSchema')
  end

  it "is opened in the dashboard layout's popover" do
    html = Sourced::UI::Dashboard::Components::MessageSchema::Dialog.new.call(context:)
    expect(html).to include('id="message-schema"', 'popover="auto"', 'data-class:is-loading="$messageSchemaLoading"',
                            'id="message-schema-body"')
  end
end

RSpec.describe Sourced::UI::Dashboard::Components::MessageSchema do
  let(:context) { Struct.new(:request) { def url(path) = path }.new(Struct.new(:env, :path).new({}, '/')) }

  it "describes a message's payload attributes" do
    html = described_class.new(SpecShop::ChargePayment).call(context:)
    expect(html).to include('kind-badge--command', 'SpecShop::ChargePayment', 'spec_shop.charge_payment',
                            '<code class="message-schema__attr">order_id</code>', '<code class="message-schema__type">string</code>',
                            'required')
  end

  it "marks the attributes it declares as references, which the store indexes" do
    klass = Sourced::Event.define('spec_schema.noted') do
      reference :note_id, String
      attribute :text, String
    end
    html = described_class.new(klass).call(context:)
    cells = Nokogiri::HTML.fragment(html).css('.message-schema__fields tbody tr td:first-child')
    marked = cells.to_h { [it.at_css('.message-schema__attr').text, !it.at_css('.message-schema__reference').nil?] }
    expect(marked).to eq('note_id' => true, 'text' => false)
  end

  it "lists nested objects' and arrays' attributes after them, and descriptions" do
    payload = Class.new do
      def self.to_json_schema
        {
          'type' => 'object', 'required' => %w[address],
          'properties' => {
            'address' => { 'type' => 'object', 'required' => %w[city],
                           'properties' => { 'city' => { 'type' => 'string', 'description' => 'Where it ships' } } },
            'lines' => { 'type' => 'array', 'items' => { 'type' => 'object', 'properties' => { 'sku' => { 'type' => 'string' } } } },
            'vendor' => { 'anyOf' => [{ 'type' => 'string' }, { 'type' => 'null' }] },
            'cents' => { 'type' => %w[integer null] }
          }
        }
      end
    end
    klass = Class.new(Sourced::Event) do
      def self.name = 'Shop::Shipped'
      def self.type = 'shop.shipped'
    end
    klass.const_set(:Payload, payload)

    html = described_class.new(klass).call(context:)
    rows = html.scan(%r{<code class="message-schema__attr">([^<]+)</code>}).flatten
    expect(rows).to eq(%w[address address.city lines lines[].sku vendor cents])
    # Nullable: its type, not null.
    expect(html).to include('<code class="message-schema__type">string</code><span class="message-schema__nullable">nullable</span>',
                            '<code class="message-schema__type">integer</code><span class="message-schema__nullable">nullable</span>')
    expect(html).to include('kind-badge--event', 'Where it ships', 'optional')
  end
end
