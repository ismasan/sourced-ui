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

  it 'keeps a node linked to nothing near its group, however long the rest runs' do
    chain = (1..8).map { "c#{it}" }
    layout = described_class.new((chain + ['lone']).map { node(it) }, chain.each_cons(2).to_a, groups: { g: %w[c1 c2 lone] })
    d = ->(a, b) { pa = middle(layout, a); pb = middle(layout, b); Math.hypot(pa[0] - pb[0], pa[1] - pb[1]) }
    expect(%w[c1 c2].map { d.('lone', it) }.min).to be < described_class::UNIT * 1.75
  end

  it 'lays out nothing, or one node' do
    expect(described_class.new([], []).boxes).to eq({})
    expect(described_class.new([node('a')], []).boxes.fetch('a')).to have_attributes(x: 0, y: 0)
  end
end
