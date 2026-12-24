#!/usr/bin/env perl
use strict;
use warnings;
use File::Spec;
use FindBin;
use Test::More;

# The cpanfile is what the installer reads. A module the code loads but the
# cpanfile does not name is not missing at build time, it is missing when the
# library is loaded on a machine where the module is not installed yet.
#
# The list below is the runtime chain of lib/ and bin/, named by the
# distribution that ships the module: HTTP::Request comes with HTTP::Message,
# Type::Tiny is loaded by Types::Standard and stays named next to it. The
# modules of the perl core (Carp, Digest::MD5, Encode, File::Temp, FindBin,
# Getopt::Long, Test::More) need no declaration.
#
# The test phase carries what the tests need on top of the runtime chain:
# HTTP::Response, which the mock user agent loads, comes with HTTP::Message
# as well.

my $cpanfile = File::Spec->catfile($FindBin::Bin, File::Spec->updir, 'cpanfile');

plan skip_all => 'cpanfile is not part of the distribution' unless -f $cpanfile;

open my $fh, '<', $cpanfile or die "cannot read $cpanfile: $!";
my %runtime;
my %runtime_version;
my %test;
my %test_version;
my $in_test = 0;
while (my $line = <$fh>) {
  if ($line =~ /^\s*on\s+test\s*=>\s*sub\s*\{/) {
    $in_test = 1;
    next;
  }
  if ($in_test && $line =~ /^\s*\};/) {
    $in_test = 0;
    next;
  }
  next unless $line =~ /^\s*requires\s+'([^']+)'(?:\s*,\s*'([^']+)')?/;
  if ($in_test) {
    $test{$1} = 1;
    $test_version{$1} = $2 if defined $2;
  }
  else {
    $runtime{$1} = 1;
    $runtime_version{$1} = $2 if defined $2;
  }
}
close $fh;

# The code of lib/ needs perl 5.10: the defined-or operator (//) is a syntax
# error before it. The distribution needs perl 5.12: the command-line
# interface loads MooX::Options, whose prerequisites Getopt::Long::Descriptive,
# Sub::Exporter and Data::OptList require perl 5.12. Declared, the installer of
# an older perl says so (NA) instead of the library failing to compile or its
# prerequisites failing to install.
is($runtime_version{perl}, '5.012', 'perl 5.012 is the declared minimum');

my @runtime = qw(
  DateTime
  HTTP::Message
  JSON::MaybeXS
  LWP::Protocol::https
  LWP::UserAgent
  Moo
  MooX::Cmd
  MooX::Options
  namespace::clean
  Path::Tiny
  Type::Tiny
  Types::Standard
  URI
);

my @test = qw(
  Capture::Tiny
  Test::More
);

for my $module (@runtime) {
  ok($runtime{$module}, "$module is a declared prerequisite");
}

for my $module (@test) {
  ok($test{$module}, "$module is a declared test prerequisite");
}

# The tests run subtests without a plan of their own, and the CLI tests run
# the script in a subprocess inside them. Test::More 0.96 takes the exit status
# of that subprocess for that of the test and fails the subtest; 0.98 does not.
# perl 5.12 ships 0.94, so the version is declared.
my $test_more = $test_version{'Test::More'};
cmp_ok(defined $test_more ? $test_more : 0, '>=', 0.98,
  'cpanfile asks for Test::More 0.98, older ones fail the CLI subtests');

done_testing;
