use Modern::Perl;
use Test::NoWarnings;
use Test::More tests => 11;
use Test::MockModule;

use t::lib::Mocks;

BEGIN {
    t::lib::Mocks::mock_config( 'enable_plugins', 1 );
    unshift @INC, $ENV{KOHA_PLUGIN_DIR} // '.';
}

use C4::Biblio qw( AddBiblio ModBiblio DelBiblio );
use C4::Context;
use Koha::BackgroundJobs;
use Koha::Database;
use MARC::Record;
use MARC::Field;

use Koha::Plugin::Com::OpenFifth::LibrisServices;
use Koha::Plugin::Com::OpenFifth::LibrisServices::Index;
use Koha::Plugin::Com::OpenFifth::LibrisServices::Settings;

my $CLASS  = 'Koha::Plugin::Com::OpenFifth::LibrisServices';
my $INDEX  = 'Koha::Plugin::Com::OpenFifth::LibrisServices::Index';
my $schema = Koha::Database->new->schema;
my $dbh    = C4::Context->dbh;
my $TABLE  = $INDEX->table_name;

# Plugin hooks are recorded when the plugin is installed
$CLASS->new->install;
Koha::Plugins->new->InstallPlugins( { include => [$CLASS] } );

# install and upgrade run DDL, which commits, so this happens before the transaction opens
subtest 'install queues the first rebuild' => sub {
    plan tests => 5;
    my $pending = sub {
        Koha::BackgroundJobs->search( { type => 'plugin_librisservices_rebuild', status => [ 'new', 'started' ] } )->count;
    };
    my $plugin   = $CLASS->new;
    my $settings = Koha::Plugin::Com::OpenFifth::LibrisServices::Settings->new($plugin);
    Koha::BackgroundJobs->search( { type => 'plugin_librisservices_rebuild' } )->delete;

    $settings->mark_index_ready(0);
    $plugin->install;
    is( $pending->(), 1, 'install queues a rebuild while the index is not ready' );
    $plugin->upgrade;
    is( $pending->(), 1, 'upgrade does not queue a second one' );

    Koha::BackgroundJobs->search( { type => 'plugin_librisservices_rebuild' } )->delete;
    $plugin->upgrade;
    is( $pending->(), 1, 'upgrade queues one when none is pending and the index is not ready' );

    Koha::BackgroundJobs->search( { type => 'plugin_librisservices_rebuild' } )->delete;
    $settings->mark_index_ready(1);
    $plugin->install;
    is( $pending->(), 0, 'nothing is queued once the index is ready' );
    $settings->mark_index_ready(0);
    $plugin->install;
    ok( $pending->(), 'and again when it is not' );
};

$schema->storage->txn_begin;
t::lib::Mocks::mock_preference( 'autoControlNumber', 'OFF' );

