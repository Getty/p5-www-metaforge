package WWW::MetaForge::ArcRaiders;
# ABSTRACT: Perl client for the MetaForge ARC Raiders API
our $VERSION = '0.100';

use Moo;
use LWP::UserAgent;
use JSON::MaybeXS;
use Carp qw(croak);
use List::Util qw(max min);
use namespace::clean;

our $DEBUG = $ENV{WWW_METAFORGE_ARCRAIDERS_DEBUG};

use WWW::MetaForge::Cache;
use WWW::MetaForge::GameMapData;
use WWW::MetaForge::ArcRaiders::Request;
use WWW::MetaForge::ArcRaiders::Result::Item;
use WWW::MetaForge::ArcRaiders::Result::Arc;
use WWW::MetaForge::ArcRaiders::Result::Quest;
use WWW::MetaForge::ArcRaiders::Result::Trader;
use WWW::MetaForge::ArcRaiders::Result::Ermal;
use WWW::MetaForge::ArcRaiders::Result::HideoutStation;
use WWW::MetaForge::ArcRaiders::Result::WeeklyTrial;
use WWW::MetaForge::ArcRaiders::Result::WeeklyTrialWindow;
use WWW::MetaForge::ArcRaiders::Result::EventTimer;
use WWW::MetaForge::ArcRaiders::Result::MapMarker;

=head1 SYNOPSIS

    use WWW::MetaForge::ArcRaiders;

    my $api = WWW::MetaForge::ArcRaiders->new;

    # Get items
    my $items = $api->items;
    for my $item (@$items) {
        say $item->name . " (" . $item->rarity . ")";
    }

    # Search with parameters
    my $ferro = $api->items(search => 'Ferro');

    # What the next Gunsmith level takes
    my ($gunsmith) = grep { $_->id eq 'weapon-bench' } @{ $api->hideout };
    say "$_->{quantity}x $_->{id}" for @{ $gunsmith->level(2)->required_items };

    # This week's trials
    say $_->name for grep { $_->is_active } @{ $api->weekly_trials };

    # Event timers with helper methods
    my $events = $api->event_timers;
    for my $event (@$events) {
        say $event->name;
        say "  Active!" if $event->is_active_now;
    }

    # Disable caching
    my $api = WWW::MetaForge::ArcRaiders->new(use_cache => 0);

    # For async usage (e.g., with WWW::Chain)
    my $request = $api->request->items(search => 'Ferro');

=head1 DESCRIPTION

Perl interface to the MetaForge ARC Raiders API for game data
(items, ARCs, quests, traders, Ermal's offers, hideout stations, weekly
trials, event timers, map data).

=cut

# Fixed list of ARC Raiders maps (API mapID format)
our @MAPS = qw(dam spaceport buried-city blue-gate riven-tides stella-montis pendola-pass);
our %MAP_DISPLAY_NAMES = (
  'dam'           => 'Dam',
  'spaceport'     => 'Spaceport',
  'buried-city'   => 'Buried City',
  'blue-gate'     => 'Blue Gate',
  'riven-tides'   => 'Riven Tides',
  'stella-montis' => 'Stella Montis',
  'pendola-pass'  => 'Pendola Pass',
);

sub maps { return @MAPS }

=method maps

    my @maps = $api->maps;

Returns list of available ARC Raiders map IDs (e.g., C<dam>, C<spaceport>,
C<buried-city>, C<blue-gate>, C<riven-tides>, C<stella-montis>,
C<pendola-pass>).

=cut

sub map_display_names { return %MAP_DISPLAY_NAMES }

=method map_display_names

    my %names = $api->map_display_names;

Returns hash of map ID to display name (e.g., C<dam> => "Dam").

=cut

sub map_display_name {
  my ($self, $map_id) = @_;
  return $MAP_DISPLAY_NAMES{$map_id} // $map_id;
}

=method map_display_name

    my $name = $api->map_display_name('dam');  # "Dam"

Returns human-readable display name for a map ID. Falls back to the
ID itself if no display name is available.

=cut

has ua => (
  is      => 'ro',
  lazy    => 1,
  builder => '_build_ua',
);

=attr ua

L<LWP::UserAgent> instance. Built lazily with sensible defaults.

=cut

has request => (
  is      => 'ro',
  lazy    => 1,
  default => sub { WWW::MetaForge::ArcRaiders::Request->new },
);

=attr request

L<WWW::MetaForge::ArcRaiders::Request> instance for creating
L<HTTP::Request> objects. Use for async framework integration.

=cut

has cache => (
  is      => 'ro',
  lazy    => 1,
  builder => '_build_cache',
);

=attr cache

L<WWW::MetaForge::Cache> instance for response caching.

=cut

has use_cache => (
  is      => 'ro',
  default => 1,
);

=attr use_cache

Boolean, default true. Set to false to disable caching.

=cut

has max_pages => (
  is      => 'ro',
  default => 100,
);

