use Modern::Perl;
use Test::More;
use FindBin qw($Bin);
use lib "$Bin/..";

use_ok('Koha::Plugin::Com::OpenFifth::LibrisServices::Identifiers');
my $I = 'Koha::Plugin::Com::OpenFifth::LibrisServices::Identifiers';

sub set { return [ sort @{ $_[0] } ] }

subtest 'isbn_forms' => sub {
    my @both = sort qw( 0306406152 9780306406157 );
    is_deeply( set( $I->can('isbn_forms')->('0-306-40615-2') ), \@both, 'ISBN-10 with hyphens gives both forms' );
    is_deeply( set( $I->can('isbn_forms')->('9780306406157') ), \@both, 'ISBN-13 gives both forms' );
    is_deeply(
        set( $I->can('isbn_forms')->('080442957x') ),
        [ sort qw( 080442957X 9780804429573 ) ],
        'lower-case x is upper-cased and converts'
    );
    is_deeply( set( $I->can('isbn_forms')->('0-306-40615-2 (pbk.)') ), \@both, 'trailing qualifier is dropped' );
    is_deeply( $I->can('isbn_forms')->('9791032305690'), ['9791032305690'],    '979 ISBN-13 has no ISBN-10 form' );
    is_deeply( $I->can('isbn_forms')->('1234567890'), ['1234567890'], 'bad check digit gives the cleaned string only' );
    is_deeply( $I->can('isbn_forms')->(''),           [],             'empty gives nothing' );
    is_deeply( $I->can('isbn_forms')->('n/a'),        [],             'no digits gives nothing' );
    is_deeply( $I->can('isbn_forms')->(undef),        [],             'undef gives nothing' );
};

subtest 'issn_forms' => sub {
    is_deeply( set( $I->can('issn_forms')->('1234-5679') ), [ sort qw( 1234-5679 12345679 ) ], 'hyphenated' );
    is_deeply( set( $I->can('issn_forms')->('12345679') ),  [ sort qw( 1234-5679 12345679 ) ], 'unhyphenated' );
    is_deeply( set( $I->can('issn_forms')->('0378595x') ),  [ sort qw( 0378-595X 0378595X ) ], 'x is upper-cased' );
    is_deeply( $I->can('issn_forms')->('123'),              [], 'too short gives nothing' );
    is_deeply( $I->can('issn_forms')->(undef),              [], 'undef gives nothing' );
};

subtest 'control_kind' => sub {
    my $ck = $I->can('control_kind');
    is_deeply( $ck->( '12345', 'SELIBR' ),   [ 'bibid',    '12345' ], 'SELIBR is a bibid' );
    is_deeply( $ck->( '12345', 'SE-LIBR' ),  [ 'bibid',    '12345' ], 'SE-LIBR is a bibid' );
    is_deeply( $ck->( '99',    'LIBRIS' ),   [ 'libris99', '99' ],    'LIBRIS is a libris99' );
    is_deeply( $ck->( ' 99 ',  ' LIBRIS ' ), [ 'libris99', '99' ],    'whitespace is trimmed' );
    is_deeply(
        $ck->( '12345', 'selibr' ), [ 'bibid', '12345' ],
        'the source code is matched without regard to case, as the old SQL did'
    );
    is_deeply( $ck->( '99', 'Libris' ), [ 'libris99', '99' ], 'also for LIBRIS' );
    is( $ck->( '1',   'OCoLC' ),  undef, 'other 003 is ignored' );
    is( $ck->( '1',   undef ),    undef, 'no 003 is ignored' );
    is( $ck->( '',    'LIBRIS' ), undef, 'empty 001 is ignored' );
    is( $ck->( undef, 'LIBRIS' ), undef, 'missing 001 is ignored' );
};

subtest 'rows_from_fields' => sub {
    my $rows = $I->can('rows_from_fields')->(
        {
            f001 => '12345',
            f003 => 'SELIBR',
            f020 => [ '0-306-40615-2', '9780306406157' ],
            f022 => ['1234-5679'],
        }
    );
    is_deeply(
        $rows,
        [
            { kind => 'bibid', value => '12345' },
            { kind => 'isbn',  value => '0306406152' },
            { kind => 'isbn',  value => '9780306406157' },
            { kind => 'issn',  value => '1234-5679' },
            { kind => 'issn',  value => '12345679' },
        ],
        'rows in order, without duplicates'
    );
    is_deeply( $I->can('rows_from_fields')->( {} ), [], 'no fields gives no rows' );
    is_deeply(
        $I->can('rows_from_fields')->( { f001 => '7', f003 => 'OCoLC' } ), [],
        'a foreign 003 gives no identifier row'
    );
};

done_testing;
