use Modern::Perl;
use utf8;

use Test::More;
use File::Find;
use JSON ();

use lib '.';
use Koha::Plugin::Com::OpenFifth::LibrisServices::I18N qw( translator language_from_tag locale_dir );

# Pure tests: no Koha, no database.
for my $handle ( Test::More->builder->output, Test::More->builder->failure_output, Test::More->builder->todo_output ) {
    binmode $handle, ":encoding(UTF-8)";
}

my $root = $ENV{KOHA_PLUGIN_DIR} // '.';
my $base = "$root/Koha/Plugin/Com/OpenFifth/LibrisServices";

sub slurp {
    my ($file) = @_;
    open my $fh, '<:encoding(UTF-8)', $file or die "Cannot read $file: $!";
    local $/;
    return scalar <$fh>;
}

# A string literal in single quotes, with its escapes undone
sub unquote { my ($body) = @_; $body =~ s/\\'/'/g; return $body }

# lt('...') in templates, $t->('...') and N__('...') in Perl, found the same way a
# translator would. I18N.pm is skipped because its documentation contains examples.
my @files;
find(
    sub { push @files, $File::Find::name if -f && /\.(?:pm|tt)$/ && $_ ne 'I18N.pm' }, $base,
    "$root/Koha/Plugin/Com/OpenFifth/LibrisServices.pm"
);

my %used;
for my $file (@files) {
    my $src = slurp($file);
    while ( $src =~ /(?:\blt\(|\$t->\(|\bN__\()\s*'((?:[^'\\]|\\.)*)'/g ) {
        $used{ unquote($1) } = 1;
    }
}

cmp_ok( scalar keys %used, '>=', 15, 'found the translatable strings' );

my $catalogue = JSON->new->utf8->decode(
    do { open my $fh, '<:raw', locale_dir() . '/sv.json' or die $!; local $/; <$fh> }
);

is_deeply( [ sort grep { !exists $catalogue->{$_} } keys %used ], [], 'every string used has a Swedish translation' );
is_deeply( [ sort grep { !$used{$_} } keys %$catalogue ], [], 'no Swedish translation is for a string no longer used' );
is_deeply( [ sort grep { !length $catalogue->{$_} } keys %$catalogue ], [], 'no empty translations' );

my @placeholder_mismatch = grep {
    my $m = $_;
    join( ',', sort $m =~ /\{(\w+)\}/g ) ne join( ',', sort $catalogue->{$m} =~ /\{(\w+)\}/g )
} keys %$catalogue;
is_deeply( \@placeholder_mismatch, [], 'translations keep their placeholders' );

is( language_from_tag('sv-SE'), 'sv', 'region dropped' );
is( language_from_tag('en'),    'en', 'plain code kept' );
is( language_from_tag(undef),   'en', 'undef is English' );
is( language_from_tag('../x'),  'en', 'junk is English' );

my $en = translator('en');
my $sv = translator('sv-SE');

is( $en->('Save configuration'),   'Save configuration',   'English is the source text' );
is( $sv->('Save configuration'),   'Spara konfiguration',  'Swedish lookup' );
is( $sv->('Not in the catalogue'), 'Not in the catalogue', 'unknown text falls back to English' );
is(
    translator('de')->('Save configuration'), 'Save configuration',
    'a language without a catalogue falls back to English'
);

is( $sv->( 'View job {id}', id => 4 ), 'Visa jobb 4', 'placeholders from a list' );
is(
    $sv->( 'View job {id}', { id => 4 } ), 'Visa jobb 4',
    'placeholders from a hashref, as Template Toolkit passes them'
);
is( $en->( 'View job {id}', { id => 4 } ), 'View job 4',    'placeholders in English' );
is( $en->('View job {id}'),                'View job {id}', 'an unfilled placeholder is left alone' );

done_testing();
