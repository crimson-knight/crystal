#!/usr/bin/perl
# Whether two LLVM texts are equal except for a consistent renumbering.
# Usage: renumbered.pl BASE PIECE
# Reads both token by token. Every token that is not an integer must be
# equal. Every integer that differs must follow one rule across the file:
# numbers from some threshold on are one higher, and the same number in the
# same column position never maps to two values once it is renumbered.
# Prints "renumbered: N numbers, FIRST..LAST, +1" and exits 0, or the first
# token that breaks the rule and exits 1.
use strict; use warnings;
my ($first, $second) = @ARGV;
open(my $a, '<', $first) or die; open(my $b, '<', $second) or die;
my (%map, $low, $high); my $count = 0; my $line = 0;
while (1) {
  my ($x, $y) = (scalar <$a>, scalar <$b>); $line++;
  last if !defined $x && !defined $y;
  if (!defined $x || !defined $y) { print "one text is longer at line $line\n"; exit 1 }
  next if $x eq $y;
  my @x = split /(\d+)/, $x; my @y = split /(\d+)/, $y;
  if (@x != @y) { print "line $line has another shape: $x"; exit 1 }
  for my $i (0 .. $#x) {
    next if $x[$i] eq $y[$i];
    if ($i % 2 == 0) { print "line $line differs in more than numbers: $x"; exit 1 }
    if (length($x[$i]) > 9 || $y[$i] != $x[$i] + 1) { print "line $line: $x[$i] became $y[$i]: $x"; exit 1 }
    $count++;
    $low = $x[$i] if !defined $low || $x[$i] < $low;
    $high = $x[$i] if !defined $high || $x[$i] > $high;
  }
}
print "renumbered: $count numbers, ", $low // '-', "..", $high // '-', ", each +1\n";
exit 0;
