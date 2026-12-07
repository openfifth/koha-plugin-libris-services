use Modern::Perl;
use utf8;
use Test::More;
use XML::LibXML;
use FindBin qw($Bin);
use lib "$Bin/..";

binmode( Test::More->builder->$_, ':encoding(UTF-8)' ) for qw( output failure_output todo_output );

use_ok('Koha::Plugin::Com::OpenFifth::LibrisServices::Xml');
my $render = Koha::Plugin::Com::OpenFifth::LibrisServices::Xml->can('render');

my $XSI = 'http://www.w3.org/2001/XMLSchema-instance';

sub parse { return XML::LibXML->load_xml( string => $_[0] )->documentElement }

sub item {
    return {
        Call_No                 => 'Hc.01',
        Location                => 'Stadsbiblioteket, Vuxen',
        UniqueItemId            => 42,
        Status                  => 'Tillgänglig',
        Status_Date_Description => '',
        Status_Date             => '',
        Loan_Policy             => '28 dagar',
        @_,
    };
}

subtest 'document' => sub {
    my $xml = $render->( [] );
    like( $xml, qr/\A<\?xml version="1\.0" encoding="UTF-8"\?>/, 'UTF-8 declaration comes first' );
    my $root = parse($xml);
    is( $root->nodeName,                  'Item_Information', 'root element' );
    is( $root->lookupNamespaceURI('xsi'), $XSI,               'xsi namespace declared' );
    is(
        $root->getAttributeNS( $XSI, 'noNamespaceSchemaLocation' ),
        'http://appl.libris.kb.se/LIBRISItem.xsd', 'schema location'
    );
    is( $root->childNodes->size, 0, 'no items gives no children' );
};

subtest 'items' => sub {
    my $root  = parse( $render->( [ item(), item( UniqueItemId => 43 ) ] ) );
    my @items = $root->findnodes('Item');
    is( scalar @items, 2, 'two items' );
    is_deeply(
        [ map { $_->nodeName } $items[0]->childNodes ],
        [qw( Item_No Call_No Location UniqueItemId Status Status_Date_Description Status_Date Loan_Policy )],
        'eight elements in the specified order'
    );
    is( $items[0]->findvalue('Item_No'),      '1',        'first Item_No' );
    is( $items[1]->findvalue('Item_No'),      '2',        'second Item_No' );
    is( $items[1]->findvalue('UniqueItemId'), '43',       'item number' );
    is( $items[0]->findvalue('Loan_Policy'),  '28 dagar', 'policy' );
};

subtest 'characters' => sub {
    my $swedish = 'Å Ä Ö å ä ö é';
    my $root    = parse( $render->( [ item( Location => $swedish, Call_No => q{A & B <c> "d"} ) ] ) );
    is( $root->findvalue('Item/Location'), $swedish,         'Swedish characters survive' );
    is( $root->findvalue('Item/Call_No'),  q{A & B <c> "d"}, 'XML characters are escaped and restored' );
};

subtest 'characters XML cannot carry' => sub {

    # One stray control character in a call number would make the whole document unparseable
    my $xml  = $render->( [ item( Call_No => "Hc\x01.0\x1b2\x{FFFE}", Location => "Fil\x{0}ialen\tvux" ) ] );
    my $root = eval { parse($xml) };
    ok( $root, 'the document still parses' ) or diag $@;
    is( $root && $root->findvalue('Item/Call_No'),  'Hc.02',         'control characters are dropped' );
    is( $root && $root->findvalue('Item/Location'), "Filialen\tvux", 'a tab is kept' );
};

subtest 'undef values' => sub {
    my $root = parse( $render->( [ item( Call_No => undef, Status_Date => undef ) ] ) );
    is( $root->findnodes('Item/Call_No')->size,     1,  'Call_No element still present' );
    is( $root->findvalue('Item/Call_No'),           '', 'and empty' );
    is( $root->findnodes('Item/Status_Date')->size, 1,  'Status_Date element still present' );
};

done_testing;
