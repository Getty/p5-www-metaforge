#!/usr/bin/env perl
use strict;
use warnings;
use Test::More;
use FindBin;
use File::Find ();

# Source scan, offline. The library is written for perl 5.10: postfix
# dereference ($ref->@*, $ref->%*, $ref->@{...}, ...) is perl 5.24 syntax,
# and a module holding it does not compile on 5.10 to 5.22. The suite here
# runs on a newer perl and would never see that, so the scan holds it. The
# POD examples are scanned too: they are copied by readers on the same perls.

my $root = "$FindBin::Bin/..";

my @files;
File::Find::find({ no_chdir => 1, wanted => sub {
  push @files, $File::Find::name if -f $_ && /\.pm\z/;
} }, "$root/lib");
push @files, grep { -f } glob("$root/bin/*");
@files = sort @files;

ok(scalar(@files) > 10, 'found lib and bin sources to scan');

my $re = qr/->\s*(?:[\@\%\$\&\*]\*|\$\#\*|[\@\%][\[\{])/;

subtest 'pattern' => sub {
  for my $postfix ('$self->times->@*', '$h->%*', '$s->$*', '$c->&*', '$a->$#*',
                   '$a->@[0, 1]', '$h->@{qw( a b )}', '$h->%{a}', '$a->%[0]') {
    like($postfix, $re, "catches $postfix");
  }
  for my $circumfix ('@{ $self->times }', '%{ $h }', '${ $s }', '$#{ $a }',
                     '@{ $a }[0, 1]', '@{ $h }{qw( a b )}', '$h->{a}', '$a->[0]',
                     '$code->()', '$self->$method') {
    unlike($circumfix, $re, "leaves $circumfix alone");
  }
};

my @hits;
for my $file (@files) {
  open my $fh, '<:encoding(UTF-8)', $file or die "Cannot read $file: $!";
  while (my $line = <$fh>) {
    push @hits, substr($file, length($root) + 1).':'.$.  .': '.$line if $line =~ $re;
  }
  close $fh;
}
is(scalar(@hits), 0, 'no postfix dereference in lib/ and bin/') or diag(join '', @hits);

done_testing;