=attr max_pages

Maximum number of pages the C<items_all>, C<arcs_all> and C<quests_all>
methods fetch. Defaults to 100. When the limit is reached, the call dies
with an error instead of returning an incomplete answer.

=cut

has cache_dir => (
  is => 'ro',
);

=attr cache_dir

Optional L<Path::Tiny> path for cache directory. Defaults to
XDG cache dir on Unix, LOCALAPPDATA on Windows.

=cut

has json => (
  is      => 'ro',
  lazy    => 1,
  default => sub { JSON::MaybeXS->new(utf8 => 1) },
);

=attr json

L<JSON::MaybeXS> instance for encoding/decoding JSON responses.

=cut

has debug => (
  is      => 'ro',
  default => sub { $DEBUG },
);

=attr debug

Boolean. Enable debug output. Also settable via
C<$ENV{WWW_METAFORGE_ARCRAIDERS_DEBUG}>.

=cut

sub _debug {
  my ($self, $msg) = @_;
  return unless $self->debug;
  my $ts = localtime;
  warn "[WWW::MetaForge::ArcRaiders $ts] $msg\n";
}

sub _build_ua {
  my ($self) = @_;
  my $ua = LWP::UserAgent->new(
    agent   => 'WWW-MetaForge-ArcRaiders/' . ($WWW::MetaForge::ArcRaiders::VERSION // 'dev'),
    timeout => 30,
  );
  return $ua;
}

sub _build_cache {
  my ($self) = @_;
  my %args;
  $args{cache_dir} = $self->cache_dir if defined $self->cache_dir;
  return WWW::MetaForge::Cache->new(%args);
}

has game_map_data => (
  is      => 'ro',
  lazy    => 1,
  builder => '_build_game_map_data',
);

=attr game_map_data

L<WWW::MetaForge::GameMapData> instance used for C<map_data> calls.
Configured automatically with ARC Raiders specific marker class, and with
this object's C<ua>, C<cache>, C<use_cache> and C<debug>, so an injected
user agent also serves the map data requests.

=cut

sub _build_game_map_data {
  my ($self) = @_;
  return WWW::MetaForge::GameMapData->new(
    ua           => $self->ua,     # Share (or injected) user agent
    debug        => $self->debug,
    use_cache    => $self->use_cache,
    cache        => $self->cache,  # Share cache with ArcRaiders
    marker_class => 'WWW::MetaForge::ArcRaiders::Result::MapMarker',
  );
}

sub _request_target {
  my ($self, $http_request) = @_;

  my $uri = $http_request->uri;
  my $target = $uri->path;
  my $query = $uri->query;
  $target .= '?' . $query if defined $query && length $query;

  return $target;
}

sub _fetch {
  my ($self, $endpoint, $http_request, %params) = @_;

  my $skip_cache = delete $params{_skip_cache};
  my $not_found_ok = delete $params{_not_found_ok};

  if ($self->use_cache && !$skip_cache) {
    my $cached = $self->cache->get($endpoint, \%params);
    if (defined $cached) {
      $self->_debug("CACHE HIT: $endpoint");
      return $cached;
    }
    $self->_debug("CACHE MISS: $endpoint");
  }

  my $url = $http_request->uri;
  $self->_debug("REQUEST: GET $url");

  my $response = $self->ua->request($http_request);

  $self->_debug("RESPONSE: " . $response->code . " " . $response->message);

  unless ($response->is_success) {
    return if $not_found_ok && $response->code == 404;
    croak sprintf("API request failed: %s %s (%s %s)",
      $response->code, $response->message, $http_request->method,
      $self->_request_target($http_request));
  }

  my $data = eval { $self->json->decode($response->decoded_content) };
  croak "Failed to parse JSON response: $@" if $@;

  # Records of the data section (_extract_data): the entries of a list (items,
  # arcs, quests, events-schedule, weekly-trials, the bare hideout list), the
  # traders of the traders object (keyed by trader name; like traders, a hash
  # without id is that object), 1 for the single record of a quest lookup by
  # id. Envelope fields (pagination, ermal, cachedAt, the window boundaries)
  # are no records.
  my $records = $self->_extract_data($data);
  my $count = ref $records eq 'ARRAY' ? scalar(@$records)
    : ref $records eq 'HASH' && !exists $records->{id} ? scalar(keys %$records)
    : 1;
  $self->_debug("PARSED: $count records");

  if ($self->use_cache && !$skip_cache) {
    $self->cache->set($endpoint, \%params, $data);
    $self->_debug("CACHE SET: $endpoint");
  }

  return $data;
}

sub _extract_data {
  my ($self, $response) = @_;

  return $response unless ref $response eq 'HASH';

  # API returns {"data": ...} or {"success": true, "data": ...}
  if (exists $response->{data}) {
    return $response->{data};
  }

  return $response;
}

sub _to_objects {
  my ($self, $data, $class) = @_;

  return [] unless defined $data;

  if (ref $data eq 'ARRAY') {
    return [ map { $class->from_hashref($_) } @$data ];
  } elsif (ref $data eq 'HASH') {
    # Single item from API (e.g., when querying by id=) - wrap in array for consistency
    return [ $class->from_hashref($data) ];
  }

  return $data;
}

# Generic paginated fetch - returns {data => [...], pagination => {...}}
#
# The quests endpoint answers an id that no quest carries with 404
# {"error":"Quest not found"}, where items and arcs answer 200 with empty
# data. For a quest lookup by id that 404 means no quest: data is empty and
# pagination undef, as the API sends no pagination for a quest id at all.
# Nothing is cached for it, the API sent no response to store.
sub _fetch_paginated {
  my ($self, $endpoint, $request_method, $result_class, %params) = @_;

  my $req = $self->request->$request_method(%params);
  my $response = $self->_fetch($endpoint, $req, %params,
    $endpoint eq 'quests' && defined $params{id} ? ( _not_found_ok => 1 ) : (),
  );
  my $data = $self->_extract_data($response);
  my $pagination = ref $response eq 'HASH' ? $response->{pagination} : undef;

  return {
    data       => $self->_to_objects($data, $result_class),
    pagination => $pagination,
  };
}

# Fetch all pages for a paginated endpoint
sub _fetch_all_pages {
  my ($self, $endpoint, $request_method, $result_class, %params) = @_;

  my @all_data;
  my $current_page = 1;

  while (1) {
    $params{page} = $current_page;
    my $result = $self->_fetch_paginated($endpoint, $request_method, $result_class, %params);
    push @all_data, @{$result->{data}};

    my $pagination = $result->{pagination};
    last unless $pagination && $pagination->{hasNextPage};

    if ($current_page >= $self->max_pages) {
      my $pages = $self->max_pages == 1 ? 'page' : 'pages';
      my $request = $self->request->$request_method(%params);
      croak sprintf("the pagination stopped after %d %s,"
          . ' the answer is incomplete (%s %s)',
        $self->max_pages, $pages, $request->method, $self->_request_target($request));
    }

    $current_page++;
  }

  return \@all_data;
}

sub items {
  my ($self, %params) = @_;
  return $self->_fetch_paginated('items', 'items', 'WWW::MetaForge::ArcRaiders::Result::Item', %params)->{data};
}

=method items

    my $items = $api->items(%params);

Returns ArrayRef of L<WWW::MetaForge::ArcRaiders::Result::Item> from
first page. The API documents the parameters C<page>, C<limit> (default 50,
max 1000, max 100 with C<includeComponents>), C<id>, C<item_type>,
C<rarity>, C<search>, C<loadout_slot>, C<workbench>, C<subcategory>,
C<shield_type>, C<includeComponents>, C<sortBy>, C<sortOrder> and
C<minimal>. C<item_type> and C<rarity> match exactly and case-sensitively.
The relations (C<components>, C<recycle_components>, C<recycle_from>,
C<used_in>, C<sold_by>, C<dropped_by>, C<mods>, C<relationships>) are only
sent with C<< includeComponents => 'true' >>.

=cut

sub items_paginated {
  my ($self, %params) = @_;
  return $self->_fetch_paginated('items', 'items', 'WWW::MetaForge::ArcRaiders::Result::Item', %params);
}

=method items_paginated

    my $result = $api->items_paginated(%params);
    my $items = $result->{data};
    my $pagination = $result->{pagination};

Returns HashRef with C<data> (items ArrayRef) and C<pagination> info
(total, page, totalPages, hasNextPage).

=cut

sub items_all {
  my ($self, %params) = @_;
  return $self->_fetch_all_pages('items', 'items', 'WWW::MetaForge::ArcRaiders::Result::Item', %params);
}

=method items_all

    my $items = $api->items_all(%params);

Fetches all pages and returns complete ArrayRef of all items.
Use with caution on large datasets. The call dies with an error when
the C<max_pages> limit is reached.

=cut

# Legacy alias
sub items_with_pagination { shift->items_paginated(@_) }

sub arcs {
  my ($self, %params) = @_;
  return $self->_fetch_paginated('arcs', 'arcs', 'WWW::MetaForge::ArcRaiders::Result::Arc', %params)->{data};
}

=method arcs

    my $arcs = $api->arcs(%params);

Returns ArrayRef of L<WWW::MetaForge::ArcRaiders::Result::Arc> from
first page. The API documents the parameters C<page>, C<limit> (default 50,
max 100), C<id>, C<search>, C<includeLoot>, C<sortBy> and C<sortOrder>.
The loot list is only sent with C<< includeLoot => 'true' >>; the API
ignores other values such as C<1>.

=cut

sub arcs_paginated {
  my ($self, %params) = @_;
  return $self->_fetch_paginated('arcs', 'arcs', 'WWW::MetaForge::ArcRaiders::Result::Arc', %params);
}

=method arcs_paginated

    my $result = $api->arcs_paginated(%params);

Returns HashRef with C<data> and C<pagination> info.

=cut

sub arcs_all {
  my ($self, %params) = @_;
  return $self->_fetch_all_pages('arcs', 'arcs', 'WWW::MetaForge::ArcRaiders::Result::Arc', %params);
}

=method arcs_all

    my $arcs = $api->arcs_all(%params);

Fetches all pages and returns complete ArrayRef of all ARCs.
The call dies with an error when the C<max_pages> limit is reached.

=cut

sub quests {
  my ($self, %params) = @_;
  return $self->_fetch_paginated('quests', 'quests', 'WWW::MetaForge::ArcRaiders::Result::Quest', %params)->{data};
}

=method quests

    my $quests = $api->quests(%params);

Returns ArrayRef of L<WWW::MetaForge::ArcRaiders::Result::Quest> from
first page. The API documents the parameters C<id>, C<page>, C<limit>
(default 40, max 100), C<search>, C<sortBy> and C<sortOrder>. An C<id> that
no quest carries returns an empty ArrayRef, as with C<items> and C<arcs>;
the API answers it with 404 Not Found.

=cut

sub quests_paginated {
  my ($self, %params) = @_;
  return $self->_fetch_paginated('quests', 'quests', 'WWW::MetaForge::ArcRaiders::Result::Quest', %params);
}

=method quests_paginated

    my $result = $api->quests_paginated(%params);

Returns HashRef with C<data> and C<pagination> info. An C<id> that no quest
carries returns empty C<data> and undef C<pagination>, as the API sends no
pagination for an C<id> query; the API answers it with 404 Not Found.

=cut

sub quests_all {
  my ($self, %params) = @_;
  return $self->_fetch_all_pages('quests', 'quests', 'WWW::MetaForge::ArcRaiders::Result::Quest', %params);
}

=method quests_all

    my $quests = $api->quests_all(%params);

Fetches all pages and returns complete ArrayRef of all quests.
The call dies with an error when the C<max_pages> limit is reached.

=cut

# Legacy alias
sub quests_with_pagination {
  my ($self, %params) = @_;
  my $result = $self->quests_paginated(%params);
  return { quests => $result->{data}, pagination => $result->{pagination} };
}

sub traders {
  my ($self, %params) = @_;
  my $req = $self->request->traders(%params);
  my $response = $self->_fetch('traders', $req, %params);
  my $data = $self->_extract_data($response);

  # Traders API returns {"TraderName": [...items...], ...}
  # Convert to array of trader objects
  if (ref $data eq 'HASH' && !exists $data->{id}) {
    my @traders;
    for my $name (sort keys %$data) {
      push @traders, WWW::MetaForge::ArcRaiders::Result::Trader->new(
        name      => $name,
        inventory => $data->{$name},
        _raw      => { name => $name, inventory => $data->{$name} },
      );
    }
    return \@traders;
  }

  return $self->_to_objects($data, 'WWW::MetaForge::ArcRaiders::Result::Trader');
}

=method traders

    my $traders = $api->traders(%params);

Returns ArrayRef of L<WWW::MetaForge::ArcRaiders::Result::Trader>, one per
trader in the C<data> section of the C</traders> response.

=cut

sub ermal {
  my ($self, %params) = @_;
  my $req = $self->request->traders(%params);
  my $response = $self->_fetch('traders', $req, %params);
  return unless ref $response->{ermal} eq 'HASH';
  return WWW::MetaForge::ArcRaiders::Result::Ermal->from_hashref($response->{ermal});
}

=method ermal

    my $ermal = $api->ermal;
    for my $offer (@{ $ermal->offers }) {
        say $offer->{offer_title};
    }

Returns a L<WWW::MetaForge::ArcRaiders::Result::Ermal> with Ermal's
time-limited offers and permanent services. The API sends them as the C<ermal> section of
the C</traders> response, next to C<data>; this method reads the same
response as C<traders> and shares its cache entry, so calling both costs one
request when caching is on. Returns undef when the response carries no
C<ermal> section. The raw section is in C<< $api->traders_raw->{ermal} >>.

=cut

sub hideout {
  my ($self, %params) = @_;
  my $req = $self->request->hideout(%params);
  my $response = $self->_fetch('hideout', $req, %params);
  return $self->_to_objects($response, 'WWW::MetaForge::ArcRaiders::Result::HideoutStation');
}

=method hideout

    my $stations = $api->hideout;
    my ($gunsmith) = grep { $_->id eq 'weapon-bench' } @$stations;
    my $level = $gunsmith->level(2);

Returns ArrayRef of L<WWW::MetaForge::ArcRaiders::Result::HideoutStation>,
one per station of the C</hideout> response (crafting benches, Scrappy, the
Outpost), each with its upgrade levels. The API sends a bare list, takes no
parameters and does not paginate. The endpoint is not in the API
documentation.

=cut

sub weekly_trials {
  my ($self, %params) = @_;
  my $response = $self->_weekly_trials_response(%params);
  return $self->_to_objects($response->{data}, 'WWW::MetaForge::ArcRaiders::Result::WeeklyTrial');
}

=method weekly_trials

    my $trials = $api->weekly_trials;
    my @active   = grep { $_->is_active } @$trials;
    my @upcoming = grep { $_->upcoming } @$trials;

Returns ArrayRef of L<WWW::MetaForge::ArcRaiders::Result::WeeklyTrial> from
the C<data> list of the C</weekly-trials> response: the trials of the running
and of the next window, followed by the catalog of trials that are not
scheduled. The API takes no parameters and does not paginate. The endpoint
is not in the API documentation.

C<is_active> and C<upcoming> describe the moment the API answered, so a
cached response is only used until the running window ends or the next one
starts, whichever comes first; after that the next call fetches it again.

=cut

sub weekly_trials_window {
  my ($self, %params) = @_;
  my $response = $self->_weekly_trials_response(%params);
  my %window = map { $_ => $response->{$_} } grep { $_ ne 'data' } keys %$response;
  return WWW::MetaForge::ArcRaiders::Result::WeeklyTrialWindow->from_hashref(\%window);
}

=method weekly_trials_window

    my $window = $api->weekly_trials_window;
    say 'Next trials start at ', scalar gmtime $window->next_window_start;

Returns a L<WWW::MetaForge::ArcRaiders::Result::WeeklyTrialWindow> with the
end of the running and the start of the next trial window, which the API
sends next to C<data>. Reads the same response as C<weekly_trials> and
shares its cache entry, so calling both costs one request when caching is
on.

=cut

sub _weekly_trials_response {
  my ($self, %params) = @_;

  # is_active and upcoming describe the moment the API answered: a cached
  # response is stale once the first window boundary in it has passed.
  if ($self->use_cache) {
    my $cached = $self->cache->get('weekly_trials', \%params);
    if ($cached && time() >= min($cached->{activeWindowEnd}, $cached->{nextWindowStart})) {
      $self->_debug("CACHE STALE (trial window over): weekly_trials");
      $self->cache->clear('weekly_trials');
    }
  }

  my $req = $self->request->weekly_trials(%params);
  return $self->_fetch('weekly_trials', $req, %params);
}

# event_timers: always fresh (no cache) - time-critical data
sub event_timers {
  my ($self, %params) = @_;
  my $req = $self->request->event_timers(%params);
  my $response = $self->_fetch('event_timers', $req, %params, _skip_cache => 1);
  my $data = $self->_extract_data($response);
  return $self->_group_event_timers($data);
}

=method event_timers

    my $events = $api->event_timers(%params);
    my $na     = $api->event_timers(region => 'north-america');

Returns ArrayRef of L<WWW::MetaForge::ArcRaiders::Result::EventTimer>, one
per event name and map, built from the C</events-schedule> endpoint. The API
sends one record per scheduled run (C<startTime>/C<endTime> in epoch
milliseconds, UTC) for a window of about 42 hours that starts some hours in
the past; the records that share name and map are grouped into one
EventTimer with one TimeSlot per run.
Always fetches fresh data (bypasses cache) since event timers are time-sensitive.

C<%params> go into the query string unchanged. The official API
documentation lists no parameters for this endpoint; the live API was
observed to accept these:

=over 4

=item region

Server region of the schedule: C<europe> (the default), C<north-america>,
C<oceania>, C<east-asia>, C<brazil> or C<all>. Each region has its own
schedule. An unknown region silently returns the C<europe> schedule; the
C<region> field of the response envelope (see C<event_timers_raw>) names the
region that was served. With C<all> every record carries its own C<region>
field, and the records are grouped by name, map and region, so each
EventTimer holds one region's schedule (see
L<WWW::MetaForge::ArcRaiders::Result::EventTimer/region>).

