use Modern::Perl;
use Test::NoWarnings;
use Test::More tests => 8;
use Test::MockModule;

use t::lib::Mocks;

BEGIN {
    t::lib::Mocks::mock_config( 'enable_plugins', 1 );
    unshift @INC, $ENV{KOHA_PLUGIN_DIR} // '.';
}

use utf8;
use CGI;
use C4::Languages;
use Koha::Database;
use Koha::Plugin::Com::OpenFifth::LibrisServices;
use Koha::Plugin::Com::OpenFifth::LibrisServices::I18N;
use Koha::Plugin::Com::OpenFifth::LibrisServices::Index;
use Koha::Plugin::Com::OpenFifth::LibrisServices::Settings;

for my $handle ( Test::More->builder->output, Test::More->builder->failure_output, Test::More->builder->todo_output ) {
    binmode $handle, ':encoding(UTF-8)';
}

my $CLASS  = 'Koha::Plugin::Com::OpenFifth::LibrisServices';
my $schema = Koha::Database->new->schema;

# A background worker in KTD would pick a real job up in the middle of the next test, so no
# real job is queued here: queueing is counted, and the job itself is tested in IndexHooks.t.
my $queued = 0;
my $html;
my $plugin_mock = Test::MockModule->new($CLASS);
$plugin_mock->mock( _queue_first_rebuild => sub { return } );
$plugin_mock->mock( rebuild_enqueue      => sub { $queued++;     return 4242 } );
$plugin_mock->mock( output_html          => sub { $html = $_[1]; return } );

# No transaction here: rendering a plugin template makes Koha switch the database handle to
# autocommit, so a rollback would be ineffective. The test cleans up after itself instead.
$CLASS->new->install;

sub fresh_plugin {
    $schema->resultset('PluginData')->search( { plugin_class => $CLASS } )->delete;

    $queued = 0;
    return $CLASS->new;
}

# Runs configure with the given form, returns the HTML it would print
sub page {
    my ( $plugin, $form ) = @_;
    $html = undef;
    $plugin->{cgi} = CGI->new( $form // '' );
    $plugin->configure( {} );
    return $html;
}

subtest 'the page' => sub {
    plan tests => 9;
    my $p    = fresh_plugin();
    my $html = page($p);
    like( $html, qr/name="include_hidden"/,    'hidden-items checkbox' );
    like( $html, qr/name="include_withdrawn"/, 'withdrawn-items checkbox' );
    unlike( $html, qr/name="include_hidden"[^>]*checked/, 'off by default' );
    like( $html, qr/name="cud-rebuild"/, 'rebuild button' );
    like(
        $html, qr{RewriteRule \^/loan-status\$ /api/v1/contrib/librisservices/loan-status \[PT,QSA\]},
        'rewrite line for loan-status'
    );
    like(
        $html, qr{RewriteRule \^/redirect-bibitem\$ /api/v1/contrib/librisservices/redirect-bibitem \[PT,QSA\]},
        'rewrite line for redirect-bibitem'
    );
    like(
        $html, qr{RewriteRule \^/redirect-reserve\$ /api/v1/contrib/librisservices/redirect-reserve \[PT,QSA\]},
        'rewrite line for redirect-reserve'
    );
    like( $html, qr/name="csrf_token"/,         'forms carry the CSRF token' );
    like( $html, qr/not been built|not ready/i, 'says the index is not ready yet' );
};

subtest 'saving the item filters' => sub {
    plan tests => 6;
    my $p = fresh_plugin();
    my $s = Koha::Plugin::Com::OpenFifth::LibrisServices::Settings->new($p);

    my $html = page( $p, 'cud-save=1&include_hidden=1&include_withdrawn=1' );
    ok( $s->include_hidden && $s->include_withdrawn, 'both ticked stores both' );
    like( $html, qr/name="include_hidden"[^>]*checked/, 'and the page shows them ticked' );
    like( $html, qr/saved/i,                            'and confirms' );

    page( $p, 'cud-save=1' );
    ok( !$s->include_hidden && !$s->include_withdrawn, 'neither ticked stores both off' );

    page( $p, 'cud-save=1&include_withdrawn=1' );
    ok( !$s->include_hidden,   'one at a time: hidden off' );
    ok( $s->include_withdrawn, 'one at a time: withdrawn on' );
};

subtest 'a page view saves nothing' => sub {
    plan tests => 2;
    my $p = fresh_plugin();
    my $s = Koha::Plugin::Com::OpenFifth::LibrisServices::Settings->new($p);
    $s->set( include_hidden => 1, include_withdrawn => 1 );
    page( $p, '' );
    ok( $s->include_hidden && $s->include_withdrawn, 'settings untouched by a GET' );
    is( $queued, 0, 'and no job queued' );
};

subtest 'the rebuild button' => sub {
    plan tests => 4;
    my $p = fresh_plugin();
    is( $queued, 0, 'setup: nothing queued' );
    my $html = page( $p, 'cud-rebuild=1' );
    is( $queued, 1, 'pressing it queues a rebuild' );
    like( $html, qr{/cgi-bin/koha/admin/background_jobs\.pl\?op=view&(?:amp;)?id=4242}, 'and links to the job' );
    page( $p, 'cud-save=1' );
    is( $queued, 1, 'saving the settings does not' );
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

subtest 'the page in Swedish' => sub {
    plan tests => 8;

    # The staff language comes from C4::Languages. Mocking that for a whole page render
    # would make Koha's own templates look for sv-SE assets KTD does not have, so the
    # detection is checked on its own and the page is rendered with the translator it gives.
    my $p = fresh_plugin();
    {
        my $mock = Test::MockModule->new('C4::Languages');
        $mock->mock( getlanguage => sub { 'sv-SE' } );
        is( $p->_translator->('Rebuild index'), 'Bygg om index', 'the language is read from Koha' );
    }
    is( $p->_translator->('Rebuild index'), 'Rebuild index', 'and it is English when Koha says so' );

    $plugin_mock->mock(
        _translator => sub { Koha::Plugin::Com::OpenFifth::LibrisServices::I18N::translator('sv-SE') } );
    my $html = page( $p, 'cud-rebuild=1' );
    like( $html, qr/Ta med exemplar som är dolda i OPAC/, 'hidden-items label' );
    like( $html, qr/Ta med utgallrade exemplar/,          'withdrawn-items label' );
    like( $html, qr/Bygg om index/,                       'rebuild button' );
    like( $html, qr/Visa jobb \d+/,                       'a message with a value filled in' );
    unlike( $html, qr/Include items hidden/, 'and no English left over' );
    like( $html, qr/RewriteRule \^\/loan-status\$/, 'configuration lines are not translated' );
    $plugin_mock->unmock('_translator');
};

subtest 'metadata' => sub {
    plan tests => 3;
    my $p = fresh_plugin();
    is( $p->api_namespace,             'librisservices', 'api namespace' );
    is( $p->get_metadata->{namespace}, 'librisservices', 'metadata namespace' );
    is_deeply( [ sort keys %{ $p->background_tasks } ], ['rebuild'], 'background task registered' );
};

# Leave the settings and jobs as a fresh install would have them
$schema->resultset('PluginData')->search( { plugin_class => $CLASS } )->delete;
