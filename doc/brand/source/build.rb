# Usage: /usr/bin/ruby build.rb <crystal|minecart|tap> <output-dir>
# Writes hero, badges and social-preview art in light and dark. Classic Ruby (2.6).
require_relative 'kit'

PROJECTS = {
  'crystal' => {
    kicker: 'COMPILER  /  INCREMENTAL  /  WASM32', wordmark: 'crystal-alpha',
    headline: ['Crystal that rebuilds', 'only what changed.'],
    sub: ['Faster rebuilds, WebAssembly output, and no C library', 'under regex, TLS or zlib.'],
    cta: 'brew install crimson-knight/agent-crystal/agent-crystal',
    alt: 'crystal-alpha: Crystal that rebuilds only what changed. A faceted gem assembles beside three labels: incremental builds, wasm32, pure-Crystal TLS.',
    chips: ['incremental builds', 'wasm32', 'pure-Crystal TLS'],
    badges: ['Crystal 1.22.x programs run unchanged', 'LLVM 21', 'wasm32 target', 'macOS and Linux bottles', 'Apache-2.0']
  },
  'minecart' => {
    kicker: 'DEPENDENCY MANAGER  /  CHECKSUM-LOCKED', wordmark: 'minecart',
    headline: ['Shards, with every', 'dependency checked.'],
    sub: ['A drop-in for shards. Locks with sha256-v2,', 'writes SBOMs, audits against OSV.'],
    cta: 'brew install amberframework/amber_cli/minecart',
    alt: 'Minecart: shards, with every dependency checked. A mine cart rolls in on rails carrying gems, and a sha256-v2 checksum tag appears on it.',
    chips: ['sha256-v2'],
    badges: ['Drop-in for shards', 'sha256-v2 lock checksums', 'SPDX and CycloneDX SBOMs', 'macOS and Linux bottles', 'Apache-2.0']
  },
  'tap' => {
    kicker: 'HOMEBREW TAP  /  PREBUILT BOTTLES', wordmark: 'agent-crystal',
    headline: ['Install crystal-alpha', 'in seconds.'],
    sub: ['One formula, three command names, bottles for', 'macOS arm64 and Linux arm64 and x86_64.'],
    cta: 'brew install crimson-knight/agent-crystal/agent-crystal',
    alt: 'The Agent Crystal tap: install crystal-alpha in seconds. A bottle holding a gem, and three command names appear beside it: crystal-alpha, agent-crystal, acrystal.',
    chips: ['crystal-alpha', 'agent-crystal', 'acrystal'],
    badges: ['macOS arm64', 'Linux arm64', 'Linux x86_64', 'bottles pinned by SHA-256', 'Apache-2.0']
  }
}.freeze

def css(p)
  <<~CSS
    .rise{animation:rise .7s ease-out both}
    .pop{animation:pop .5s ease-out both;transform-box:fill-box;transform-origin:center}
    .spark{animation:spark 1.6s ease-in-out .9s both;transform-box:fill-box}
    .roll{animation:roll 2.2s cubic-bezier(.2,.7,.2,1) both}
    .spin{animation:spin 2.2s cubic-bezier(.2,.7,.2,1) both;transform-box:fill-box;transform-origin:center}
    @keyframes rise{from{opacity:0;transform:translateY(14px)}to{opacity:1;transform:none}}
    @keyframes pop{from{opacity:0;transform:scale(.6)}to{opacity:1;transform:none}}
    @keyframes spark{0%{opacity:0;transform:scale(0)}50%{opacity:1;transform:scale(1.2)}100%{opacity:.85;transform:scale(1)}}
    @keyframes roll{from{transform:translateX(-430px)}to{transform:none}}
    @keyframes spin{from{transform:rotate(-720deg)}to{transform:none}}
  CSS
end