=item map

Only the events on this map, given as display name (C<Dam>,
C<Stella Montis>).

=item name

Only the events with this name (C<Night Raid>).

=back

C<includeAll> is not supported: it adds placeholder records for events
without a schedule (map C<Unknown>, C<startTime> and C<endTime> 0), which
would turn into time slots at the epoch.

=cut

# Group the flat events-schedule records by name+map (+region, which the API
# sends per record only for region=all): one ArrayRef of records per timer
sub _event_timer_records {
  my ($self, $data) = @_;

  return [] unless $data && ref $data eq 'ARRAY';

  my %grouped;
  for my $event (@$data) {
    my @key = ($event->{name}, $event->{map});
    push @key, $event->{region} if exists $event->{region};
    push @{ $grouped{ join "\0", @key } }, $event;
  }

  return [ map { $grouped{$_} } sort keys %grouped ];
}

# Build EventTimer objects from the grouped records
sub _group_event_timers {
  my ($self, $data) = @_;
  return [ map {
    WWW::MetaForge::ArcRaiders::Result::EventTimer->from_grouped($_->[0]{name}, $_->[0]{map}, $_)
  } @{ $self->_event_timer_records($data) } ];
}

# A cached events-schedule entry is stale once a timer that still had a run
# ahead when it was fetched has started its last run in it: from then on its
# next_time is undef, while the API, whose window moves on, knows later runs.
# Timers without a run ahead at fetch time do not count; when no timer had
# one, the entry is always stale. Seconds as in TimeSlot (int of ms / 1000).
sub _event_timers_stale {
  my ($self, $entry) = @_;
  my $fetched = $entry->{timestamp} // 0;
  my @last_starts = grep { $_ > $fetched }
    map { int(max(map { $_->{startTime} } @$_) / 1000) }
    @{ $self->_event_timer_records($self->_extract_data($entry->{data})) };
  return !@last_starts || time() >= min(@last_starts);
}

