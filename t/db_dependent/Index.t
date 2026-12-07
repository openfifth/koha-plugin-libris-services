use Modern::Perl;
use Test::NoWarnings;
use Test::More tests => 8;

use Test::MockModule;

use t::lib::Mocks;
use t::lib::TestBuilder;

BEGIN {
    t::lib::Mocks::mock_config( 'enable_plugins', 1 );
    unshift @INC, $ENV{KOHA_PLUGIN_DIR} // '.';
}

use C4::Context;
use Koha::Biblios;
use Koha::Database;

use Koha::Plugin::Com::OpenFifth::LibrisServices;
use Koha::Plugin::Com::OpenFifth::LibrisServices::Index;
use Koha::Plugin::Com::OpenFifth::LibrisServices::Settings;

my $CLASS   = 'Koha::Plugin::Com::OpenFifth::LibrisServices';
my $INDEX   = 'Koha::Plugin::Com::OpenFifth::LibrisServices::Index';
my $schema  = Koha::Database->new->schema;
my $builder = t::lib::TestBuilder->new;
my $dbh     = C4::Context->dbh;
my $TABLE   = 'koha_plugin_com_openfifth_librisservices_ids';

sub fresh_plugin {
    $schema->resultset('PluginData')->search( { plugin_class => $CLASS } )->delete;
    return $CLASS->new;
}

# install queues the first rebuild, and a background worker in KTD would pick a real job up in the
# middle of the next test. What queueing does is tested in IndexHooks.t, with the call counted.
my $queue_mock = Test::MockModule->new($CLASS);
$queue_mock->mock( _queue_first_rebuild => sub { return } );

# DDL is not transactional, so install happens before the transaction opens
$dbh->do("DROP TABLE IF EXISTS $TABLE");
my $plugin = fresh_plugin();
ok( $plugin->install, 'install succeeds' );

subtest 'table' => sub {
    plan tests => 5;
    is( $INDEX->table_name, $TABLE, 'table name' );
    my ( undef, $create ) = $dbh->selectrow_array("SHOW CREATE TABLE $TABLE");
    like(
        $create, qr/FOREIGN KEY \(`biblionumber`\) REFERENCES `biblio` \(`biblionumber`\) ON DELETE CASCADE/,
        'foreign key cascades'
    );
    like( $create, qr/KEY `[^`]*` \(`kind`,`value`\)/,                           'indexed on (kind, value)' );
    like( $create, qr/`kind` enum\('bibid','libris99','isbn','issn'\) NOT NULL/, 'kind enum' );
    ok( $plugin->install, 'install is idempotent' );
};

subtest 'creating a table that exists is not DDL' => sub {
    plan tests => 2;

    # CREATE TABLE commits the open transaction even when the table exists, and
    # Koha creates the plugin (and so runs install) wherever it is first loaded.
    my $count = sub {
        ( $dbh->selectrow_array(q{SELECT COUNT(*) FROM plugin_data WHERE plugin_class = 'Libris::Test::Marker'}) )[0];
    };
    $schema->storage->txn_begin;
    $dbh->do(
        q{INSERT INTO plugin_data (plugin_class, plugin_key, plugin_value) VALUES ('Libris::Test::Marker', 'k', 'v')});
    $INDEX->create_table;
    $schema->storage->txn_rollback;
    is( $count->(), 0, 'what was written before is still rolled back' );
    $dbh->do(q{DELETE FROM plugin_data WHERE plugin_class = 'Libris::Test::Marker'});
    ok( $INDEX->create_table, 'and it still reports success' );
};

$schema->storage->txn_begin;

subtest 'replace_for_biblio' => sub {
    plan tests => 4;
    my $biblio = $builder->build_sample_biblio;
    my $n      = $biblio->biblionumber;
    my $before = $INDEX->count;

    $INDEX->replace_for_biblio( $n, [ { kind => 'bibid', value => 'A1' }, { kind => 'isbn', value => '123' } ] );
    is( $INDEX->count, $before + 2, 'two rows added' );

    $INDEX->replace_for_biblio( $n, [ { kind => 'issn', value => '1234-5679' } ] );
    is( $INDEX->count, $before + 1, 'second call replaces the first set' );
    my $rows = $dbh->selectall_arrayref( "SELECT kind, value FROM $TABLE WHERE biblionumber = ?", { Slice => {} }, $n );
    is_deeply( $rows, [ { kind => 'issn', value => '1234-5679' } ], 'only the second set remains' );

    $INDEX->replace_for_biblio( $n, [] );
    is( $INDEX->count, $before, 'an empty set clears the biblio' );
};

subtest 'cascade and delete_for_biblio' => sub {
    plan tests => 3;
    my $biblio = $builder->build_sample_biblio;
    my $n      = $biblio->biblionumber;
    $INDEX->replace_for_biblio( $n, [ { kind => 'bibid', value => 'Z9' } ] );
    my $with = $INDEX->count;
    $INDEX->delete_for_biblio($n);
    is( $INDEX->count, $with - 1, 'delete_for_biblio removes the rows' );

    $INDEX->replace_for_biblio( $n, [ { kind => 'bibid', value => 'Z9' } ] );
    $biblio->delete;
    is( $INDEX->count, $with - 1, 'deleting the biblio removes its rows through the foreign key' );
    is(
        $dbh->selectrow_array( "SELECT COUNT(*) FROM $TABLE WHERE biblionumber = ?", undef, $n ), 0,
        'none left for it'
    );
};

subtest 'settings' => sub {
    plan tests => 9;
    my $s = Koha::Plugin::Com::OpenFifth::LibrisServices::Settings->new( fresh_plugin() );
    ok( !$s->include_hidden,    'include_hidden defaults to false' );
    ok( !$s->include_withdrawn, 'include_withdrawn defaults to false' );
    ok( !$s->index_ready,       'index_ready defaults to false' );

    $s->set( include_hidden => 1, include_withdrawn => 0 );
    my $again = Koha::Plugin::Com::OpenFifth::LibrisServices::Settings->new( $CLASS->new );
    ok( $again->include_hidden,     'include_hidden round-trips' );
    ok( !$again->include_withdrawn, 'include_withdrawn round-trips' );

    $s->set( include_hidden => 0, include_withdrawn => 1 );
    ok( !$again->include_hidden,   'include_hidden can be cleared' );
    ok( $again->include_withdrawn, 'include_withdrawn can be set' );

    $s->mark_index_ready(1);
    ok( $again->index_ready, 'index_ready is stored' );
    $s->mark_index_ready(0);
    ok( !$again->index_ready, 'index_ready can be cleared' );
};

$schema->storage->txn_rollback;

subtest 'uninstall' => sub {
    plan tests => 2;
    ok( $plugin->uninstall, 'uninstall succeeds' );
    my ($found) = $dbh->selectrow_array(
        'SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name = ?', undef,
        $TABLE
    );
    is( $found, 0, 'table is dropped' );
    $plugin->install;    # leave the instance usable for the other tests
};
