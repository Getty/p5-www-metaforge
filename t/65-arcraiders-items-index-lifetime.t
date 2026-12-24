#!/usr/bin/env perl
use strict;
use warnings;

# The item index behind find_item_* and calculate_* lives as long as the
# cached items responses it was built from. The clock is shifted, the upstream
# is MockUA.
our $SHIFT;
BEGIN {
  $SHIFT = 0;
  *CORE::GLOBAL::time = sub () { CORE::time() + $main::SHIFT };
}

use Test::More;
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/lib";
use HTTP::Response;
use MockUA;
use WWW::MetaForge::ArcRaiders;
use WWW::MetaForge::Cache;

{
  package SwitchableUA;
  our @ISA = ('MockUA');
  sub request {
    my ($self, $request) = @_;
    return HTTP::Response->new(503, 'Service Unavailable') if $self->{down};
    return $self->SUPER::request($request);
  }
}

sub new_api {
  my (%args) = @_;
  my $ttl = delete $args{ttl};
  my $dir = tempdir(CLEANUP => 1);
  my $ua  = SwitchableUA->new(fixtures_dir => "$FindBin::Bin/fixtures");
  my $api = WWW::MetaForge::ArcRaiders->new(
    ua    => $ua,
    cache => WWW::MetaForge::Cache->new(cache_dir => $dir, ttl => $ttl // {}),
    %args,
  );
  return ($api, $ua);
}

my @wanted = (items => [ { item => 'Advanced Electrical Components' } ]);

sub requests { return scalar(() = $_[0]->requests) }

subtest 'within the TTL nothing is asked again' => sub {
  local $SHIFT = 0;
  my ($api, $ua) = new_api(ttl => { items => 3600 });
  $api->calculate_requirements(@wanted);
  my $first = requests($ua);
  ok($first, 'the items are loaded');
  $SHIFT = 3000;
  $ua->{down} = 1;
  is(scalar @{ $api->calculate_requirements(@wanted)->{requirements} }, 2, 'answered');
  is(requests($ua), $first, 'without a request');
};

subtest 'after the TTL the items are fetched again' => sub {
  local $SHIFT = 0;
  my ($api, $ua) = new_api(ttl => { items => 3600 });
  $api->calculate_requirements(@wanted);
  my $first = requests($ua);
  $SHIFT = 3601;
  $api->calculate_requirements(@wanted);
  is(requests($ua), 2 * $first, 'every page once more');
};

subtest 'after the TTL an upstream failure is not hidden' => sub {
  for my $method (qw(calculate_requirements calculate_base_requirements)) {
    local $SHIFT = 0;
    my ($api, $ua) = new_api(ttl => { items => 3600 });
    $api->$method(@wanted);
    $SHIFT = 3601;
    $ua->{down} = 1;
    ok(!eval { $api->$method(@wanted); 1 }, "$method dies");
    like($@, qr/API request failed: 503/, 'with the upstream answer');
  }
  local $SHIFT = 0;
  my ($api, $ua) = new_api(ttl => { items => 3600 });
  $api->find_item_by_name('Wires');
  $SHIFT = 3601;
  $ua->{down} = 1;
  ok(!eval { $api->find_item_by_name('Wires'); 1 }, 'find_item_by_name dies');
  ok(!eval { $api->find_item_by_id('wires'); 1 }, 'find_item_by_id dies');
};

subtest 'the age counts from the responses, not from building the index' => sub {
  local $SHIFT = 0;
  my ($api, $ua) = new_api(ttl => { items => 3600 });
  $api->items_all(includeComponents => 'true');
  $SHIFT = 3000;
  $api->find_item_by_name('Wires');    # built from 3000 seconds old responses
  my $so_far = requests($ua);
  $SHIFT = 3601;
  $api->find_item_by_name('Wires');
  ok(requests($ua) > $so_far, 'fetched again');
};

subtest 'clear_cache drops the index too' => sub {
  for my $endpoint ('items', undef) {
    my ($api, $ua) = new_api();
    $api->find_item_by_name('Wires');
    my $first = requests($ua);
    $api->clear_cache($endpoint);
    $api->find_item_by_name('Wires');
    is(requests($ua), 2 * $first, $endpoint // 'all');
  }
};

subtest 'an old page behind the last one does not count' => sub {
  local $SHIFT = 0;
  my ($api, $ua) = new_api(ttl => { items => 3600 });
  $api->find_item_by_name('Wires');
  my $pages = requests($ua);
  # left over from a time the list was one page longer
  $SHIFT = -7200;
  $api->cache->set('items', { includeComponents => 'true', page => $pages + 1 }, { data => [] });
  $SHIFT = 0;
  $api->clear_items_cache;
  $api->find_item_by_name('Wires');
  my $built = $api->_items_cache;
  $api->find_item_by_name('Wires') for 1 .. 4;
  is($api->_items_cache, $built, 'built once');
  is(requests($ua), $pages, 'from the cached pages');
  ok($api->_items_cache->{fetched} >= CORE::time() - 60, 'age of the pages in use');
};

subtest 'clearing the cache object drops the index too' => sub {
  my ($api, $ua) = new_api();
  $api->find_item_by_name('Wires');
  my $first = requests($ua);
  $api->cache->clear('items');
  $api->find_item_by_name('Wires');
  is(requests($ua), 2 * $first, 'every page once more');
};

subtest 'without a TTL the responses and the index stay' => sub {
  local $SHIFT = 0;
  my ($api, $ua) = new_api();
  $api->find_item_by_name('Wires');
  my $first = requests($ua);
  $SHIFT = 10 * 365 * 86400;
  $api->find_item_by_name('Wires');
  is(requests($ua), $first, 'no request');
};

subtest 'with the cache off nothing is kept' => sub {
  my ($api, $ua) = new_api(use_cache => 0);
  $api->calculate_base_requirements(items => [ { item => 'Advanced Electrical Components' } ]);
  my $first = requests($ua);
  ok(!$api->_items_cache, 'no index kept');
  $api->calculate_base_requirements(@wanted);
  is(requests($ua), 2 * $first, 'each call loads the items once');
  $ua->{down} = 1;
  ok(!eval { $api->calculate_requirements(@wanted); 1 }, 'a failure shows');

  my $before = requests($ua);
  is_deeply($api->calculate_requirements(items => []), { requirements => [], missing => [] }, 'nothing asked for');
  is(requests($ua), $before, 'loads nothing');
};

done_testing;
