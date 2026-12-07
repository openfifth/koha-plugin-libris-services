package Koha::Plugin::Com::OpenFifth::LibrisServices::I18N;

# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Pure helpers for translating the plugin's own interface. Koha's gettext
# domain can't be extended by plugins, so the plugin keeps a small catalogue
# of its own: locale/<lang>.json maps the English text to the translation.
# English is the source language and the fallback, so a missing entry is
# shown in English rather than breaking anything. Nothing here touches Koha.

use Modern::Perl;

use Exporter qw( import );
our @EXPORT_OK = qw( translator language_from_tag N__ locale_dir );

use File::Basename qw( dirname );
use JSON           ();

my $LOCALE_DIR = dirname(__FILE__) . '/locale';
my %CATALOGUE;    # language => hashref, loaded on first use

=head2 locale_dir

Directory holding the C<< <lang>.json >> catalogues.

=cut

sub locale_dir { return $LOCALE_DIR }

=head2 language_from_tag

    language_from_tag('sv-SE');   # 'sv'

Reduces a Koha language tag to the bare language code used to name
catalogues. Anything unusable gives C<en>.

=cut

sub language_from_tag {
    my ($tag) = @_;
    return 'en' unless defined $tag;
    my ($lang) = lc($tag) =~ /^([a-z]{2,3})(?:[-_]|$)/;
    return $lang // 'en';
}

=head2 N__

    my %labels = ( replace => N__("Replace the record") );

Marks a string for translation without translating it yet. The translator
(see below) is applied where the string is used. Returns its argument.

=cut

sub N__ { return $_[0] }

sub _catalogue {
    my ($lang) = @_;
    return {} if $lang eq 'en';

    $CATALOGUE{$lang} //= do {
        my $file = "$LOCALE_DIR/$lang.json";
        my $cat  = {};
        if ( -r $file ) {
            open my $fh, '<:raw', $file or die "Cannot read $file: $!";
            local $/;
            my $json = <$fh>;
            close $fh;
            $cat = JSON->new->utf8->decode($json);
        }
        $cat;
    };
    return $CATALOGUE{$lang};
}

=head2 translator

    my $t = translator('sv-SE');
    $t->('Save configuration');
    $t->( 'Hello {name}', name => 'Anna' );
    $t->( 'Hello {name}', { name => 'Anna' } );

Returns a code ref that looks a message up in the catalogue for the given
language tag and fills C<{name}> placeholders from the arguments (a hash or a
single hashref, so it can be called from Template Toolkit). Unknown messages
and unknown languages come back as the English text. The translator carries
its language with it, so nothing is shared between web requests.

=cut

sub translator {
    my ($tag) = @_;
    my $catalogue = _catalogue( language_from_tag($tag) );

    return sub {
        my ( $msgid, @args ) = @_;
        return '' unless defined $msgid;

        my $text = $catalogue->{$msgid};
        $text = $msgid unless defined $text && length $text;

        my %vars = @args == 1 && ref $args[0] eq 'HASH' ? %{ $args[0] } : @args % 2 ? () : @args;
        $text =~ s{\{(\w+)\}}{ exists $vars{$1} ? ( $vars{$1} // '' ) : "{$1}" }ge if %vars;

        return $text;
    };
}

1;
