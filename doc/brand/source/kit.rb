# Drawing helpers for the README art of crimson-knight/crystal, crimson-knight/shards
# (Minecart) and crimson-knight/homebrew-agent-crystal, in the AgentC brand: Michroma for
# wordmarks, Fira Sans for headlines and body, Fira Mono for labels, every word drawn as
# vector outlines (GitHub's image proxy blocks fonts inside SVGs).
#
# Fonts (not committed; put them in ../fonts beside this folder, check each sha256):
#   Michroma-Regular.ttf    b62301163788bc5b7f8fcac0b74b184e34e1827e577b499ecb724da065098f87
#   FiraSans-Regular.ttf    c29556a2719bf613ef3d5e070e40d903a8965d9c081beca1375dc1e6e0f93c23
#   FiraSans-SemiBold.ttf   db0321f83eb3e9f527b8af384a1b3fefdc1039cf2b06fd39b3f61492bda9561c
#   FiraMono-Medium.ttf     a5bc1a2db2f65946049de615ecc08603d788eb0c02b520f4ed95f05a5cc58532
# Build: swiftc -O textpath.swift -o textpath && /usr/bin/ruby build.rb <repo-name> <output-dir>
module Kit
  FONTS = File.join(__dir__, '..', 'fonts')
  TEXTPATH = File.join(__dir__, 'textpath')
  FACES = {
    mark: 'Michroma-Regular', head: 'FiraSans-SemiBold', body: 'FiraSans-Regular', mono: 'FiraMono-Medium'
  }.freeze

  DARK = { ground: '#23293A', ground2: '#1A1F2D', panel: '#2B3245', accent: '#DAB56E', text: '#ECE7DD',
           muted: '#A79B86', edge: '#4A5470', ink: '#23293A',
           gem: %w[#F0D49A #DAB56E #C79C4A #9C7632 #7A5A22] }.freeze
  LIGHT = { ground: '#F1ECE3', ground2: '#E6DECF', panel: '#FBF8F2', accent: '#8A6A1F', text: '#23293A',
            muted: '#6F6553', edge: '#CFC3AC', ink: '#FBF8F2',
            gem: %w[#E8CD8C #C9A04C #A98131 #8A6A1F #6B5016] }.freeze
  THEMES = { 'dark' => DARK, 'light' => LIGHT }.freeze

  module_function

  def shape(face, size, tracking, words)
    out = IO.popen([TEXTPATH, File.join(FONTS, "#{FACES.fetch(face)}.ttf"), size.to_s, tracking.to_s, words], &:read)
    width, path = out.strip.split("\t", 2)
    [width.to_f, path.to_s]
  end

  def width(face, size, tracking, words)
    shape(face, size, tracking, words).first
  end

  def text(face, size, tracking, words, x:, y:, fill:, anchor: :start, extra: '')
    w, path = shape(face, size, tracking, words)
    x -= w / 2 if anchor == :middle
    x -= w if anchor == :end
    glyphs = %(<path transform="translate(#{x.round(2)} #{y})" fill="#{fill}" d="#{path}"/>)
    extra.empty? ? glyphs : %(<g#{extra}>#{glyphs}</g>)
  end

  def open(w, h, title, desc, css = '')
    %(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 #{w} #{h}" width="#{w}" height="#{h}" role="img" aria-labelledby="t d">) +
      %(<title id="t">#{title}</title><desc id="d">#{desc}</desc><style>#{css}@media (prefers-reduced-motion: reduce){*{animation:none!important}}</style>)
  end

  # A chip: rounded plate with mono text. Returns [svg, width].
  def chip(label, x:, y:, p:, size: 13, pad: 14, h: 30, fill: nil, stroke: nil, color: nil, klass: nil)
    w = width(:mono, size, 0.02, label) + pad * 2
    g = %(<g#{klass ? %( class="#{klass}") : ''}><rect x="#{x}" y="#{y}" width="#{w.round(1)}" height="#{h}" rx="#{h / 2}" fill="#{fill || p[:panel]}" stroke="#{stroke || p[:edge]}" stroke-width="1.5"/>)
    g += text(:mono, size, 0.02, label, x: x + pad, y: y + h / 2 + size * 0.36, fill: color || p[:text])
    [g + '</g>', w]
  end

  # The gem: a faceted stone centered at (0,0), about 236 wide and 184 tall. Each facet carries its class.
  def gem(p, klass_prefix: 'f')
    g = p[:gem]
    tl = [-62, -72]; tr = [62, -72]; l = [-118, -18]; r = [118, -18]; g1 = [-45, -18]; g2 = [45, -18]; b = [0, 112]
    facets = [
      [[tl, tr, g2, g1], g[0]], [[tl, g1, l], g[1]], [[tr, r, g2], g[2]],
      [[l, g1, b], g[3]], [[g1, g2, b], g[2]], [[g2, r, b], g[4]]
    ]
    facets.each_with_index.map do |(pts, color), i|
      %(<polygon class="#{klass_prefix}#{i}" points="#{pts.map { |a| a.join(',') }.join(' ')}" fill="#{color}" stroke="#{p[:ink]}" stroke-width="2.5" stroke-linejoin="round"/>)
    end.join
  end

  def sparkle(x, y, size, fill, klass = 'spark')
    s = size
    %(<path class="#{klass}" style="transform-origin:#{x}px #{y}px" fill="#{fill}" d="M#{x} #{y - s} Q#{x + s * 0.12} #{y - s * 0.12} #{x + s} #{y} Q#{x + s * 0.12} #{y + s * 0.12} #{x} #{y + s} Q#{x - s * 0.12} #{y + s * 0.12} #{x - s} #{y} Q#{x - s * 0.12} #{y - s * 0.12} #{x} #{y - s}Z"/>)
  end
end
