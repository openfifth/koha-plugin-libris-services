use Modern::Perl;
use utf8;
use Test::More;
use FindBin qw($Bin);
use lib "$Bin/..";

binmode( Test::More->builder->$_, ':encoding(UTF-8)' ) for qw( output failure_output todo_output );

use_ok('Koha::Plugin::Com::OpenFifth::LibrisServices::LoanPolicy');
my $text = Koha::Plugin::Com::OpenFifth::LibrisServices::LoanPolicy->can('loan_text');

sub rule {
    my ( $len, %o ) = @_;
    return {
        branchcode   => '*',
        categorycode => '*',
        itemtype     => '*',
        issuelength  => $len,
        lengthunit   => 'days',
        %o,
    };
}

subtest 'one length' => sub {
    is( $text->( [ rule(28) ],                          {} ), '28 dagar',  'plural days' );
    is( $text->( [ rule(1) ],                           {} ), '1 dag',     'singular day' );
    is( $text->( [ rule( 12, lengthunit => 'hours' ) ], {} ), '12 timmar', 'plural hours' );
    is( $text->( [ rule( 1, lengthunit => 'hours' ) ],  {} ), '1 timma',   'singular hour' );
    is( $text->( [ rule(28), rule(28) ],                {} ), '28 dagar',  'duplicates collapse' );
};

subtest 'a missing unit means days, as in Koha' => sub {
    is( $text->( [ rule( 28, lengthunit => undef ) ],   {} ), '28 dagar',  'no lengthunit' );
    is( $text->( [ rule( 28, lengthunit => '' ) ],      {} ), '28 dagar',  'empty lengthunit' );
    is( $text->( [ rule( 12, lengthunit => 'hours' ) ], {} ), '12 timmar', 'hours still hours' );
};

subtest 'several lengths' => sub {
    is( $text->( [ rule(28), rule(14) ], {} ), '14 dagar eller 28 dagar', 'two lengths' );
    is(
        $text->( [ rule(7), rule(28), rule(14) ], {} ), '7 dagar, 14 dagar eller 28 dagar',
        'numeric order, not string order'
    );
    is(
        $text->( [ rule(14), rule( 12, lengthunit => 'hours' ) ], {} ), '12 timmar eller 14 dagar',
        'hours sort before days when shorter'
    );
};

subtest 'nothing applies' => sub {
    is( $text->( [],                               {} ),                   undef, 'no rules' );
    is( $text->( [ rule(0) ],                      {} ),                   undef, 'zero length is skipped' );
    is( $text->( [ rule(undef) ],                  {} ),                   undef, 'missing length is skipped' );
    is( $text->( [ rule('') ],                     {} ),                   undef, 'empty length is skipped' );
    is( $text->( [ rule( 28, itemtype => 'BK' ) ], { itemtype => 'CD' } ), undef, 'rule for another item type' );
};

subtest 'item type specificity' => sub {
    my @rules = ( rule( 28, itemtype => 'BK' ), rule(14) );
    is( $text->( \@rules, { itemtype => 'BK' } ), '28 dagar', 'specific item type beats *' );
    is( $text->( \@rules, { itemtype => 'CD' } ), '14 dagar', 'other item type falls back to *' );
};

subtest 'branch narrowing and specificity' => sub {
    my @rules = ( rule( 21, branchcode => 'A' ), rule(28) );
    is( $text->( \@rules, { branchcodes => ['A'] } ), '21 dagar', 'specific branch beats *' );
    is( $text->( \@rules, { branchcodes => ['B'] } ), '28 dagar', 'other branch falls back to *' );
    is( $text->( \@rules, {} ), '21 dagar eller 28 dagar',        'without branchcodes every branch counts' );
    is( $text->( [ rule( 21, branchcode => 'A' ) ], { branchcodes => ['B'] } ), undef, 'rule for another branch only' );
};

subtest 'patron category' => sub {
    my @rules = ( rule( 14, categorycode => 'ST' ), rule( 28, categorycode => 'PT' ) );
    is( $text->( \@rules,      {} ), '14 dagar eller 28 dagar', 'all categories without categorycodes' );
    is( $text->( \@rules,      { categorycodes => ['ST'] } ), '14 dagar', 'narrowed to one category' );
    is( $text->( [ rule(28) ], { categorycodes => ['ST'] } ), '28 dagar', '* category matches any' );
};

done_testing;
