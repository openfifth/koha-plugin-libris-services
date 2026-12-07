use Modern::Perl;
use Test::More;
use JSON::MaybeXS qw( decode_json );
use Path::Tiny    qw( path );
use FindBin       qw($Bin);

my $root       = path("$Bin/..");
my $dir        = $root->child('Koha/Plugin/Com/OpenFifth/LibrisServices');
my $spec       = decode_json( $dir->child('api/openapi.json')->slurp_raw );
my $controller = $dir->child('Controllers/Services.pm')->slurp_utf8;

is_deeply(
    [ sort keys %{$spec} ], [qw( /loan-status /redirect-bibitem /redirect-reserve )],
    'the three routes and nothing else'
);

my %subs = (
    '/loan-status'      => 'loan_status', '/redirect-bibitem' => 'redirect_bibitem',
    '/redirect-reserve' => 'redirect_reserve'
);

for my $path ( sort keys %subs ) {
    my $op = $spec->{$path}{get};
    ok( $op, "$path is a GET" );
    is( scalar( keys %{ $spec->{$path} } ), 1, "$path has only GET" );
    is(
        $op->{'x-mojo-to'},
        "Com::OpenFifth::LibrisServices::Controllers::Services#$subs{$path}",
        "$path points at its controller sub"
    );
    like( $controller, qr/^sub \Q$subs{$path}\E\b/m, "the controller defines $subs{$path}" );

    my %params = map { $_->{name} => $_ } @{ $op->{parameters} };
    is_deeply(
        [ sort keys %params ],
        [qw( bibid branchcode categorycode isbn issn libris_99 libris_bibid libris_isbn libris_issn policy )],
        "$path takes the old parameter names"
    );
    ok(
        !( grep { $_->{required} || $_->{in} ne 'query' || $_->{type} ne 'string' } values %params ),
        "$path parameters are optional strings in the query"
    );

    my @expected = $path eq '/loan-status' ? qw( 200 400 404 503 ) : qw( 301 400 404 503 );
    is_deeply( [ sort keys %{ $op->{responses} } ], \@expected, "$path documents its responses" );
}

sub has_key {
    my ( $data, $key ) = @_;
    if ( ref $data eq 'HASH' ) {
        return 1 if exists $data->{$key};
        return !!grep { has_key( $_, $key ) } values %{$data};
    }
    return !!grep { has_key( $_, $key ) } @{$data} if ref $data eq 'ARRAY';
    return 0;
}
ok( !has_key( $spec, 'x-koha-authorization' ), 'no route asks for authorization: Libris cannot log in' );

done_testing;
