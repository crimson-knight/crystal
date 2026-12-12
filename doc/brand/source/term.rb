# Usage: /usr/bin/ruby term.rb <captures-file> <output-dir> <basename> <title>
# Turns a real terminal capture into a light and dark SVG. Capture format: one line per row;
# a row starting with "$ " is a command, anything else is output. Words become outlines.
require_relative 'kit'
cap, out, base, title = ARGV
lines = File.read(cap).split("\n")
size = 14
lh = 22
w = [1000, (lines.map(&:length).max * 8.5 + 56).ceil].max
Kit::THEMES.each do |theme, p|
  term = theme == 'dark' ? { bar: '#171B27', body: '#1B2030', text: '#ECE7DD', dim: '#A79B86', cmd: '#ECE7DD', prompt: '#DAB56E', warn: '#E0A066' } :
                           { bar: '#E4DAC8', body: '#FBF8F2', text: '#23293A', dim: '#6F6553', cmd: '#23293A', prompt: '#8A6A1F', warn: '#9A4F1B' }
  h = 48 + lines.size * lh + 20
  s = Kit.open(w, h, title, "A terminal session: #{lines.select { |l| l.start_with?('$ ') }.map { |l| l[2..-1] }.join('; ')}")
  s += %(<rect width="#{w}" height="#{h}" rx="12" fill="#{term[:body]}" stroke="#{p[:edge]}" stroke-width="1.5"/>)
  s += %(<path d="M0 12 a12 12 0 0 1 12 -12 h#{w - 24} a12 12 0 0 1 12 12 v24 h-#{w} z" fill="#{term[:bar]}"/>)
  [[22, '#FF5F57'], [44, '#FEBC2E'], [66, '#28C840']].each { |x, c| s += %(<circle cx="#{x}" cy="18" r="6" fill="#{c}"/>) }
  s += Kit.text(:mono, 12, 0.04, title, x: w / 2, y: 22, fill: term[:dim], anchor: :middle)
  lines.each_with_index do |line, i|
    y = 48 + (i + 1) * lh - 6
    if line.start_with?('$ ')
      s += Kit.text(:mono, size, 0, '$', x: 24, y: y, fill: term[:prompt])
      s += Kit.text(:mono, size, 0, line[2..-1], x: 46, y: y, fill: term[:cmd])
    elsif line.empty?
      next
    else
      color = line.start_with?('W:') ? term[:warn] : (line.start_with?('I:') ? term[:dim] : term[:text])
      s += Kit.text(:mono, size, 0, line, x: 24, y: y, fill: color)
    end
  end
  File.write(File.join(out, "#{base}-#{theme}.svg"), s + '</svg>')
end
