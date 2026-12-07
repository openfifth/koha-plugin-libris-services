use Modern::Perl;
use Test::NoWarnings;
use Test::More tests => 16;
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

# Real jobs would be picked up by a background worker in KTD in the middle of other tests, so
# nothing here queues one: the rebuild job is exercised inside a transaction below, and what
# install does about queueing is checked by counting the call.
my $plugin_mock = Test::MockModule->new($CLASS);
$plugin_mock->mock( _queue_first_rebuild => sub { return } );

# Plugin hooks are recorded when the plugin is installed
$CLASS->new->install;
Koha::Plugins->new->InstallPlugins( { include => [$CLASS] } );

subtest 'install and upgrade queue the first rebuild' => sub {
    plan tests => 4;
    $plugin_mock->unmock('_queue_first_rebuild');
    my $queued = 0;
    $plugin_mock->mock( rebuild_enqueue => sub { $queued++; return 1 } );

    my $plugin   = $CLASS->new;
    my $settings = Koha::Plugin::Com::OpenFifth::LibrisServices::Settings->new($plugin);

    $settings->mark_index_ready(0);
    $plugin->install;
    is( $queued, 1, 'install queues a rebuild while the index is not ready' );
    $plugin->upgrade;
    is( $queued, 2, 'so does upgrade' );

    $settings->mark_index_ready(1);
    $plugin->install;
    $plugin->upgrade;
    is( $queued, 2, 'nothing is queued once the index is ready' );

    $settings->mark_index_ready(0);
    $plugin_mock->mock( rebuild_enqueue => sub { die "queue is down\n" } );
    ok( eval { $plugin->install; 1 }, 'a failure to queue does not stop the plugin installing' );

    $plugin_mock->unmock('rebuild_enqueue');
    $plugin_mock->mock( _queue_first_rebuild => sub { return } );
};

$schema->storage->txn_begin;
t::lib::Mocks::mock_preference( 'autoControlNumber', 'OFF' );

# A rebuild reads every biblio in the database. The sample data on some Koha versions holds records
# whose MARCXML has control characters, and Koha's XML parser warns about each one while it is read.
# That is noise from the data, not from the plugin (a rebuild skips such a record: see the test below),
# so it is let through quietly here, and anything else still reaches Test::NoWarnings.
my @parser_noise;

sub quietly {
    my ($code) = @_;

    # Perl does not call a __WARN__ handler from inside itself, so a plain warn here would go straight
    # to STDERR and Test::NoWarnings would never see it: pass it on to the handler that was in place
    my $outer = $SIG{__WARN__};
    local $SIG{__WARN__} = sub {
        if ( $_[0] =~ /parser error|PCDATA|invalid Char|not well-formed|Premature end/i ) {
            push @parser_noise, $_[0];
            return;
        }
        $outer ? $outer->(@_) : warn @_;
    };
    return $code->();
}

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
    return $dbh->selectall_arrayref(
        "SELECT kind, value FROM $TABLE WHERE biblionumber = ? ORDER BY kind, value",
        { Slice => {} }, $n
    );
}

subtest 'a biblio is locked before its record is read' => sub {
    plan tests => 4;

    # First in the transaction on purpose: any earlier index write takes a shared lock on every biblio
    # row it references, which the probe below would then see.
    # Every writer must take the biblio row before the index rows, and read the MARC only once
    # it holds the lock, or a rebuild and a cataloguing save can deadlock or overwrite each other
    # with an older version of the record. A second connection probes the lock from the middle.
    my ($existing) = $dbh->selectrow_array('SELECT MIN(biblionumber) FROM biblio');
    my $other = $dbh->clone;
    $other->{AutoCommit} = 1;
    $other->{PrintError} = 0;    # a lock wait timeout is what the probe is looking for
    $other->do('SET SESSION innodb_lock_wait_timeout = 1');
    my $probe = sub {
        return eval {
            $other->selectrow_array(
                'SELECT biblionumber FROM biblio WHERE biblionumber = ? FOR UPDATE', undef,
                $existing
            );
            1;
        } ? 'free' : 'locked';
    };

    is( $probe->(), 'free', 'setup: nothing holds the biblio row' );

    my ( %seen, @order );
    my $index    = Test::MockModule->new($INDEX);
    my $original = $INDEX->can('rows_for_biblio');
    $index->mock(
        rows_for_biblio => sub {
            $seen{when_reading} = $probe->();
            push @order, 'read';
            return $original->(@_);
        }
    );
    my $replace = $INDEX->can('replace_for_biblio');
    $index->mock(
        replace_for_biblio => sub {
            $seen{when_writing} = $probe->();
            push @order, 'write';
            return $replace->(@_);
        }
    );

    $INDEX->reindex_biblio($existing);
    is( $seen{when_reading}, 'locked', 'the biblio row is locked while the record is read' );
    is( $seen{when_writing}, 'locked', 'and while the rows are written' );
    is_deeply( \@order, [ 'read', 'write' ], 'the record is read, then the rows are written' );
    $other->disconnect;
};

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
    is( $INDEX->find( { bibid => '7771001' } ),                    $A, 'found by bibid' );
    is( $INDEX->find( { isbn  => '9780306406157' } ),              $A, 'found by ISBN-13' );
    is( $INDEX->find( { isbn  => '0-306-40615-2' } ),              $A, 'found by hyphenated ISBN-10' );
    is( $INDEX->find( { issn  => '12345679' } ),                   $A, 'found by ISSN without hyphen' );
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
    ModBiblio(
        record( f001 => '7771002', f003 => 'SELIBR', f020 => ['0-306-40615-2'], f022 => ['1234-5679'] ), $A,
        ''
    );
    is( $INDEX->find( { bibid => '7771001' } ),   undef,   'old bibid is gone' );
    is( $INDEX->find( { bibid => '7771002' } ),   $A,      'new bibid is found' );
    is( scalar @{ rows_for($A) },                 $before, 'no duplicate rows' );
    is( $INDEX->find( { isbn => '0306406152' } ), $A,      'unchanged identifiers still found' );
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
    is( $INDEX->find( {} ),                                             undef,   'no parameters finds nothing' );
};

