# Names the cause when two compilers' messages differ only by where the
# compiler lives in memory or on disk. Usage: addresses.pl BASE PIECE
use strict;
my ($base, $piece) = map { local (@ARGV, $/) = $_; <> } @ARGV;
my @steps = (
  ["source folder in a crash trace", sub { $_[0] =~ s{^(  from )\S*?/(?=src/)}{$1}mg }],
  ["memory address in a macro's name", sub { $_[0] =~ s{'macro_\d+'}{'macro_N'}g }],
  ["memory addresses in a crash trace", sub { $_[0] =~ s{^\[0x[0-9a-f]+\]}{[ADDRESS]}mg; $_[0] =~ s{\?\? \+\d+ in }{?? +N in }g; $_[0] =~ s{^(\[ADDRESS\] .* )\+\d+ in COMPILER}{$1+N in COMPILER}mg }],
);
my @causes;
for my $step (@steps) {
  my ($name, $rule) = @$step; my ($b, $p) = ($base, $piece);
  $rule->($b); $rule->($p);
  push @causes, $name if ($base eq $piece) != ($b eq $p) || $b ne $base && differs_less($base, $piece, $b, $p);
  ($base, $piece) = ($b, $p);
}
print $base eq $piece ? join(" and ", @causes) . "\n" : "unexplained\n";
exit($base eq $piece ? 0 : 1);
sub differs_less { my ($a, $b, $c, $d) = @_; return lines($a, $b) > lines($c, $d) }
sub lines { my @a = split /\n/, $_[0]; my @b = split /\n/, $_[1]; my $n = abs(@a - @b); for (0 .. ($#a < $#b ? $#a : $#b)) { $n++ if $a[$_] ne $b[$_] } $n }