# The events-schedule response behind event_timers_cached and event_timers_raw.
# A stale entry is fetched again and overwritten with set, which replaces just
# this parameter set; Cache clear would remove the entries of every region and
# filter, fresh ones included.
sub _event_timers_response {
  my ($self, %params) = @_;
  my $req = $self->request->event_timers(%params);

  if ($self->use_cache) {
    my $entry = $self->cache->get_entry('event_timers', \%params);
    if ($entry && $self->_event_timers_stale($entry)) {
      $self->_debug("CACHE STALE (a timer ran out of runs): event_timers");
      my $response = $self->_fetch('event_timers', $req, %params, _skip_cache => 1);
      $self->cache->set('event_timers', \%params, $response);
      $self->_debug("CACHE SET: event_timers");
      return $response;
    }
  }

  return $self->_fetch('event_timers', $req, %params);
}

sub event_timers_cached {
  my ($self, %params) = @_;
  my $data = $self->_extract_data($self->_event_timers_response(%params));
  return $self->_group_event_timers($data);
}

=method event_timers_cached

    my $events = $api->event_timers_cached(%params);

Like C<event_timers>, but served from the cache.

The cached response is fetched again as soon as one of its timers that still
had a run ahead when it was fetched has started its last run in it: from then
on its C<next_time> would be undef, while the API, whose window moves on,
already knows later runs. Timers without a run ahead at fetch time do not
count, and a response without any run ahead is not served from the cache. A
TTL for C<event_timers> (see L<WWW::MetaForge::Cache/ttl>) applies on top.

