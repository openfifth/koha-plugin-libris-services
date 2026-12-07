use Modern::Perl;
use Test::NoWarnings;
use Test::More tests => 7;
use Test::MockModule;

use t::lib::Mocks;

BEGIN {
    t::lib::Mocks::mock_config( 'enable_plugins', 1 );
    unshift @INC, $ENV{KOHA_PLUGIN_DIR} // '.';
}

use CGI;
use Koha::BackgroundJobs;
use Koha::Database;
use Koha::Plugin::Com::OpenFifth::LibrisServices;
use Koha::Plugin::Com::OpenFifth::LibrisServices::Index;
use Koha::Plugin::Com::OpenFifth::LibrisServices::Settings;

my $CLASS  = 'Koha::Plugin::Com::OpenFifth::LibrisServices';
my $schema = Koha::Database->new->schema;

# No transaction here: rendering a plugin template makes Koha switch the database handle to
# autocommit, so a rollback would be ineffective. The test cleans up after itself instead.
$CLASS->new->install;

sub fresh_plugin {
    $schema->resultset('PluginData')->search( { plugin_class => $CLASS } )->delete;

    # With no stored data Koha treats the plugin as not installed yet, so new() installs it,
    # which queues the first rebuild. Start every test from no jobs.
    my $plugin = $CLASS->new;
    Koha::BackgroundJobs->search( { type => 'plugin_librisservices_rebuild' } )->delete;
    return $plugin;
}

# Runs configure with the given form, returns the HTML it would print
sub page {
    my ( $plugin, $form ) = @_;
    my $html;
    my $mock = Test::MockModule->new($CLASS);
    $mock->mock( output_html => sub { $html = $_[1]; return } );
    $plugin->{cgi} = CGI->new( $form // '' );
    $plugin->configure( {} );
    return $html;
}

sub pending { Koha::BackgroundJobs->search( { type => 'plugin_librisservices_rebuild', status => [ 'new', 'started' ] } )->count }

subtest 'the page' => sub {
    plan tests => 9;
    my $p    = fresh_plugin();
    my $html = page($p);
    like( $html, qr/name="include_hidden"/,    'hidden-items checkbox' );
    like( $html, qr/name="include_withdrawn"/, 'withdrawn-items checkbox' );
    unlike( $html, qr/name="include_hidden"[^>]*checked/, 'off by default' );
    like( $html, qr/name="cud-rebuild"/, 'rebuild button' );
    like( $html, qr{RewriteRule \^/loan-status\$ /api/v1/contrib/librisservices/loan-status \[PT,QSA\]},       'rewrite line for loan-status' );
    like( $html, qr{RewriteRule \^/redirect-bibitem\$ /api/v1/contrib/librisservices/redirect-bibitem \[PT,QSA\]}, 'rewrite line for redirect-bibitem' );
    like( $html, qr{RewriteRule \^/redirect-reserve\$ /api/v1/contrib/librisservices/redirect-reserve \[PT,QSA\]}, 'rewrite line for redirect-reserve' );
    like( $html, qr/name="csrf_token"/, 'forms carry the CSRF token' );
    like( $html, qr/not been built|not ready/i, 'says the index is not ready yet' );
};

subtest 'saving the item filters' => sub {
    plan tests => 6;
    my $p = fresh_plugin();
    my $s = Koha::Plugin::Com::OpenFifth::LibrisServices::Settings->new($p);

    my $html = page( $p, 'cud-save=1&include_hidden=1&include_withdrawn=1' );
    ok( $s->include_hidden && $s->include_withdrawn, 'both ticked stores both' );
    like( $html, qr/name="include_hidden"[^>]*checked/, 'and the page shows them ticked' );
    like( $html, qr/saved/i, 'and confirms' );

    page( $p, 'cud-save=1' );
    ok( !$s->include_hidden && !$s->include_withdrawn, 'neither ticked stores both off' );

    page( $p, 'cud-save=1&include_withdrawn=1' );
    ok( !$s->include_hidden, 'one at a time: hidden off' );
    ok( $s->include_withdrawn, 'one at a time: withdrawn on' );
};

subtest 'a page view saves nothing' => sub {
    plan tests => 2;
    my $p = fresh_plugin();
    my $s = Koha::Plugin::Com::OpenFifth::LibrisServices::Settings->new($p);
    $s->set( include_hidden => 1, include_withdrawn => 1 );
    page( $p, '' );
    ok( $s->include_hidden && $s->include_withdrawn, 'settings untouched by a GET' );
    is( pending(), 0, 'and no job queued' );
};

subtest 'the rebuild button' => sub {
    plan tests => 4;
    my $p = fresh_plugin();
    is( pending(), 0, 'setup: nothing pending' );
    my $html = page( $p, 'cud-rebuild=1' );
    is( pending(), 1, 'one job queued' );
    like( $html, qr{/cgi-bin/koha/admin/background_jobs\.pl\?op=view&(?:amp;)?id=\d+}, 'with a link to it' );
    page( $p, 'cud-rebuild=1' );
    is( pending(), 1, 'a second press reuses the pending job' );
};

subtest 'the indexed count and readiness' => sub {
    plan tests => 3;
    my $p = fresh_plugin();
    my $s = Koha::Plugin::Com::OpenFifth::LibrisServices::Settings->new($p);
    $s->mark_index_ready(1);
    my $n    = Koha::Plugin::Com::OpenFifth::LibrisServices::Index->count;
    my $html = page($p);
    like( $html, qr/\b\Q$n\E\b/, 'shows the number of indexed rows' );
    unlike( $html, qr/not been built|not ready/i, 'no warning once ready' );
    $s->mark_index_ready(0);
    like( page($p), qr/not been built|not ready/i, 'warns again when not ready' );
};

subtest 'metadata' => sub {
    plan tests => 3;
    my $p = fresh_plugin();
    is( $p->api_namespace, 'librisservices', 'api namespace' );
    is( $p->get_metadata->{namespace}, 'librisservices', 'metadata namespace' );
    is_deeply( [ sort keys %{ $p->background_tasks } ], ['rebuild'], 'background task registered' );
};

# Leave the settings and jobs as a fresh install would have them
$schema->resultset('PluginData')->search( { plugin_class => $CLASS } )->delete;
Koha::BackgroundJobs->search( { type => 'plugin_librisservices_rebuild' } )->delete;
