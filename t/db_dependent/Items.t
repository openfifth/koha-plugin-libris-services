use Modern::Perl;
use utf8;
use Test::NoWarnings;
use Test::More tests => 12;

use t::lib::Mocks;
use t::lib::TestBuilder;

BEGIN {
    t::lib::Mocks::mock_config( 'enable_plugins', 1 );
    unshift @INC, $ENV{KOHA_PLUGIN_DIR} // '.';
}

for my $handle ( Test::More->builder->output, Test::More->builder->failure_output, Test::More->builder->todo_output ) {
    binmode $handle, ':encoding(UTF-8)';
}

use Koha::AuthorisedValues;
use Koha::CirculationRules;
use Koha::Database;

use Koha::Plugin::Com::OpenFifth::LibrisServices;
use Koha::Plugin::Com::OpenFifth::LibrisServices::Items;
use Koha::Plugin::Com::OpenFifth::LibrisServices::Settings;

my $CLASS   = 'Koha::Plugin::Com::OpenFifth::LibrisServices';
my $schema  = Koha::Database->new->schema;
my $builder = t::lib::TestBuilder->new;

$schema->storage->txn_begin;

my $settings = Koha::Plugin::Com::OpenFifth::LibrisServices::Settings->new( $CLASS->new );
my $items    = Koha::Plugin::Com::OpenFifth::LibrisServices::Items->new($settings);

# Known rules and labels only: the sample data would otherwise add its own
Koha::CirculationRules->search->delete;
Koha::AuthorisedValues->search( { category => [qw( LOC LOST DAMAGED NOT_LOAN RESTRICTED )] } )->delete;

sub av {
    my ( $category, $value, $lib, $lib_opac ) = @_;
    $builder->build_object(
        {
            class => 'Koha::AuthorisedValues',
            value => { category => $category, authorised_value => $value, lib => $lib, lib_opac => $lib_opac }
        }
    );
}
av( 'LOC',        'SHELF', 'Vuxen',     undef );
av( 'LOST',       '1',     'Saknad',    undef );
av( 'DAMAGED',    '1',     'Skadad',    undef );
av( 'NOT_LOAN',   '1',     'Referens',  'Endast läsesal' );
av( 'RESTRICTED', '1',     'Begränsad', undef );

my $lib   = $builder->build_object( { class => 'Koha::Libraries', value => { branchname  => 'Stadsbiblioteket' } } );
my $other = $builder->build_object( { class => 'Koha::Libraries', value => { branchname  => 'Filialen' } } );
my $type  = $builder->build_object( { class => 'Koha::ItemTypes', value => { description => 'Bok' } } );
Koha::CirculationRules->set_rules(
    {
        categorycode => undef, itemtype => $type->itemtype, branchcode => undef,
        rules        => { issuelength => 28, lengthunit => 'days' }
    }
);

sub biblio { return $builder->build_sample_biblio }

sub item {
    my ( $biblio, %o ) = @_;
    return $builder->build_sample_item(
        {
            biblionumber => $biblio->biblionumber,
            library      => $lib->branchcode,
            itype        => $type->itemtype,
            location     => 'SHELF',
            withdrawn    => 0,
            itemlost     => 0,
            damaged      => 0,
            notforloan   => 0,
            restricted   => 0,
            %o,
        }
    );
}

