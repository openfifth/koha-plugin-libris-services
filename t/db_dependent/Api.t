use Modern::Perl;
use utf8;
use Test::NoWarnings;
use Test::More tests => 10;
use Test::Mojo;
use XML::LibXML;
use Encode qw( decode );

use Cwd qw( getcwd );
use t::lib::Mocks;

BEGIN {
    my $dir = $ENV{KOHA_PLUGIN_DIR} // getcwd();
    unshift @INC, $dir;
    t::lib::Mocks::mock_config( 'pluginsdir',     $dir );
    t::lib::Mocks::mock_config( 'enable_plugins', 1 );
}

for my $handle ( Test::More->builder->output, Test::More->builder->failure_output, Test::More->builder->todo_output ) {
    binmode $handle, ':encoding(UTF-8)';
}

use C4::Biblio qw( AddBiblio );
use Koha::CirculationRules;
use Koha::Database;
use Koha::Plugins;
use MARC::Field;
use MARC::Record;
use t::lib::TestBuilder;

use Koha::Plugin::Com::OpenFifth::LibrisServices::Settings;

my $CLASS   = 'Koha::Plugin::Com::OpenFifth::LibrisServices';
my $BASE    = '/api/v1/contrib/librisservices';
my $schema  = Koha::Database->new->schema;
my $builder = t::lib::TestBuilder->new;

$schema->storage->txn_begin;
t::lib::Mocks::mock_preference( 'autoControlNumber', 'OFF' );

my $plugins = Koha::Plugins->new;
$plugins->InstallPlugins;
$_->enable for grep { ref($_) eq $CLASS } $plugins->GetPlugins( { all => 1 } );

my $t        = Test::Mojo->new('Koha::REST::V1');
my $settings = Koha::Plugin::Com::OpenFifth::LibrisServices::Settings->new( $CLASS->new );
$settings->set( include_hidden => 0, include_withdrawn => 0 );
$settings->mark_index_ready(1);

Koha::CirculationRules->search->delete;
my $lib  = $builder->build_object( { class => 'Koha::Libraries', value => { branchname => 'Stadsbiblioteket' } } );
my $lib2 = $builder->build_object( { class => 'Koha::Libraries', value => { branchname => 'Filialen' } } );
my $type = $builder->build_object( { class => 'Koha::ItemTypes' } );
Koha::CirculationRules->set_rules(
    {
        categorycode => undef, itemtype => $type->itemtype, branchcode => undef,
        rules        => { issuelength => 28, lengthunit => 'days' }
    }
);