Runs that enter the API's window after the fetch show up with the next
fetch; C<event_timers_hourly> fetches once an hour.

=cut

# event_timers_hourly: cached but invalidates at the start of each hour
sub event_timers_hourly {
  my ($self, %params) = @_;

  # Calculate current hour boundary (epoch time at minute 0 of current hour)
  my $now = time();
  my $current_hour = int($now / 3600) * 3600;

  # Check if we have valid cached data from this hour
  my $cache_key = 'event_timers_hourly';
  if ($self->use_cache) {
    my $cached = $self->cache->get_entry($cache_key, \%params);
    if ($cached) {
      my $cached_time = $cached->{timestamp} // 0;
      # Valid if cached in the same hour
      if ($cached_time >= $current_hour) {
        $self->_debug("CACHE HIT (hourly): $cache_key");
        my $data = $cached->{data};
        return $self->_group_event_timers($data);
      }
      $self->_debug("CACHE EXPIRED (new hour): $cache_key");
    }
  }

  # Fetch fresh data
  my $req = $self->request->event_timers(%params);
  my $response = $self->_fetch('event_timers', $req, %params, _skip_cache => 1);
  my $data = $self->_extract_data($response);

  # Store in our hourly cache
  if ($self->use_cache) {
    $self->cache->set($cache_key, \%params, $data);
    $self->_debug("CACHE SET (hourly): $cache_key");
  }

  return $self->_group_event_timers($data);
}

