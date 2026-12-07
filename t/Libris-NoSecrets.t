use Modern::Perl;
use Test::More;
use File::Temp qw( tempdir );
use File::Find;
use File::Path qw( make_path );

# This plugin handles a client certificate and private key, and its README
# tells people to convert them into the plugin directory. This keeps them out
# of the repository: no key-like files (committed or about to be committed), no
# key material pasted into a file, nothing in the history, and a .gitignore that
# excludes them.

my @KEY_EXTENSIONS = qw( pem p12 pfx key crt cer der jks pkcs12 keystore );
my $KEY_FILE       = join '|', @KEY_EXTENSIONS;

# A private key with an actual body, not the words in code that validates one
# (a body is at least 40 base64 characters between the markers)
my $PRIVATE_KEY_BODY = qr/-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----\s*[A-Za-z0-9+\/=\r\n: ,.-]{40,}?-----END/;
my $CERTIFICATE_BODY = qr/-----BEGIN CERTIFICATE-----\s*[A-Za-z0-9+\/=\r\n ]{200,}?-----END CERTIFICATE-----/;

sub git {
    my ( $root, @args ) = @_;
    my $out = qx{git -C '$root' -c safe.directory='$root' @args 2>/dev/null};
    return $? == 0 ? $out : undef;
}

# Files to look at: tracked, plus untracked-but-not-ignored (what the next
# `git add -A` would pick up). Without git, everything outside .git/node_modules.
sub candidate_files {
    my ($root) = @_;

    my $listing = git( $root, 'ls-files -z --cached --others --exclude-standard' );
    return grep { -f "$root/$_" } split /\0/, $listing if defined $listing && length $listing;

    my @files;
    find(
        {
            no_chdir => 1,
            wanted   => sub {
                return if $File::Find::name =~ m{/(?:\.git|node_modules)(?:/|$)};
                push @files, substr( $File::Find::name, length($root) + 1 ) if -f;
            },
        },
        $root
    );
    return @files;
}

sub find_problems {
    my ($root) = @_;
    my @problems;

    for my $file ( candidate_files($root) ) {
        push @problems, "$file: key or certificate file" if $file =~ /\.(?:$KEY_FILE)$/i;

        my $path = "$root/$file";
        next if -s $path > 1_000_000;
        open my $fh, '<:raw', $path or next;
        local $/;
        my $content = <$fh>;
        close $fh;
        next if $content =~ /\0/;    # binary: caught by name above if it is a key

        push @problems, "$file: contains a private key"      if $content =~ $PRIVATE_KEY_BODY;
        push @problems, "$file: contains a certificate body" if $content =~ $CERTIFICATE_BODY;
    }
    return sort @problems;
}

sub history_problems {
    my ($root) = @_;
    my $log = git( $root, q{log --all --diff-filter=A --name-only --format=} );
    return unless defined $log;
    my %seen;
    return sort grep { !$seen{$_}++ } grep { /\.(?:$KEY_FILE)$/i } split /\n/, $log;
}

sub write_file {
    my ( $path, $content ) = @_;
    ( my $dir = $path ) =~ s{/[^/]+$}{};
    make_path($dir);
    open my $fh, '>:raw', $path or die "Cannot write $path: $!";
    print {$fh} $content;
    close $fh;
}

# A believable key body (random base64, wrapped like a PEM file)
my $BODY = join "\n", map {
    join '',
        map { ( 'A' .. 'Z', 'a' .. 'z', 0 .. 9 )[ rand 62 ] }
        1 .. 64
} 1 .. 6;
my $FAKE_KEY  = "-----BEGIN PRIVATE KEY-----\n$BODY\n-----END PRIVATE KEY-----\n";
my $FAKE_CERT = "-----BEGIN CERTIFICATE-----\n$BODY\n$BODY\n-----END CERTIFICATE-----\n";

# --- the guard itself, proven on planted files ------------------------------
subtest 'the guard catches key material' => sub {
    my $dir = tempdir( CLEANUP => 1 );

    write_file( "$dir/cert.pem",   $FAKE_CERT );
    write_file( "$dir/bundle.p12", "\x30\x82\x00binary" );
    write_file( "$dir/notes.txt",  "my key:\n$FAKE_KEY" );
    write_file(
        "$dir/ok/mention.pm",
        qq{like( \$msg, qr/-----BEGIN PRIVATE KEY-----/, 'mentions the marker' );\nmy \$t = "-----BEGIN PRIVATE KEY-----\\nBBBB\\n-----END PRIVATE KEY-----";\n}
    );
    write_file(
        "$dir/ok/readme.md",
        "A certificate starts with -----BEGIN CERTIFICATE----- and ends with -----END CERTIFICATE-----.\n"
    );
    write_file( "$dir/node_modules/x/key.pem", $FAKE_KEY );

    my @problems = find_problems($dir);
    is_deeply(
        \@problems,
        [
            'bundle.p12: key or certificate file', 'cert.pem: contains a certificate body',
            'cert.pem: key or certificate file',   'notes.txt: contains a private key'
        ],
        'finds key files and pasted material; ignores mentions in code and docs, and node_modules'
    );
};

subtest 'in a git repository it looks at tracked and not-yet-ignored files, not ignored ones' => sub {
    plan skip_all => 'git is not available' unless defined git( '.', '--version' );

    my $dir = tempdir( CLEANUP => 1 );
    git( $dir, 'init -q' );
    write_file( "$dir/.gitignore",  "*.pem\n" );
    write_file( "$dir/ignored.pem", $FAKE_KEY );    # ignored: would not be committed
    write_file( "$dir/staged.key",  $FAKE_KEY );    # untracked and not ignored: the next `git add -A` takes it
    write_file( "$dir/fine.txt",    "hello\n" );

    is_deeply(
        [ find_problems($dir) ],
        [ 'staged.key: contains a private key', 'staged.key: key or certificate file' ], 'only what git would commit'
    );

    git( $dir, 'add -A' );
    git( $dir, q{-c user.name=t -c user.email=t@example.invalid commit -q -m first} );
    is_deeply( [ history_problems($dir) ], ['staged.key'], 'a key committed at any point is found in the history' );

    git( $dir, 'rm -q --cached staged.key' );
    git( $dir, q{-c user.name=t -c user.email=t@example.invalid commit -q -m 'remove it'} );
    unlink "$dir/staged.key";
    is_deeply( [ find_problems($dir) ],    [],             'gone from the tree' );
    is_deeply( [ history_problems($dir) ], ['staged.key'], 'but still reported while it is in the history' );
};

# --- this repository --------------------------------------------------------
my $root = $ENV{KOHA_PLUGIN_DIR} // '.';
$root =~ s{/+$}{};

is_deeply( [ find_problems($root) ], [], 'no key or certificate files, and no key material, in this repository' )
    or diag
    'Remove them and, if one was ever committed, rewrite the history: a pushed key must be treated as compromised';

is_deeply( [ history_problems($root) ], [], 'none was ever committed' );

subtest '.gitignore excludes key material' => sub {
    open my $fh, '<', "$root/.gitignore" or BAIL_OUT("no .gitignore in $root");
    my %ignored = map { chomp; $_ => 1 } <$fh>;
    ok( $ignored{"*.$_"}, "*.$_ is ignored" ) for @KEY_EXTENSIONS;
};

done_testing;