def ground(p, w, h)
  %(<defs><linearGradient id="g" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#{p[:ground]}"/><stop offset="1" stop-color="#{p[:ground2]}"/></linearGradient></defs>) +
    %(<rect width="#{w}" height="#{h}" fill="url(#g)"/>)
end

# Faint facet lines behind the picture, in the theme's edge color.
def facets_back(p, w, h, x0)
  lines = [[x0, h, x0 + 220, 0], [x0 + 120, h, x0 + 420, 60], [x0 + 330, h, x0 + 560, 0], [x0 + 60, 0, x0 + 300, h]]
  lines.map { |a, b, c, d| %(<line x1="#{a}" y1="#{b}" x2="#{c}" y2="#{d}" stroke="#{p[:edge]}" stroke-width="1" opacity=".55"/>) }.join
end

def left_column(cfg, p, scale = 1.0, top = 0)
  s = scale
  out = []
  out << Kit.text(:mono, 14 * s, 0.14, cfg[:kicker], x: 72 * s, y: top + 100 * s, fill: p[:accent], extra: ' class="rise"')
  out << Kit.text(:mark, 46 * s, 0.02, cfg[:wordmark], x: 72 * s, y: top + 168 * s, fill: p[:text], extra: ' class="rise" style="animation-delay:.1s"')
  cfg[:headline].each_with_index do |line, i|
    out << Kit.text(:head, 32 * s, 0, line, x: 72 * s, y: top + (232 + i * 40) * s, fill: p[:text], extra: %( class="rise" style="animation-delay:#{0.2 + i * 0.08}s"))
  end
  cfg[:sub].each_with_index do |line, i|
    out << Kit.text(:body, 18 * s, 0, line, x: 72 * s, y: top + (322 + i * 26) * s, fill: p[:muted], extra: ' class="rise" style="animation-delay:.45s"')
  end
  chip, = Kit.chip(cfg[:cta], x: 72 * s, y: top + 366 * s, p: p, size: 14 * s, h: 38 * s, pad: 18 * s, fill: p[:panel], stroke: p[:accent], color: p[:text], klass: 'rise')
  out << chip
  out.join
end

def gem_scene(cfg, p, ox, oy, scale = 1.0)
  body = %(<g transform="translate(#{ox} #{oy}) scale(#{scale})">#{Kit.gem(p)}#{Kit.sparkle(-70, -52, 18, p[:gem][0])}#{Kit.sparkle(78, 34, 11, p[:gem][0])}</g>)
  # each facet pops in turn
  6.times { |i| body.sub!(%(class="f#{i}"), %(class="pop" style="animation-delay:#{(0.15 * i).round(2)}s")) }
  body
end

def hero_crystal(cfg, p)
  x = 960
  scene = gem_scene(cfg, p, x, 200)
  cx = x - 260
  cs = []
  cfg[:chips].each_with_index do |label, i|
    w = Kit.width(:mono, 13, 0.02, label) + 28
    cs << [label, w]
  end
  total = cs.map { |_, w| w }.sum + (cs.size - 1) * 12
  cur = x - total / 2.0
  chips = cs.each_with_index.map do |(label, w), i|
    c, = Kit.chip(label, x: cur.round(1), y: 346, p: p, klass: 'rise')
    c = c.sub('class="rise"', %(class="rise" style="animation-delay:#{(1.0 + 0.15 * i).round(2)}s"))
    cur += w + 12
    c
  end.join
  scene + chips
end

def hero_minecart(cfg, p)
  rails = %(<line x1="640" y1="318" x2="1280" y2="318" stroke="#{p[:muted]}" stroke-width="5"/>) +
    (0..11).map { |i| %(<rect x="#{660 + i * 52}" y="324" width="30" height="8" rx="2" fill="#{p[:edge]}"/>) }.join
  gems = [[-70, -92, 0.34], [-18, -108, 0.4], [40, -88, 0.32], [-34, -66, 0.3], [22, -68, 0.3]].each_with_index.map do |(gx, gy, sc), i|
    %(<g transform="translate(#{gx} #{gy}) scale(#{sc})">#{Kit.gem(p, klass_prefix: "x#{i}_")}</g>)
  end.join
  cart = <<~CART
    <g transform="translate(960 0)"><g class="roll">
      <g transform="translate(0 0)">
        #{gems}
        <path d="M-132 -66 L132 -66 L112 34 L-112 34 Z" fill="#{p[:panel]}" stroke="#{p[:accent]}" stroke-width="4" stroke-linejoin="round"/>
        <rect x="-140" y="-76" width="280" height="14" rx="5" fill="#{p[:accent]}"/>
        <path d="M-96 -48 L96 -48 M-92 -16 L92 -16" stroke="#{p[:edge]}" stroke-width="3" opacity=".9"/>
        <g class="spin"><circle cx="-72" cy="56" r="26" fill="#{p[:ground]}" stroke="#{p[:accent]}" stroke-width="5"/><circle cx="-72" cy="56" r="7" fill="#{p[:accent]}"/><path d="M-72 34 V78 M-94 56 H-50" stroke="#{p[:accent]}" stroke-width="3"/></g>
        <g class="spin"><circle cx="72" cy="56" r="26" fill="#{p[:ground]}" stroke="#{p[:accent]}" stroke-width="5"/><circle cx="72" cy="56" r="7" fill="#{p[:accent]}"/><path d="M72 34 V78 M50 56 H94" stroke="#{p[:accent]}" stroke-width="3"/></g>
      </g>
    </g></g>
  CART
  tw = Kit.width(:mono, 14, 0.02, cfg[:chips][0]) + 32
  tag, = Kit.chip(cfg[:chips][0], x: (960 - tw / 2).round(1), y: 356, p: p, size: 14, h: 34, pad: 16, fill: p[:panel], stroke: p[:accent], color: p[:text], klass: 'pop')
  tag = tag.sub('class="pop"', 'class="pop" style="animation-delay:2.1s"')
  %(<g transform="translate(0 214)">#{cart}</g>) + rails.sub('y1="318"', 'y1="318"') + tag
end

def hero_tap(cfg, p)
  bx = 900
  bottle = <<~BOTTLE
    <g class="rise">
      <path d="M#{bx - 28} 86 h56 v-24 h-56 z" fill="#{p[:accent]}"/>
      <path d="M#{bx - 22} 86 h44 v34 q0 14 14 30 q34 36 34 70 v70 q0 22 -22 22 h-96 q-22 0 -22 -22 v-70 q0 -34 34 -70 q14 -16 14 -30 z" fill="#{p[:panel]}" stroke="#{p[:accent]}" stroke-width="4" stroke-linejoin="round"/>
      <rect x="#{bx - 62}" y="248" width="124" height="58" rx="8" fill="#{p[:ground]}" stroke="#{p[:edge]}" stroke-width="2"/>
    </g>
    <g transform="translate(#{bx} 196) scale(.52)">#{gem_scene(cfg, p, 0, 0).sub(/\A<g[^>]*>/, '').sub(/<\/g>\z/, '')}</g>
  BOTTLE
  label = Kit.text(:mono, 12, 0.1, 'BOTTLED', x: bx, y: 282, fill: p[:accent], anchor: :middle, extra: ' class="rise" style="animation-delay:.5s"')
  cur_y = 130
  chips = cfg[:chips].each_with_index.map do |label_text, i|
    c, = Kit.chip(label_text, x: 1040, y: cur_y + i * 54, p: p, size: 14, h: 36, pad: 16, fill: p[:panel], stroke: p[:accent], klass: 'rise')
    c.sub('class="rise"', %(class="rise" style="animation-delay:#{(0.9 + 0.35 * i).round(2)}s"))
  end.join
  link = %(<path d="M#{bx + 120} 200 C#{bx + 150} 200 #{bx + 150} 148 1030 148 M#{bx + 120} 210 C#{bx + 150} 210 #{bx + 150} 202 1030 202 M#{bx + 120} 220 C#{bx + 150} 220 #{bx + 150} 256 1030 256" fill="none" stroke="#{p[:edge]}" stroke-width="2" stroke-dasharray="4 5"/>)
  bottle + label + chips
end

def hero(name, cfg, p)
  body = ground(p, 1280, 440) + facets_back(p, 1280, 440, 700) + left_column(cfg, p)
  body += case name
          when 'crystal' then hero_crystal(cfg, p)
          when 'minecart' then hero_minecart(cfg, p)
          else hero_tap(cfg, p)
          end
  Kit.open(1280, 440, cfg[:wordmark], cfg[:alt], css(p)) + body + '</svg>'
end

def social(name, cfg, p)
  # 1280x640: the hero's picture, centered, with the wordmark above it.
  body = ground(p, 1280, 640) + facets_back(p, 1280, 640, 400)
  body += Kit.text(:mark, 78, 0.02, cfg[:wordmark], x: 640, y: 150, fill: p[:text], anchor: :middle)
  body += Kit.text(:head, 36, 0, cfg[:headline].join(' '), x: 640, y: 214, fill: p[:muted], anchor: :middle)
  inner = case name
          when 'crystal' then hero_crystal(cfg, p)
          when 'minecart' then hero_minecart(cfg, p)
          else hero_tap(cfg, p)
          end
  # Re-place the picture's group: it is drawn for x 640..1280, y 0..440; shift to the middle below the title.
  body += %(<g transform="translate(-320 150)">#{inner}</g>)
  Kit.open(1280, 640, "#{cfg[:wordmark]} social preview", cfg[:alt], '') + body + '</svg>'
end

def badges(cfg, p)
  x = 0
  parts = []
  cfg[:badges].each do |label|
    c, w = Kit.chip(label, x: x + 1, y: 1, p: p, size: 12.5, h: 32, pad: 14)
    parts << c
    x += w + 10
  end
  Kit.open((x + 2).ceil, 36, 'Facts', cfg[:badges].join('. ')) + parts.join + '</svg>'
end

name, out = ARGV
cfg = PROJECTS.fetch(name)
Dir.mkdir(out) unless File.directory?(out)
Kit::THEMES.each do |theme, p|
  File.write(File.join(out, "hero-#{theme}.svg"), hero(name, cfg, p))
  File.write(File.join(out, "badges-#{theme}.svg"), badges(cfg, p))
end
File.write(File.join(out, 'social.svg'), social(name, cfg, Kit::DARK))
puts "wrote #{name} art to #{out}"