sub record {
    my (%o) = @_;
    my $r = MARC::Record->new;
    $r->leader('00000nam a22000007a 4500');
    $r->append_fields( MARC::Field->new( '001', $o{f001} ) ) if defined $o{f001};
    $r->append_fields( MARC::Field->new( '003', $o{f003} ) ) if defined $o{f003};
    $r->append_fields( MARC::Field->new( '020', ' ', ' ', a => $_ ) ) for @{ $o{f020} // [] };
    $r->append_fields( MARC::Field->new( '022', ' ', ' ', a => $_ ) ) for @{ $o{f022} // [] };
    $r->append_fields( MARC::Field->new( '245', '0', '0', a => 'Hook test' ) );
    return $r;
}

sub add { my ($n) = AddBiblio( record(@_), '' ); return $n }

sub rows_for {
    my ($n) = @_;
    return $dbh->selectall_arrayref( "SELECT kind, value FROM $TABLE WHERE biblionumber = ? ORDER BY kind, value", { Slice => {} }, $n );
}

my $A;

subtest 'create indexes the record' => sub {
    plan tests => 6;
    $A = add( f001 => '7771001', f003 => 'SELIBR', f020 => ['0-306-40615-2'], f022 => ['1234-5679'] );
    is_deeply(
        rows_for($A),
        [
            { kind => 'bibid', value => '7771001' },
            { kind => 'isbn',  value => '0306406152' },
            { kind => 'isbn',  value => '9780306406157' },
            { kind => 'issn',  value => '1234-5679' },
            { kind => 'issn',  value => '12345679' },
        ],
        'rows written by after_biblio_action'
    );
    is( $INDEX->find( { bibid => '7771001' } ),                 $A, 'found by bibid' );
    is( $INDEX->find( { isbn  => '9780306406157' } ),           $A, 'found by ISBN-13' );
    is( $INDEX->find( { isbn  => '0-306-40615-2' } ),           $A, 'found by hyphenated ISBN-10' );
    is( $INDEX->find( { issn  => '12345679' } ),                $A, 'found by ISSN without hyphen' );
    is( $INDEX->find( { bibid => '7771001', isbn => 'nothing' } ), $A, 'extra unmatched parameters do not matter' );
};

subtest 'libris_99 and foreign 003' => sub {
    plan tests => 4;
    my $l = add( f001 => '7771005', f003 => 'LIBRIS' );
    is( $INDEX->find( { libris_99 => '7771005' } ), $l,    'LIBRIS 001 is found as libris_99' );
    is( $INDEX->find( { bibid     => '7771005' } ), undef, 'and not as bibid' );
    my $o = add( f001 => '7771006', f003 => 'OCoLC' );
    is_deeply( rows_for($o), [], 'a foreign 003 gives no rows' );
    is( $INDEX->find( { bibid => '7771006' } ), undef, 'and cannot be found' );
};

subtest 'modify replaces the rows' => sub {
    plan tests => 4;
    my $before = scalar @{ rows_for($A) };
    ModBiblio( record( f001 => '7771002', f003 => 'SELIBR', f020 => ['0-306-40615-2'], f022 => ['1234-5679'] ), $A, '' );
    is( $INDEX->find( { bibid => '7771001' } ), undef, 'old bibid is gone' );
    is( $INDEX->find( { bibid => '7771002' } ), $A,    'new bibid is found' );
    is( scalar @{ rows_for($A) }, $before, 'no duplicate rows' );
    is( $INDEX->find( { isbn => '0306406152' } ), $A, 'unchanged identifiers still found' );
};

subtest 'delete removes the rows' => sub {
    plan tests => 2;
    my $d = add( f001 => '7771003', f003 => 'SELIBR' );
    is( $INDEX->find( { bibid => '7771003' } ), $d, 'indexed' );
    DelBiblio($d);
    is_deeply( rows_for($d), [], 'rows removed' );
};

subtest 'shared ISBN gives the lowest biblionumber' => sub {
    plan tests => 3;
    my $first  = add( f020 => ['9780804429573'] );
    my $second = add( f020 => ['080442957X'] );
    ok( $first < $second, 'setup: ascending numbers' );
    is( $INDEX->find( { isbn => '9780804429573' } ), $first, 'the lowest wins' );
    is( $INDEX->find( { isbn => '080442957X' } ),    $first, 'whichever form is asked for' );
};

subtest 'priority bibid, libris_99, isbn, issn' => sub {
    plan tests => 4;
    my $byid   = add( f001 => '7771010', f003 => 'SELIBR' );
    my $byisbn = add( f020 => ['9781503280786'] );
    is( $INDEX->find( { bibid => '7771010', isbn => '9781503280786' } ), $byid,   'bibid beats isbn' );
    is( $INDEX->find( { bibid => 'nomatch', isbn => '9781503280786' } ), $byisbn, 'falls through to isbn' );
    my $byissn = add( f022 => ['2049-3630'] );
    is( $INDEX->find( { isbn => 'nomatch1234', issn => '2049-3630' } ), $byissn, 'falls through to issn' );
    is( $INDEX->find( {} ), undef, 'no parameters finds nothing' );
};

subtest 'rebuild_all' => sub {
    plan tests => 6;
    my $settings = Koha::Plugin::Com::OpenFifth::LibrisServices::Settings->new( $CLASS->new );
    $settings->mark_index_ready(0);
    $dbh->do("DELETE FROM $TABLE");
    is( $INDEX->find( { bibid => '7771002' } ), undef, 'setup: index emptied' );

    my @calls;
    {
        local $Koha::Plugin::Com::OpenFifth::LibrisServices::Index::BATCH_SIZE = 2;
        $INDEX->rebuild_all( sub { push @calls, [@_] } );
    }
    is( $INDEX->find( { bibid => '7771002' } ), $A, 'rows restored' );
    ok( scalar @calls > 1, 'progress reported per batch' );
    my @done = map { $_->[0] } @calls;
    is_deeply( \@done, [ sort { $a <=> $b } @done ], 'progress only increases' );
    is( $calls[-1][0], $calls[-1][1], 'the last call reports everything done' );
    ok( $settings->index_ready, 'index marked ready' );
};

subtest 'rebuild job' => sub {
    plan tests => 7;
    my $plugin = $CLASS->new;
    my $id     = $plugin->rebuild_enqueue;
    ok( $id, 'a job is enqueued' );
    is( $plugin->rebuild_enqueue, $id, 'a second request while one is pending reuses it' );
    my $job = Koha::BackgroundJobs->find($id);
    is( $job->type, 'plugin_librisservices_rebuild', 'job type is the plugin task key' );

    my $settings = Koha::Plugin::Com::OpenFifth::LibrisServices::Settings->new($plugin);
    $settings->mark_index_ready(0);
    $dbh->do("DELETE FROM $TABLE");
    $job->process( { job_id => $id } );
    $job = Koha::BackgroundJobs->find($id);
    is( $job->status, 'finished', 'processing finishes the job' );
    is( $INDEX->find( { bibid => '7771002' } ), $A, 'the index was rebuilt' );
    ok( $settings->index_ready, 'and marked ready' );
    isnt( $plugin->rebuild_enqueue, $id, 'a finished job no longer blocks a new one' );
};

subtest 'a failure in the index never aborts cataloguing' => sub {
    plan tests => 2;
    my @logged;
    my $logger = Test::MockModule->new('Koha::Logger');
    $logger->mock( get => sub { return bless {}, 'LibrisTestLogger' } );
    no warnings 'once';
    local *LibrisTestLogger::AUTOLOAD = sub { our $AUTOLOAD; push @logged, $AUTOLOAD if $AUTOLOAD =~ /::(error|warn)$/; return };
    local *LibrisTestLogger::DESTROY  = sub { };

    my $index = Test::MockModule->new($INDEX);
    $index->mock( replace_for_biblio => sub { die "index is broken\n" } );
    my $n = eval { add( f001 => '7771020', f003 => 'SELIBR' ) };
    ok( $n, 'the biblio was still created' );
    ok( scalar @logged, 'and the failure was logged' );
};

$schema->storage->txn_rollback;