sub one { my ( $biblio, $params ) = @_; return $items->item_hashes( $biblio->biblionumber, $params // {} )->[0] }

subtest 'a plain item' => sub {
    plan tests => 8;
    my $b = biblio();
    my $i = item( $b, itemcallnumber => 'Hc.01' );
    my $h = one($b);
    is( $h->{Status},                  'Tillgänglig',               'available' );
    is( $h->{Status_Date_Description}, '',                          'no date description' );
    is( $h->{Status_Date},             '',                          'no date' );
    is( $h->{Loan_Policy},             '28 dagar',                  'loan length from the circulation rule' );
    is( $h->{Location},                'Stadsbiblioteket, Vuxen',   'branch and location label' );
    is( $h->{Call_No},                 'Hc.01',                     'call number' );
    is( $h->{UniqueItemId},            $i->itemnumber,              'item number' );
    is( scalar @{ $items->item_hashes( $b->biblionumber, {} ) }, 1, 'one item' );
};

subtest 'on loan and holds' => sub {
    plan tests => 4;
    my $b      = biblio();
    my $i      = item($b);
    my $patron = $builder->build_object( { class => 'Koha::Patrons' } );
    $builder->build_object(
        {
            class => 'Koha::Checkouts',
            value => {
                itemnumber => $i->itemnumber, borrowernumber => $patron->borrowernumber,
                date_due   => '2026-12-24 23:59:00'
            }
        }
    );
    my $h = one($b);
    is( $h->{Status},                  'Utlånad',    'on loan' );
    is( $h->{Status_Date_Description}, 'Åter: ',     'return date description' );
    is( $h->{Status_Date},             '2026-12-24', 'due date, first ten characters' );
    $builder->build_object(
        {
            class => 'Koha::Holds',
            value => { biblionumber => $b->biblionumber, borrowernumber => $patron->borrowernumber }
        }
    );
    is( one($b)->{Status}, 'Utlånad reserverad med 1 på kö.', 'one hold on the biblio' );
};

subtest 'labels' => sub {
    plan tests => 6;
    my $b = biblio();
    item( $b, itemlost => 1, itemlost_on => '2026-11-01 10:00:00' );
    is_deeply(
        [ @{ one($b) }{qw( Status Status_Date_Description Status_Date )} ],
        [ 'Saknad', 'Förlorad den: ', '2026-11-01' ], 'lost'
    );
    my $d = biblio();
    item( $d, damaged => 1 );
    is( one($d)->{Status}, 'Skadad', 'damaged' );
    my $n = biblio();
    item( $n, notforloan => 1 );
    is( one($n)->{Status},      'Endast läsesal', 'not for loan uses the OPAC description' );
    is( one($n)->{Loan_Policy}, 'Endast läsesal', 'and so does the policy' );
    my $r = biblio();
    item( $r, restricted => 1 );
    is( one($r)->{Loan_Policy}, 'Begränsad',   'restricted label' );
    is( one($r)->{Status},      'Tillgänglig', 'restricted does not change the status' );
};

subtest 'loan policy' => sub {
    plan tests => 3;
    my $b = biblio();
    item($b);
    is( one( $b, { policy => 'itemtype' } )->{Loan_Policy}, 'Bok', 'policy=itemtype gives the item type description' );
    Koha::CirculationRules->search->delete;
    is( one($b)->{Loan_Policy}, 'Lånas ut', 'no rule falls back to the fixed text' );
    Koha::CirculationRules->set_rules(
        {
            categorycode => undef, itemtype => $type->itemtype, branchcode => undef,
            rules        => { issuelength => 28, lengthunit => 'days' }
        }
    );
    Koha::CirculationRules->set_rules(
        {
            categorycode => 'ST', itemtype => $type->itemtype, branchcode => undef,
            rules        => { issuelength => 14, lengthunit => 'days' }
        }
    );
    is( one($b)->{Loan_Policy}, '14 dagar eller 28 dagar', 'all patron categories are listed without categorycode' );
    Koha::CirculationRules->search->delete;
    Koha::CirculationRules->set_rules(
        {
            categorycode => undef, itemtype => $type->itemtype, branchcode => undef,
            rules        => { issuelength => 28, lengthunit => 'days' }
        }
    );
};

subtest 'withdrawn items' => sub {
    plan tests => 3;
    my $b = biblio();
    item( $b, withdrawn => 1 );
    $settings->set( include_hidden => 0, include_withdrawn => 0 );
    is_deeply( $items->item_hashes( $b->biblionumber, {} ), [], 'left out by default, giving an empty list' );
    $settings->set( include_withdrawn => 1 );
    is( scalar @{ $items->item_hashes( $b->biblionumber, {} ) }, 1, 'included when the setting is on' );
    $settings->set( include_withdrawn => 0 );
    is( scalar @{ $items->item_hashes( $b->biblionumber, {} ) }, 0, 'and left out again when it is off' );
};

subtest 'hidden items' => sub {
    plan tests => 4;
    t::lib::Mocks::mock_preference( 'OpacHiddenItems', "location:\n  - HIDDENLOC\n" );
    my $b = biblio();
    item( $b, location => 'HIDDENLOC' );
    item( $b, location => 'SHELF' );
    $settings->set( include_hidden => 0 );
    is( scalar @{ $items->item_hashes( $b->biblionumber, {} ) }, 1, 'the hidden item is left out by default' );
    $settings->set( include_hidden => 1 );
    is( scalar @{ $items->item_hashes( $b->biblionumber, {} ) }, 2, 'included when the setting is on' );
    $settings->set( include_hidden => 0 );

    t::lib::Mocks::mock_preference( 'OpacHiddenItems', '' );
    t::lib::Mocks::mock_preference( 'OpacSuppression', 1 );
    my $s = biblio();
    item($s);
    $s->opac_suppressed(1)->store;
    is_deeply( $items->item_hashes( $s->biblionumber, {} ), [], 'a suppressed record gives no items by default' );
    $settings->set( include_hidden => 1 );
    is( scalar @{ $items->item_hashes( $s->biblionumber, {} ) }, 1, 'but does when hidden items are included' );
    $settings->set( include_hidden => 0 );
    t::lib::Mocks::mock_preference( 'OpacSuppression', 0 );
};

subtest 'branchcode' => sub {
    plan tests => 4;
    my $b = biblio();
    item($b);
    item( $b, library => $other->branchcode );
    is( scalar @{ $items->item_hashes( $b->biblionumber, {} ) }, 2, 'no branchcode lists every item' );
    is( scalar @{ $items->item_hashes( $b->biblionumber, { branchcode => $other->branchcode } ) }, 1, 'one branch' );
    is(
        scalar
            @{ $items->item_hashes( $b->biblionumber, { branchcode => $lib->branchcode . ',' . $other->branchcode } ) },
        2, 'a comma-separated list'
    );
    is_deeply(
        $items->item_hashes( $b->biblionumber, { branchcode => q{X'; DROP TABLE items;--} } ), [],
        'hostile text is inert'
    );
};

subtest 'branch-specific loan length' => sub {
    plan tests => 2;
    Koha::CirculationRules->set_rules(
        {
            categorycode => undef, itemtype => $type->itemtype, branchcode => $other->branchcode,
            rules        => { issuelength => 21, lengthunit => 'days' }
        }
    );
    my $b = biblio();
    item( $b, library => $other->branchcode );
    is(
        one( $b, { branchcode => $other->branchcode } )->{Loan_Policy}, '21 dagar',
        'the branch rule wins when branchcode is given'
    );
    is( one($b)->{Loan_Policy}, '21 dagar eller 28 dagar', 'and both are listed without it' );
};

subtest 'missing values never become undef' => sub {
    plan tests => 1;
    my $b = biblio();
    item( $b, itemcallnumber => undef, location => undef, itype => undef, notforloan => 7, itemlost => 9 );
    my $h = one($b);
    is_deeply( [ grep { !defined $h->{$_} } sort keys %{$h} ], [], 'every field is defined' );
};

subtest 'an item with no holding branch is listed' => sub {
    plan tests => 4;
    my $b = biblio();
    my $i = item($b);
    my $n = item($b);
    $schema->storage->dbh->do( 'UPDATE items SET holdingbranch = NULL WHERE itemnumber = ?', undef, $n->itemnumber );
    my $list = eval { $items->item_hashes( $b->biblionumber, {} ) };
    ok( $list, 'no exception' ) or diag $@;
    is( scalar @{ $list // [] }, 2, 'both items are listed' );
    my ($without) = grep { $_->{UniqueItemId} == $n->itemnumber } @{ $list // [] };
    is( $without->{Location}, 'Vuxen',       'its location has no branch name, only the label' );
    is( $without->{Status},   'Tillgänglig', 'and its status is intact' );
};

subtest 'the number of queries does not grow with the number of items' => sub {
    plan tests => 3;
    {

        package LibrisCountingStats;
        use base 'DBIx::Class::Storage::Statistics';
        our $COUNT = 0;
        sub query_start { $COUNT++ }
        sub query_end   { }
    }
    my $count_for = sub {
        my ($n_items) = @_;
        my $b         = biblio();
        my $patron    = $builder->build_object( { class => 'Koha::Patrons' } );
        for ( 1 .. $n_items ) {
            my $i = item($b);
            $builder->build_object(
                {
                    class => 'Koha::Checkouts',
                    value => {
                        itemnumber => $i->itemnumber, borrowernumber => $patron->borrowernumber,
                        date_due   => '2026-12-24 23:59:00'
                    }
                }
            );
        }
        my $storage = $schema->storage;
        $storage->debugobj( LibrisCountingStats->new );
        $storage->debug(1);
        $LibrisCountingStats::COUNT = 0;
        my $list = $items->item_hashes( $b->biblionumber, {} );
        $storage->debug(0);
        return ( $LibrisCountingStats::COUNT, scalar @{$list} );
    };
    my ( $few,  $n_few )  = $count_for->(2);
    my ( $many, $n_many ) = $count_for->(12);
    is( $n_many, 12, 'setup: twelve items listed' );
    cmp_ok( $few, '>', 3, "setup: the queries are being counted ($few)" );
    is( $many, $few, "same number of queries for 12 items as for 2 ($few)" );
};

$schema->storage->txn_rollback;