subtest 'a record with malformed MARCXML does not stop a rebuild' => sub {
    plan tests => 7;
    my $bad = add( f001 => '7771099', f003 => 'SELIBR' );
    my $xml = qq{<record xmlns="http://www.loc.gov/MARC21/slim"><leader>00000nam a2200000 a 4500</leader>}
        . qq{<controlfield tag="001">00\x1F7771099</controlfield></record>};
    $dbh->do( 'UPDATE biblio_metadata SET metadata = ? WHERE biblionumber = ?', undef, $xml, $bad );

    $dbh->do("DELETE FROM $TABLE");
    my $result = quietly( sub { $INDEX->rebuild_all } );
    is_deeply( $result->{failed}, [], 'the rebuild completes without reporting a failure' );
    is_deeply(
        $dbh->selectall_arrayref( "SELECT kind, value FROM $TABLE WHERE biblionumber = ?", undef, $bad ), [],
        'the malformed record has no rows'
    );
    is( $INDEX->find( { bibid => '7771099' } ), undef, 'and cannot be found' );
    is( $INDEX->find( { bibid => '7771002' } ), $A,    'while the other records were indexed' );
    ok( $result->{indexed} > 1, 'a catalogue-sized count was indexed' );

    # The helper that lets the parser's noise through must let nothing else through. These are the
    # messages the 26.05 sample data produced in CI, and an unrelated warning.
    @parser_noise = ();
    quietly( sub { warn ":9: parser error : PCDATA invalid Char value 31\n" } );
    is( scalar @parser_noise, 1, 'a parser warning is swallowed, and noted' );
    my @through;
    {
        local $SIG{__WARN__} = sub { push @through, @_ };
        quietly( sub { warn "something else went wrong\n" } );
    }
    is_deeply( \@through, ["something else went wrong\n"], 'any other warning still reaches the test' );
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
        quietly(
            sub {
                $INDEX->rebuild_all( sub { push @calls, [@_] } );
            }
        );
    }
    is( $INDEX->find( { bibid => '7771002' } ), $A, 'rows restored' );
    ok( scalar @calls > 1, 'progress reported per batch' );
    my @done = map { $_->[0] } @calls;
    is_deeply( \@done, [ sort { $a <=> $b } @done ], 'progress only increases' );
    is( $calls[-1][0], $calls[-1][1], 'the last call reports everything done' );
    ok( $settings->index_ready, 'index marked ready' );
};

subtest 'a rebuild survives lock conflicts and bad records' => sub {
    plan tests => 9;
    my $original = $INDEX->can('replace_for_biblio');
    my ( %attempts, %always_fail );

    my $index = Test::MockModule->new($INDEX);
    $index->mock(
        replace_for_biblio => sub {
            my ( $class, $n, $rows ) = @_;
            $attempts{$n}++;
            die "DBI Exception: Deadlock found when trying to get lock; try restarting transaction\n"
                if $always_fail{$n} || ( $n == $A && $attempts{$n} == 1 );
            return $original->( $class, $n, $rows );
        }
    );

    my @logged;
    my $logger = Test::MockModule->new('Koha::Logger');
    $logger->mock( get => sub { return bless {}, 'LibrisTestLogger' } );
    no warnings 'once';
    local *LibrisTestLogger::AUTOLOAD =
        sub { our $AUTOLOAD; push @logged, $AUTOLOAD if $AUTOLOAD =~ /::(error|warn)$/; return };
    local *LibrisTestLogger::DESTROY = sub { };

    $dbh->do("DELETE FROM $TABLE");
    my $result = quietly( sub { $INDEX->rebuild_all } );
    is( $INDEX->find( { bibid => '7771002' } ), $A, 'a record that hit a deadlock once is retried and indexed' );
    is( $attempts{$A},                          2,  'after one retry' );
    is_deeply( $result->{failed}, [], 'nothing is reported as failed' );
    ok( $result->{indexed} > 1, 'and the whole catalogue was indexed' );

    my ($other) = grep { $_ != $A }
        @{ $dbh->selectcol_arrayref('SELECT biblionumber FROM biblio ORDER BY biblionumber LIMIT 5') };
    %attempts    = ();
    %always_fail = ( $other => 1 );
    @logged      = ();
    $dbh->do("DELETE FROM $TABLE");
    $result = quietly( sub { $INDEX->rebuild_all } );
    is_deeply( $result->{failed}, [$other], 'a record that keeps failing is reported' );
    is( $attempts{$other},                      3,  'after three attempts' );
    is( $INDEX->find( { bibid => '7771002' } ), $A, 'and the others were still indexed' );
    ok( scalar @logged, 'the failure was logged' );
    ok(
        Koha::Plugin::Com::OpenFifth::LibrisServices::Settings->new( $CLASS->new )->index_ready,
        'the index is still marked ready'
    );
};

