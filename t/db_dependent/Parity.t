use Modern::Perl;
use utf8;
use Test::NoWarnings;
use Test::More tests => 4;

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

# The expectations below were written from the rules in the old KohaServices code
# (OutputFormat.pm status() and policy(), OutputFormat/LibrisXml.pm add_row()), not from
# the modules of this plugin. They are what the old services answered for each case,
# in a library with no circulation rules, which is the case where the old services
# and this plugin are meant to agree. The loan-length text is deliberately not compared:
# it is new behaviour (see the README).

my $CLASS   = 'Koha::Plugin::Com::OpenFifth::LibrisServices';
my $schema  = Koha::Database->new->schema;
my $builder = t::lib::TestBuilder->new;

$schema->storage->txn_begin;

my $settings = Koha::Plugin::Com::OpenFifth::LibrisServices::Settings->new( $CLASS->new );
$settings->set( include_hidden => 0, include_withdrawn => 1 );    # withdrawn on: the old services listed them
my $items = Koha::Plugin::Com::OpenFifth::LibrisServices::Items->new($settings);

Koha::CirculationRules->search->delete;
Koha::AuthorisedValues->search( { category => [qw( LOC LOST DAMAGED NOT_LOAN RESTRICTED )] } )->delete;
for my $av (
    [ 'LOC',        'SHELF', 'Vuxen',     undef ],
    [ 'LOST',       '1',     'Saknad',    undef ],
    [ 'DAMAGED',    '1',     'Skadad',    undef ],
    [ 'NOT_LOAN',   '1',     'Referens',  'Endast läsesal' ],
    [ 'RESTRICTED', '1',     'Begränsad', undef ],
    )
{
    $builder->build_object( { class => 'Koha::AuthorisedValues', value => { category => $av->[0], authorised_value => $av->[1], lib => $av->[2], lib_opac => $av->[3] } } );
}

my $lib    = $builder->build_object( { class => 'Koha::Libraries', value => { branchname => 'Stadsbiblioteket' } } );
my $type   = $builder->build_object( { class => 'Koha::ItemTypes', value => { description => 'Bok' } } );
my $patron = $builder->build_object( { class => 'Koha::Patrons' } );

sub item {
    my ( $biblio, %o ) = @_;
    return $builder->build_sample_item(
        {
            biblionumber => $biblio->biblionumber, library => $lib->branchcode, itype => $type->itemtype,
            itemcallnumber => 'Hc.01', location => 'SHELF',
            withdrawn => 0, itemlost => 0, damaged => 0, notforloan => 0, restricted => 0,
            %o,
        }
    );
}

sub on_loan {
    my ($item) = @_;
    $builder->build_object( { class => 'Koha::Checkouts', value => { itemnumber => $item->itemnumber, borrowernumber => $patron->borrowernumber, date_due => '2026-12-24 23:59:00' } } );
}

# [ label, item, Status, Status_Date_Description, Status_Date, Loan_Policy ]
my ( @quiet, @held );

my $quiet = $builder->build_sample_biblio;
my $loaned = item($quiet);
on_loan($loaned);
push @quiet,
    [ 'on loan',                 $loaned,                                                                  'Utlånad',        'Åter: ',         '2026-12-24', 'Lånas ut' ],
    [ 'lost with a date',        item( $quiet, itemlost => 1, itemlost_on => '2026-11-01 10:00:00' ),      'Saknad',         'Förlorad den: ', '2026-11-01', 'Lånas ut' ],
    [ 'lost without a date',     item( $quiet, itemlost => 1 ),                                            'Saknad',         '',               '',           'Lånas ut' ],
    [ 'damaged',                 item( $quiet, damaged => 1 ),                                             'Skadad',         '',               '',           'Lånas ut' ],
    [ 'not for loan',            item( $quiet, notforloan => 1 ),                                          'Endast läsesal', '',               '',           'Endast läsesal' ],
    [ 'restricted',              item( $quiet, restricted => 1 ),                                          'Tillgänglig',    '',               '',           'Begränsad' ],
    [ 'available',               item($quiet),                                                             'Tillgänglig',    '',               '',           'Lånas ut' ],
    [ 'withdrawn (setting on)',  item( $quiet, withdrawn => 1 ),                                           'Tillgänglig',    '',               '',           'Lånas ut' ];

my $busy = $builder->build_sample_biblio;
my $busy_loaned = item($busy);
on_loan($busy_loaned);
my $busy_free = item($busy);
$builder->build_object( { class => 'Koha::Holds', value => { biblionumber => $busy->biblionumber, borrowernumber => $patron->borrowernumber } } );
push @held,
    [ 'on loan, one hold on the biblio', $busy_loaned, 'Utlånad reserverad med 1 på kö.', 'Åter: ', '2026-12-24', 'Lånas ut' ],
    [ 'available, one hold on the biblio', $busy_free, ' reserverad med 1 på kö.',         '',        '',           'Lånas ut' ];

sub check {
    my ( $biblio, $cases ) = @_;
    my %got = map { $_->{UniqueItemId} => $_ } @{ $items->item_hashes( $biblio->biblionumber, {} ) };
    is( scalar keys %got, scalar @{$cases}, 'every item is listed' );
    for my $case ( @{$cases} ) {
        my ( $label, $item, @want ) = @{$case};
        my $h = $got{ $item->itemnumber };
        is_deeply( [ @{$h}{qw( Status Status_Date_Description Status_Date Loan_Policy )} ], \@want, $label );
        is( $h->{Location}, 'Stadsbiblioteket, Vuxen', "$label: location" );
        is( $h->{Call_No},  'Hc.01',                   "$label: call number" );
    }
}

subtest 'a biblio with no holds' => sub {
    plan tests => 1 + 3 * @quiet;
    check( $quiet, \@quiet );
};

subtest 'a biblio with a hold' => sub {
    plan tests => 1 + 3 * @held;
    check( $busy, \@held );
};

subtest 'policy=itemtype' => sub {
    plan tests => 1;
    my $h = $items->item_hashes( $quiet->biblionumber, { policy => 'itemtype' } );
    my %policy = map { $_->{UniqueItemId} => $_->{Loan_Policy} } @{$h};
    is_deeply(
        [ map { $policy{ $_->[1]->itemnumber } } @quiet ],
        [ 'Bok', 'Bok', 'Bok', 'Bok', 'Endast läsesal', 'Begränsad', 'Bok', 'Bok' ],
        'the item type description, except where a not-for-loan or restricted label comes first'
    );
};

$schema->storage->txn_rollback;
