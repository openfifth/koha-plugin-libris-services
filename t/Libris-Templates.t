use Modern::Perl;
use Test::More;
use File::Find;

# A template that does not parse is a 500 on the whole page, and a unit test
# that never renders it will not notice. Koha runs Template Toolkit 2.x, which
# is stricter than 3.x (for example "SET x = BLOCK" is a syntax error there:
# write "x = BLOCK"), so this is most useful when run inside KTD, as CI does.
eval { require Template::Parser; 1 } or plan skip_all => 'Template::Parser is not available';

my $root = $ENV{KOHA_PLUGIN_DIR} // '.';
my @templates;
find( sub { push @templates, $File::Find::name if -f && /\.(?:tt|inc)$/ }, "$root/Koha" );
cmp_ok( scalar @templates, '>=', 1, 'found templates' );

for my $file ( sort @templates ) {
    open my $fh, '<:encoding(UTF-8)', $file or die "Cannot read $file: $!";
    my $src    = do { local $/; <$fh> };
    my $parser = Template::Parser->new;
    my $parsed = $parser->parse($src);
    ok( defined $parsed, "parses: $file" ) or diag $parser->error;
}

done_testing;