subtest 'a rebuild that indexes nothing does not mark the index ready' => sub {
    plan tests => 6;
    my $settings = Koha::Plugin::Com::OpenFifth::LibrisServices::Settings->new( $CLASS->new );
    my $index    = Test::MockModule->new($INDEX);
    $index->mock( replace_for_biblio => sub { die "the table is gone\n" } );
    my $logger = Test::MockModule->new('Koha::Logger');
    $logger->mock( get => sub { return bless {}, 'LibrisTestLogger' } );
    no warnings 'once';
    local *LibrisTestLogger::AUTOLOAD = sub { return };
    local *LibrisTestLogger::DESTROY  = sub { };

    $settings->mark_index_ready(0);
    my $result = quietly( sub { $INDEX->rebuild_all } );
    is( $result->{indexed}, 0, 'nothing was indexed' );
    ok( scalar @{ $result->{failed} } > 1, 'every biblio is reported failed' );
    ok(
        !$settings->index_ready,
        'so the index is not marked ready: requests keep answering 503, not 404 for everything'
    );

    $settings->mark_index_ready(1);
    quietly( sub { $INDEX->rebuild_all } );
    ok( $settings->index_ready, 'an index that was ready stays ready after a failed rebuild' );

    my $plugin = $CLASS->new;
    my $id     = $plugin->rebuild_enqueue;
    $settings->mark_index_ready(0);
    quietly( sub { Koha::BackgroundJobs->find($id)->process( { job_id => $id } ) } );
    my $job = Koha::BackgroundJobs->find($id);
    is( $job->status, 'failed', 'the job is marked failed' );
    ok( $job->decoded_data->{failed_count} > 1, 'and says how many biblios failed' );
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
    quietly( sub { $job->process( { job_id => $id } ) } );
    $job = Koha::BackgroundJobs->find($id);
    is( $job->status,                           'finished', 'processing finishes the job' );
    is( $INDEX->find( { bibid => '7771002' } ), $A,         'the index was rebuilt' );
    ok( $settings->index_ready, 'and marked ready' );
    isnt( $plugin->rebuild_enqueue, $id, 'a finished job no longer blocks a new one' );
};

subtest 'a dead job does not block rebuilds for ever' => sub {
    plan tests => 3;
    Koha::BackgroundJobs->search( { type => 'plugin_librisservices_rebuild' } )->delete;
    my $plugin = $CLASS->new;
    my $id     = $plugin->rebuild_enqueue;

    # A worker restarted mid-rebuild leaves its job in 'started' for good
    Koha::BackgroundJobs->find($id)->set( { status => 'started', started_on => \"NOW() - INTERVAL 2 DAY" } )->store;
    my $next = $plugin->rebuild_enqueue;
    isnt( $next, $id, 'a job started two days ago is not waited for' );

    Koha::BackgroundJobs->find($next)->set( { status => 'started', started_on => \'NOW()' } )->store;
    is( $plugin->rebuild_enqueue, $next, 'one that started just now is' );
    Koha::BackgroundJobs->find($next)->set( { status => 'new', started_on => undef } )->store;
    is( $plugin->rebuild_enqueue, $next, 'and so is one still waiting to start' );
};

subtest 'a failure in the index never aborts cataloguing' => sub {
    plan tests => 2;
    my @logged;
    my $logger = Test::MockModule->new('Koha::Logger');
    $logger->mock( get => sub { return bless {}, 'LibrisTestLogger' } );
    no warnings 'once';
    local *LibrisTestLogger::AUTOLOAD =
        sub { our $AUTOLOAD; push @logged, $AUTOLOAD if $AUTOLOAD =~ /::(error|warn)$/; return };
    local *LibrisTestLogger::DESTROY = sub { };

    my $index = Test::MockModule->new($INDEX);
    $index->mock( replace_for_biblio => sub { die "index is broken\n" } );
    my $n = eval { add( f001 => '7771020', f003 => 'SELIBR' ) };
    ok( $n,             'the biblio was still created' );
    ok( scalar @logged, 'and the failure was logged' );
};

$schema->storage->txn_rollback;