=method event_timers_hourly

    my $events = $api->event_timers_hourly;

Like C<event_timers_cached> but invalidates the cache at the start of
each hour (when minute becomes 0). Useful for scheduled data that
updates hourly.

=cut

sub map_data {
  my ($self, %params) = @_;
  return $self->game_map_data->map_data(%params);
}

=method map_data

    my $markers = $api->map_data(%params);

Returns ArrayRef of L<WWW::MetaForge::ArcRaiders::Result::MapMarker>.
Supports C<map> parameter.

=cut

sub items_raw {
  my ($self, %params) = @_;
  my $req = $self->request->items(%params);
  return $self->_fetch('items', $req, %params);
}

=method items_raw

=method arcs_raw

=method quests_raw

=method traders_raw

=method hideout_raw

=method weekly_trials_raw

=method event_timers_raw

=method map_data_raw

Same as the corresponding methods but return raw HashRef/ArrayRef instead of result objects.
C<event_timers_raw> shares the cache entry and its expiry rule with
C<event_timers_cached>.

=cut

sub arcs_raw {
  my ($self, %params) = @_;
  my $req = $self->request->arcs(%params);
  return $self->_fetch('arcs', $req, %params);
}

sub quests_raw {
  my ($self, %params) = @_;
  my $req = $self->request->quests(%params);
  return $self->_fetch('quests', $req, %params);
}