sub add_biblio {
    my (%o) = @_;
    my $r = MARC::Record->new;
    $r->leader('00000nam a22000007a 4500');
    $r->append_fields( MARC::Field->new( '001', $o{f001} ), MARC::Field->new( '003', $o{f003} // 'SELIBR' ) );
    $r->append_fields( MARC::Field->new( '245', '0', '0', a => 'Api test' ) );
    my ($n) = AddBiblio( $r, '' );
    return $n;
}

sub add_item {
    my ( $n, %o ) = @_;
    return $builder->build_sample_item(
        {
            biblionumber => $n, library    => $lib->branchcode, itype => $type->itemtype, withdrawn => 0, itemlost => 0,
            damaged      => 0,  notforloan => 0,                restricted => 0,          location  => undef, %o
        }
    );
}

sub xml_of {
    my $body = decode( 'UTF-8', $t->tx->res->body );
    return XML::LibXML->load_xml( string => $t->tx->res->body )->documentElement;
}

my $A = add_biblio( f001 => '7772001' );
add_item( $A, itemcallnumber => 'Hc.01' );
add_item( $A, itemcallnumber => 'Hc.02', library => $lib2->branchcode );

subtest 'the routes are open and registered' => sub {
    plan tests => 3;
    $t->get_ok("$BASE/loan-status?bibid=7772001")
        ->status_is( 200, 'anonymous request answered' )
        ->content_type_like( qr{^application/xml}, 'as XML' );
};

subtest 'loan-status' => sub {
    plan tests => 11;
    $t->get_ok("$BASE/loan-status?bibid=7772001")->status_is(200);
    like( $t->tx->res->headers->content_type, qr/charset=UTF-8/i,             'declared as UTF-8' );
    like( $t->tx->res->body, qr/\A<\?xml version="1\.0" encoding="UTF-8"\?>/, 'with the UTF-8 declaration' );
    my $root  = xml_of();
    my @items = $root->findnodes('Item');
    is( scalar @items,                       2,                  'two items' );
    is( $items[0]->findvalue('Item_No'),     '1',                'numbered from 1' );
    is( $items[1]->findvalue('Item_No'),     '2',                'and 2' );
    is( $items[0]->findvalue('Call_No'),     'Hc.01',            'call number' );
    is( $items[0]->findvalue('Status'),      'Tillgänglig',      'Swedish characters survive a round trip' );
    is( $items[0]->findvalue('Location'),    'Stadsbiblioteket', 'location' );
    is( $items[0]->findvalue('Loan_Policy'), '28 dagar',         'loan policy' );
};

subtest 'aliases and the other identifiers' => sub {
    plan tests => 4;
    $t->get_ok("$BASE/loan-status?libris_bibid=7772001")->status_is( 200, 'libris_bibid is an alias for bibid' );
    my $l = add_biblio( f001 => '7772002', f003 => 'LIBRIS' );
    add_item($l);
    $t->get_ok("$BASE/loan-status?libris_99=7772002")->status_is( 200, 'libris_99' );
};

subtest 'branchcode' => sub {
    plan tests => 3;
    $t->get_ok( "$BASE/loan-status?bibid=7772001&branchcode=" . $lib2->branchcode )->status_is(200);
    my @items = xml_of()->findnodes('Item');
    is( scalar @items, 1, 'only the item at that branch' );
};

subtest 'no items listed' => sub {
    plan tests => 3;
    my $w = add_biblio( f001 => '7772003' );
    add_item( $w, withdrawn => 1 );
    $t->get_ok("$BASE/loan-status?bibid=7772003")->status_is(200);
    is(
        xml_of()->childNodes->size, 0,
        'a matched record whose items are all left out gives an empty Item_Information'
    );
};

subtest 'bad requests and no match' => sub {
    plan tests => 16;
    for my $route (qw( loan-status redirect-bibitem redirect-reserve )) {
        $t->get_ok("$BASE/$route")->status_is( 400, "$route without an identifier" );
    }
    $t->get_ok("$BASE/loan-status?bibid=0000nomatch")->status_is( 404, 'no match' );
    $t->get_ok("$BASE/redirect-bibitem?bibid=0000nomatch")->status_is( 404, 'no match for a redirect' );
    $t->get_ok("$BASE/redirect-reserve?isbn=nothing")->status_is( 404, 'no match by ISBN' );

    # Koha rejects any query parameter a route does not declare, before the plugin runs, and a plugin
    # cannot opt out. The old services ignored them, so this is a difference the README and the
    # cutover notes warn about; this pins it so a change in Koha is noticed.
    $t->get_ok("$BASE/loan-status?bibid=7772001&not_declared=1")
        ->status_is( 400, 'an undeclared parameter is refused by Koha' );
    $t->get_ok("$BASE/loan-status?bibid=7772001&libris_isbn=x&libris_issn=y")
        ->status_is( 200, 'the two the old services accepted and ignored are declared' );
};

subtest 'redirects' => sub {
    plan tests => 10;
    t::lib::Mocks::mock_preference( 'OPACBaseURL', '' );
    $t->get_ok("$BASE/redirect-bibitem?bibid=7772001")->status_is(301)->header_is( Location => "/bib/$A" );
    $t->get_ok("$BASE/redirect-reserve?bibid=7772001")
        ->status_is(301)
        ->header_is( Location => "/cgi-bin/koha/opac-reserve.pl?biblionumber=$A" );
    t::lib::Mocks::mock_preference( 'OPACBaseURL', 'https://katalog.example.org/' );
    $t->get_ok("$BASE/redirect-bibitem?bibid=7772001")->header_is( Location => "https://katalog.example.org/bib/$A" );
    $t->get_ok("$BASE/redirect-reserve?bibid=7772001")
        ->header_is( Location => "https://katalog.example.org/cgi-bin/koha/opac-reserve.pl?biblionumber=$A" );
};

subtest 'hostile input is inert' => sub {
    plan tests => 5;
    $t->get_ok( "$BASE/loan-status?bibid=7772001&branchcode=" . "X'%3B%20DROP%20TABLE%20items%3B--" )->status_is(200);
    is( xml_of()->childNodes->size, 0, 'a hostile branchcode matches nothing' );
    $t->get_ok("$BASE/loan-status?bibid=%22%3E%3Cscript%3E")
        ->status_is( 404, 'markup in an identifier is only a miss' );
};

subtest 'not ready until the first rebuild has completed' => sub {
    plan tests => 9;
    $settings->mark_index_ready(0);
    for my $route (qw( loan-status redirect-bibitem redirect-reserve )) {
        $t->get_ok("$BASE/$route?bibid=7772001")
            ->status_is( 503, "$route answers 503" )
            ->header_is( 'Retry-After' => 300, 'with Retry-After' );
    }
    $settings->mark_index_ready(1);
};

$schema->storage->txn_rollback;
