use Modern::Perl;
use utf8;
use Test::More;
use FindBin qw($Bin);
use lib "$Bin/..";

binmode( Test::More->builder->$_, ':encoding(UTF-8)' ) for qw( output failure_output todo_output );

use_ok('Koha::Plugin::Com::OpenFifth::LibrisServices::Status');
my $status = Koha::Plugin::Com::OpenFifth::LibrisServices::Status->can('status');
my $policy = Koha::Plugin::Com::OpenFifth::LibrisServices::Status->can('loan_policy');

sub st { return [ $status->( {@_} ) ] }

subtest 'status: on loan' => sub {
    is_deeply( st( date_due => '2026-12-24 23:59:00' ), [ 'Utlånad', 'Åter: ', '2026-12-24' ], 'on loan' );
    is_deeply(
        st( date_due => '2026-12-24 23:59:00', n_reservations => 2 ),
        [ 'Utlånad reserverad med 2 på kö.', 'Åter: ', '2026-12-24' ],
        'on loan with holds keeps the leading space'
    );
};

subtest 'status: labels' => sub {
    is_deeply( st( notforloan => 1, notloan_label => 'Referens' ), [ 'Referens', '', '' ], 'not for loan' );
    is_deeply(
        st( itemlost => 1, lost_label => 'Saknad', itemlost_on => '2026-11-01 10:00:00' ),
        [ 'Saknad', 'Förlorad den: ', '2026-11-01' ], 'lost with date'
    );
    is_deeply( st( itemlost => 1, lost_label    => 'Saknad' ), [ 'Saknad', '', '' ], 'lost without date' );
    is_deeply( st( damaged  => 1, damaged_label => 'Skadad' ), [ 'Skadad', '', '' ], 'damaged' );
};

subtest 'status: holds and available' => sub {
    is_deeply(
        st( n_reservations => 3 ), [ ' reserverad med 3 på kö.', '', '' ],
        'holds only, with the leading space'
    );
    is_deeply( st(),                      [ 'Tillgänglig', '', '' ], 'available' );
    is_deeply( st( n_reservations => 0 ), [ 'Tillgänglig', '', '' ], 'no holds is available' );
};

subtest 'status: precedence' => sub {
    is(
        st( date_due => '2026-12-24 00:00:00', itemlost => 1, lost_label => 'Saknad' )->[0], 'Utlånad',
        'on loan beats lost'
    );
    is(
        st( itemlost => 1, lost_label => 'Saknad', damaged => 1, damaged_label => 'Skadad' )->[0], 'Saknad',
        'lost beats damaged'
    );
    is(
        st( notforloan => 1, notloan_label => 'Referens', n_reservations => 2 )->[0], 'Referens',
        'not-for-loan label beats holds'
    );
    is( st( notforloan => 1 )->[0], 'Tillgänglig', 'a flag without a label is ignored, as before' );
};

subtest 'loan_policy' => sub {
    is( $policy->( { notforloan => 1, notloan_label => 'Referens' },     {} ), 'Referens',       'not-for-loan label' );
    is( $policy->( { restricted => 1, restricted_label => 'Begränsad' }, {} ), 'Begränsad',      'restricted label' );
    is( $policy->( { itemtype_description => 'Bok' }, { policy => 'itemtype' } ),    'Bok',      'policy=itemtype' );
    is( $policy->( { itemtype_description => 'Bok' }, { loan_text => '28 dagar' } ), '28 dagar', 'loan-length text' );
    is( $policy->( { itemtype_description => 'Bok' }, {} ),                          'Lånas ut', 'fallback' );
    is(
        $policy->( {}, { policy => 'itemtype', loan_text => '28 dagar' } ), '28 dagar',
        'policy=itemtype without description falls through'
    );
    is(
        $policy->(
            { notforloan => 1, notloan_label => 'Referens', restricted => 1, restricted_label => 'Begränsad' }, {}
        ),
        'Referens',
        'not-for-loan beats restricted'
    );
    is(
        $policy->( { itemtype_description => 'Bok' }, { policy => 'itemtype', loan_text => '28 dagar' } ), 'Bok',
        'policy=itemtype beats the loan-length text'
    );
};

done_testing;