sub traders_raw {
  my ($self, %params) = @_;
  my $req = $self->request->traders(%params);
  return $self->_fetch('traders', $req, %params);
}

sub hideout_raw {
  my ($self, %params) = @_;
  my $req = $self->request->hideout(%params);
  return $self->_fetch('hideout', $req, %params);
}

sub weekly_trials_raw {
  my ($self, %params) = @_;
  return $self->_weekly_trials_response(%params);
}

sub event_timers_raw {
  my ($self, %params) = @_;
  return $self->_event_timers_response(%params);
}

sub map_data_raw {
  my ($self, %params) = @_;
  return $self->game_map_data->map_data_raw(%params);
}

sub clear_cache {
  my ($self, $endpoint) = @_;
  $self->cache->clear($endpoint);
  $self->clear_items_cache if !defined $endpoint || $endpoint eq 'items';
}

=method clear_cache

    $api->clear_cache('items');  # Clear specific endpoint
    $api->clear_cache;           # Clear all

Clear cached responses. Clearing all of them or those of C<items> also drops
the item index of L</find_item_by_name>.

=cut

# The item index for lookups, built from all items responses. It lives as long
# as those do: no longer than the cache TTL of "items", counted from the oldest
# of them, and not at all with the cache off.
has _items_cache => (
  is      => 'rw',
  default => sub { undef },
);

