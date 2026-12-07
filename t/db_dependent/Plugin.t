use Modern::Perl;
use Test::NoWarnings;
use Test::More tests => 10;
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

# Runs configure with the given form, returns the HTML it would print. A form is a POST unless
# told otherwise, as the buttons on the page are.
sub page {
    my ( $plugin, $form, $method ) = @_;
    $html = undef;
    local $ENV{REQUEST_METHOD} = $method // ( length( $form // '' ) ? 'POST' : 'GET' );
    $plugin->{cgi} = CGI->new( $form // '' );
    $plugin->configure( {} );
    return $html;
}

subtest 'the page' => sub {
    plan tests => 10;
    my $p    = fresh_plugin();
    my $html = page($p);
    like( $html, qr/name="include_hidden"/,    'hidden-items checkbox' );
    like( $html, qr/name="include_withdrawn"/, 'withdrawn-items checkbox' );
    unlike( $html, qr/name="include_hidden"[^>]*checked/, 'off by default' );
    like(
        $html, qr/name="op" value="cud-rebuild"/,
        'rebuild button sends op=cud-rebuild, which the CSRF middleware enforces'
    );
    like( $html, qr/name="op" value="cud-save"/, 'and the save form sends op=cud-save' );
    like(
        $html, qr{RewriteRule \^/loan-status\$ /api/v1/app.pl/api/v1/contrib/librisservices/loan-status \[PT\]},
        'rewrite line for loan-status'
    );
    like(
        $html,
        qr{RewriteRule \^/redirect-bibitem\$ /api/v1/app.pl/api/v1/contrib/librisservices/redirect-bibitem \[PT\]},
        'rewrite line for redirect-bibitem'
    );
    like(
        $html,
        qr{RewriteRule \^/redirect-reserve\$ /api/v1/app.pl/api/v1/contrib/librisservices/redirect-reserve \[PT\]},
        'rewrite line for redirect-reserve'
    );
    like( $html, qr/name="csrf_token"/,         'forms carry the CSRF token' );
    like( $html, qr/not been built|not ready/i, 'says the index is not ready yet' );
};

subtest 'saving the item filters' => sub {
    plan tests => 6;
    my $p = fresh_plugin();
    my $s = Koha::Plugin::Com::OpenFifth::LibrisServices::Settings->new($p);

    my $html = page( $p, 'op=cud-save&include_hidden=1&include_withdrawn=1' );
    ok( $s->include_hidden && $s->include_withdrawn, 'both ticked stores both' );
    like( $html, qr/name="include_hidden"[^>]*checked/, 'and the page shows them ticked' );
    like( $html, qr/saved/i,                            'and confirms' );

    page( $p, 'op=cud-save' );
    ok( !$s->include_hidden && !$s->include_withdrawn, 'neither ticked stores both off' );

    page( $p, 'op=cud-save&include_withdrawn=1' );
    ok( !$s->include_hidden,   'one at a time: hidden off' );
    ok( $s->include_withdrawn, 'one at a time: withdrawn on' );
};

subtest 'the addresses to give to Libris, and the Apache instructions' => sub {
    plan tests => 15;
    my $p = fresh_plugin();

    t::lib::Mocks::mock_preference( 'OPACBaseURL', 'https://katalog.example.org/' );
    my $html     = page($p);
    my ($blue)   = $html =~ m{(<div class="alert alert-info" id="libris-addresses">.*?</div>)}s;
    my ($yellow) = $html =~ m{(<div class="alert alert-warning" id="apache-rewrite">.*?</div>)}s;
    ok( $blue,                                           'a blue info alert holds the addresses' );
    ok( $yellow,                                         'a yellow alert holds the Apache instructions' );
    ok( index( $html, $blue ) < index( $html, $yellow ), 'the yellow alert is below the blue one' ) if $blue && $yellow;

    like(
        $blue, qr{https://katalog\.example\.org/api/v1/contrib/librisservices/loan-status\b},
        'loan status address, built from OPACBaseURL'
    );
    like(
        $blue, qr{https://katalog\.example\.org/api/v1/contrib/librisservices/redirect-bibitem\b},
        'record link address'
    );
    like(
        $blue, qr{https://katalog\.example\.org/api/v1/contrib/librisservices/redirect-reserve\b},
        'hold link address'
    );
    unlike( $blue, qr{org//api},    'no doubled slash when OPACBaseURL ends in one' );
    unlike( $blue, qr/RewriteRule/, 'and none of the Apache lines' );

    like( $yellow, qr{RewriteRule \^/loan-status\$}, 'the rewrite lines are in the yellow alert' );
    unlike( $yellow, qr{https://katalog}, 'which does not repeat the addresses' );

    t::lib::Mocks::mock_preference( 'OPACBaseURL', '' );
    my ($blue_unset) = page($p) =~ m{(<div class="alert alert-info" id="libris-addresses">.*?</div>)}s;
    like(
        $blue_unset, qr{https://your-opac-address/api/v1/contrib/librisservices/loan-status},
        'with OPACBaseURL unset the address has a placeholder'
    );
    like( $blue_unset, qr/OPACBaseURL/, 'and says why' );

    $plugin_mock->mock(
        _translator => sub { Koha::Plugin::Com::OpenFifth::LibrisServices::I18N::translator('sv-SE') } );
    t::lib::Mocks::mock_preference( 'OPACBaseURL', 'https://katalog.example.org' );
    my $sv = page($p);
    $plugin_mock->unmock('_translator');
    like( $sv, qr/Adresser att ange i Libris/,             'blue alert in Swedish' );
    like( $sv, qr/Om Libris behåller de gamla adresserna/, 'yellow alert in Swedish' );
    like(
        $sv, qr{https://katalog\.example\.org/api/v1/contrib/librisservices/loan-status},
        'addresses are not translated'
    );
};

subtest 'only a POST changes anything' => sub {
    plan tests => 5;

    # Koha's C4::Auth already refuses a GET that carries a cud- op ("Cannot use GET for this
    # request") once the template is built, and its CSRF middleware only checks POSTs. The plugin
    # does not rely on either: it acts on nothing but a POST, and does so before any of that runs.
    # Without that guard the GETs below would save and queue before Koha refused them.
    my $p = fresh_plugin();
    my $s = Koha::Plugin::Com::OpenFifth::LibrisServices::Settings->new($p);
    $s->set( include_hidden => 0, include_withdrawn => 0 );
    eval { page( $p, 'op=cud-save&include_hidden=1&include_withdrawn=1', 'GET' ) };
    ok( !$s->include_hidden && !$s->include_withdrawn, 'a GET with op=cud-save saves nothing' );
    eval { page( $p, 'op=cud-rebuild', 'GET' ) };
    is( $queued, 0, 'a GET with op=cud-rebuild queues nothing' );
    eval { page( $p, 'cud-save=1&include_hidden=1&include_withdrawn=1', 'POST' ) };
    ok( !$s->include_hidden && !$s->include_withdrawn, 'the old cud-save parameter does nothing; the operation is op' );
    page( $p, 'op=cud-save&include_hidden=1', 'POST' );
    ok( $s->include_hidden, 'while a POST with op=cud-save does' );
    page( $p, 'op=cud-rebuild', 'POST' );
    is( $queued, 1, 'and a POST with op=cud-rebuild queues one rebuild' );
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
    my $html = page( $p, 'op=cud-rebuild' );
    is( $queued, 1, 'pressing it queues a rebuild' );
    like( $html, qr{/cgi-bin/koha/admin/background_jobs\.pl\?op=view&(?:amp;)?id=4242}, 'and links to the job' );
    page( $p, 'op=cud-save' );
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
    my $html = page( $p, 'op=cud-rebuild' );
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
