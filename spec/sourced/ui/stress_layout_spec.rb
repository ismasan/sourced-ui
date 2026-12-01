# frozen_string_literal: true

require 'spec_helper'
require 'sourced/ui/stress_layout'

RSpec.describe Sourced::UI::StressLayout do
  def node(id) = described_class::Node.new(id:, w: 180, h: 50)
  def middle(layout, id) = layout.boxes.fetch(id).then { [it.x + 90, it.y + 25] }

  # A hub linked to six spokes, and two of them to a further node each.
  let(:ids) { %w[hub s1 s2 s3 s4 s5 s6 far1 far2] }
  let(:edges) { %w[s1 s2 s3 s4 s5 s6].map { ['hub', it] } + [%w[s1 far1], %w[s4 far2]] }

  it 'puts a hub among the nodes it links: nearer their middle than any of them' do
    layout = described_class.new(ids.map { node(it) }, edges)
    spokes = %w[s1 s2 s3 s4 s5 s6].map { middle(layout, it) }
    mid = [spokes.sum(&:first) / 6, spokes.sum(&:last) / 6]
    from_mid = ->((x, y)) { Math.hypot(x - mid[0], y - mid[1]) }
    expect(from_mid.(middle(layout, 'hub'))).to be < spokes.map(&from_mid).min
  end

  it 'lays the same graph out the same way, every time' do
    a = described_class.new(ids.map { node(it) }, edges)
    b = described_class.new(ids.map { node(it) }, edges)
    expect(a.boxes).to eq(b.boxes)
  end

  it 'leaves no two boxes overlapping, and starts at the top left' do
    layout = described_class.new(ids.map { node(it) }, edges)
    rects = layout.boxes.values.map { [it.x, it.y, it.x + 180, it.y + 50] }
    expect(rects.combination(2).all? { |(ax1, ay1, ax2, ay2), (bx1, by1, bx2, by2)| ax2 <= bx1 || bx2 <= ax1 || ay2 <= by1 || by2 <= ay1 }).to be(true)
    expect(rects.map(&:first).min).to eq(0)
  end

  it 'clumps a group together: its nodes nearer each other than to the rest' do
    layout = described_class.new(ids.map { node(it) }, edges, groups: { g: %w[s1 far1] })
    d = ->(a, b) { pa = middle(layout, a); pb = middle(layout, b); Math.hypot(pa[0] - pb[0], pa[1] - pb[1]) }
    expect(d.('s1', 'far1')).to be < d.('s1', 'hub')
    expect(layout.hulls.keys).to eq([:g])
  end

  it 'hangs a stub just off its owner, on its far side from the rest' do
    layout = described_class.new(ids.map { node(it) } + [node('stub')], edges, stubs: { 'stub' => 'far1' })
    d = ->(a, b) { pa = middle(layout, a); pb = middle(layout, b); Math.hypot(pa[0] - pb[0], pa[1] - pb[1]) }
    expect(d.('stub', 'far1')).to be < (ids - ['far1']).map { d.('stub', it) }.min
    # Further from the hub than its owner is.
    expect(d.('stub', 'hub')).to be > d.('far1', 'hub')
  end

  it "keeps a stub off its owner's lines, as if what they link to were reached through it" do
    stubs = { 'sa' => 'a', 'sb' => 'b', 'sc' => 'c' }
    edges = [%w[a b], %w[b c]]
    layout = described_class.new(%w[a b c].map { node(it) } + stubs.keys.map { described_class::Node.new(id: it, w: 92, h: 30) }, edges, stubs:)
    at = ->(id) { b = layout.boxes.fetch(id); stubs.key?(id) ? [b.x + 46, b.y + 15] : [b.x + 90, b.y + 25] }
    off = lambda do |(px, py), (ax, ay), (bx, by)|
      dx = bx - ax
      dy = by - ay
      t = (((px - ax) * dx + (py - ay) * dy) / (dx * dx + dy * dy)).clamp(0, 1)
      Math.hypot(px - ax - t * dx, py - ay - t * dy)
    end
    nearest = stubs.keys.flat_map { |s| edges.map { |a, b| off.(at.(s), at.(a), at.(b)) } }.min
    expect(nearest).to be > 60
  end

  it 'keeps a node linked to nothing near its group, however long the rest runs' do
    chain = (1..8).map { "c#{it}" }
    layout = described_class.new((chain + ['lone']).map { node(it) }, chain.each_cons(2).to_a, groups: { g: %w[c1 c2 lone] })
    d = ->(a, b) { pa = middle(layout, a); pb = middle(layout, b); Math.hypot(pa[0] - pb[0], pa[1] - pb[1]) }
    expect(%w[c1 c2].map { d.('lone', it) }.min).to be < described_class::UNIT * 1.75
  end

  context 'with groups linked mostly through one hub' do
    # Shaped like an expenses app: a hub (exp) with its group around it, a
    # group (fa) whose nodes each link only to the hub, one of them (set)
    # to nothing, a third group (doc) linked once, and a node (wq) in no
    # group, linked to nothing.
    let(:groups) { { ex: %w[exp cat conv list ledger clist], fa: %w[imp up ul set], doc: %w[doc scan dlist] } }
    let(:edges) do
      %w[cat conv list ledger clist].map { ['exp', it] } +
        [%w[imp exp], %w[up exp], %w[exp up], %w[exp ul], %w[doc exp], %w[scan doc], %w[doc dlist]]
    end
    let(:layout) { described_class.new((groups.values.flatten + ['wq']).map { node(it) }, edges, groups:) }

    it 'runs no line through a box not at its ends' do
      through = edges.flat_map do |a, b|
        pa = middle(layout, a)
        pb = middle(layout, b)
        layout.boxes.reject { |id, _| [a, b].include?(id) }.filter_map do |id, box|
          id if (0..60).any? { |t| x = pa[0] + (pb[0] - pa[0]) * t / 60.0; y = pa[1] + (pb[1] - pa[1]) * t / 60.0; x.between?(box.x - 8, box.x + 188) && y.between?(box.y - 8, box.y + 58) }
        end
      end
      expect(through).to be_empty
    end

    it "faces a group's linked nodes to what they're linked to, the rest away" do
      d = ->(a, b) { pa = middle(layout, a); pb = middle(layout, b); Math.hypot(pa[0] - pb[0], pa[1] - pb[1]) }
      expect(d.('set', 'exp')).to be > %w[imp up ul].map { d.(it, 'exp') }.max
      expect(%w[scan dlist].map { d.(it, 'exp') }.min).to be > d.('doc', 'exp')
    end

    it 'fills a group linked only through the hub, and keeps what links to nothing near' do
      area = ->(poly) { poly.each_with_index.sum { |(x1, y1), i| x2, y2 = poly[(i + 1) % poly.size]; x1 * y2 - x2 * y1 }.abs / 2 }
      # fa's boxes cover more than a quarter of its hull, not spread round the hub.
      expect(4 * 180 * 50 / area.(layout.hulls.fetch(:fa))).to be > 0.25
      d = ->(a, b) { pa = middle(layout, a); pb = middle(layout, b); Math.hypot(pa[0] - pb[0], pa[1] - pb[1]) }
      expect((layout.boxes.keys - ['wq']).map { d.('wq', it) }.min).to be < described_class::UNIT
    end

    it "keeps each group's nodes together, apart from the others'" do
      boxes = layout.boxes
      hulls = layout.hulls
      expect(hulls.keys).to contain_exactly(:ex, :fa, :doc)
      outside = ->(poly, (x, y)) { poly.each_cons(2).to_a.push([poly.last, poly.first]).any? { |(x1, y1), (x2, y2)| (x2 - x1) * (y - y1) - (y2 - y1) * (x - x1) < 0 } }
      groups.each do |g, members|
        (boxes.keys - members).each { expect(outside.(hulls.fetch(g), middle(layout, it))).to be(true), "#{it} inside #{g}" }
      end
    end
  end

  it 'lays out nothing, or one node' do
    expect(described_class.new([], []).boxes).to eq({})
    expect(described_class.new([node('a')], []).boxes.fetch('a')).to have_attributes(x: 0, y: 0)
  end
end