sub _ensure_items_cache {
  my ($self) = @_;
  my $index = $self->_items_cache;
  my %params = (includeComponents => 'true');
  if ($index) {
    my $ttl = $self->cache->ttl->{items};
    # A cache cleared directly, past clear_cache, takes the index with it
    return $index
      unless ($ttl && time() - $index->{fetched} > $ttl)
      || ($index->{stored} && !$self->cache->get_entry('items', { %params, page => 1 }));
    $self->_debug("CACHE STALE: item index");
    $self->_items_cache(undef);
  }

  $self->_debug("Loading all items for requirements calculation...");
  my $items = $self->items_all(%params);
  my %by_name;
  my %by_id;
  for my $item (@$items) {
    $by_name{lc($item->name)} = $item;
    $by_id{$item->id} = $item;
  }
  $index = { by_name => \%by_name, by_id => \%by_id, list => $items };
  $self->_debug("Loaded " . scalar(@$items) . " items");

  if ($self->use_cache) {
    $index->{fetched} = time();
    for (my $page = 1; my $entry = $self->cache->get_entry('items', { %params, page => $page }); $page++) {
      $index->{stored} = 1;
      $index->{fetched} = min($index->{fetched}, $entry->{timestamp} // 0);
      # the last page loaded: older pages may be left behind it
      my $pagination = $entry->{data}{pagination};
      last unless $pagination && $pagination->{hasNextPage};
    }
    $self->_items_cache($index);
  }

  return $index;
}

sub find_item_by_name {
  my ($self, $name) = @_;
  my $cache = $self->_ensure_items_cache;
  return $cache->{by_name}{lc($name)};
}

# A name lookup for one calculation: the items are loaded on its first use and
# serve the whole calculation, also with the cache off
sub _item_finder {
  my ($self) = @_;
  my $index;
  return sub {
    my ($name) = @_;
    $index //= $self->_ensure_items_cache;
    return $index->{by_name}{lc($name)};
  };
}

=method find_item_by_name

    my $item = $api->find_item_by_name('Ferro I');

Find an item by exact name (case-insensitive). The first call loads all items
into an index, which serves the following lookups as long as the cache would
serve the items responses: the TTL of C<items> in L<WWW::MetaForge::Cache/ttl>,
counted from when they were fetched, and without a TTL until L</clear_cache> or
L</clear_items_cache>. Clearing C<items> in L</cache> itself drops it as well.
A failure to load them again dies. With C<use_cache> off nothing is kept: every
call of this method, C<find_item_by_id> or a C<calculate_*> method loads all
items (once per call).

=cut

sub find_item_by_id {
  my ($self, $id) = @_;
  my $cache = $self->_ensure_items_cache;
  return $cache->{by_id}{$id};
}

=method find_item_by_id

    my $item = $api->find_item_by_id('ferro-i');

Find an item by its ID.

=cut

sub calculate_requirements {
  my ($self, %args) = @_;
  my $items = $args{items} // [];

  my %total;
  my @missing;
  my $find = $self->_item_finder;

  for my $req (@$items) {
    my $name = $req->{item} // $req->{name};
    my $count = $req->{count} // $req->{quantity} // 1;

    my $item = $find->($name);
    unless ($item) {
      push @missing, { item => $name, count => $count, reason => 'not_found' };
      next;
    }

    my $crafting = $item->components // [];
    if (@$crafting) {
      for my $mat (@$crafting) {
        my $mat_name = $mat->{component}{name};
        my $mat_count = ($mat->{quantity} // 1) * $count;
        $total{$mat_name} += $mat_count if $mat_name;
      }
    } else {
      # Item has no crafting requirements - it's already a base material
      push @missing, { item => $name, count => $count, reason => 'not_craftable' };
    }
  }

  # Resolve total to item objects
  my @requirements;
  for my $name (sort keys %total) {
    my $item = $find->($name);
    if ($item) {
      push @requirements, { item => $item, count => $total{$name} };
    } else {
      push @missing, { item => $name, count => $total{$name}, reason => 'material_not_found' };
    }
  }

  return {
    requirements => \@requirements,
    missing      => \@missing,
  };
}

=method calculate_requirements

    my $result = $api->calculate_requirements(
      items => [
        { item => 'Ferro II', count => 2 },
        { item => 'Advanced Circuit', count => 1 },
      ]
    );

    for my $req (@{$result->{requirements}}) {
      say $req->{item}->name . " x" . $req->{count};
    }

Calculate the direct crafting materials needed to build the given items.
Returns a hashref with:

=over

=item requirements

ArrayRef of C<< { item => $item_obj, count => N } >>

=item missing

ArrayRef of items that couldn't be resolved (not found, not craftable, etc.)

=back

=cut

sub calculate_base_requirements {
  my ($self, %args) = @_;
  my $items = $args{items} // [];
  my $max_depth = $args{max_depth} // 20;  # Prevent infinite loops

  my %total;
  my @missing;
  my $find = $self->_item_finder;
  my %seen;  # Track items being processed to detect cycles

  my $resolve;
  $resolve = sub {
    my ($name, $count, $depth) = @_;

    if ($depth > $max_depth) {
      push @missing, { item => $name, count => $count, reason => 'max_depth_exceeded' };
      return;
    }

    my $item = $find->($name);
    unless ($item) {
      push @missing, { item => $name, count => $count, reason => 'not_found' };
      return;
    }

    my $crafting = $item->components // [];

    # Base material: no crafting requirements
    if (!@$crafting) {
      $total{lc($item->name)} += $count;
      return;
    }

    # Cycle detection
    my $key = lc($item->name);
    if ($seen{$key}) {
      push @missing, { item => $name, count => $count, reason => 'cycle_detected' };
      return;
    }
    $seen{$key} = 1;

    # Recursively resolve each material
    for my $mat (@$crafting) {
      my $mat_name = $mat->{component}{name};
      my $mat_count = ($mat->{quantity} // 1) * $count;
      $resolve->($mat_name, $mat_count, $depth + 1) if $mat_name;
    }

    delete $seen{$key};
  };

  for my $req (@$items) {
    my $name = $req->{item} // $req->{name};
    my $count = $req->{count} // $req->{quantity} // 1;
    $resolve->($name, $count, 0);
  }

  # Resolve total to item objects
  my @requirements;
  for my $name (sort keys %total) {
    my $item = $find->($name);
    if ($item) {
      push @requirements, { item => $item, count => $total{$name} };
    } else {
      push @missing, { item => $name, count => $total{$name}, reason => 'base_material_not_found' };
    }
  }

  return {
    requirements => \@requirements,
    missing      => \@missing,
  };
}

=method calculate_base_requirements

    my $result = $api->calculate_base_requirements(
      items     => [{ item => 'Ferro III', count => 1 }],
      max_depth => 10,  # optional, default 20
    );

Like C<calculate_requirements> but recursively resolves all crafting
chains down to base materials (items with no crafting requirements).
Includes cycle detection and depth limiting.

=cut

# Clear internal item cache (call after items data might have changed)
sub clear_items_cache {
  my ($self) = @_;
  $self->_items_cache(undef);
}

=method clear_items_cache

    $api->clear_items_cache;

Clear the internal item lookup cache. Call this if item data may have
changed and you need fresh data for C<find_item_*> and C<calculate_*>
methods.

=cut

1;

=head1 ATTRIBUTION

This module uses the MetaForge ARC Raiders API. Please respect their terms:

  Terms of Usage

  This API contains data maintained by our team and community
  contributors. If you use this API in a public project, you must
  include attribution and a link to metaforge.app/arc-raiders so
  others know where the data comes from.

  Commercial/Paid Projects: If you plan to use this API in a paid
  app, subscription service, or any product monetized in any way,
  please contact us first via Discord.

  For (limited) support, visit our Discord.

=over

=item *

MetaForge ARC Raiders: L<https://metaforge.app/arc-raiders>

=item *

MetaForge Discord: L<https://discord.gg/8UEK9TrQDs>

=back

=cut
