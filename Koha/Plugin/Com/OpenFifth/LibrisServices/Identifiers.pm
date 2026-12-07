# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Copyright 2026 Open Fifth
#
# This program is free software: you can redistribute it and/or modify it
# under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or (at your
# option) any later version. See the LICENSE file for the full text.

package Koha::Plugin::Com::OpenFifth::LibrisServices::Identifiers;

use Modern::Perl;

use Exporter 'import';
our @EXPORT_OK = qw( isbn_forms issn_forms control_kind rows_from_fields );

=head1 NAME

Koha::Plugin::Com::OpenFifth::LibrisServices::Identifiers - identifiers a record can be found by

=head1 DESCRIPTION

Pure functions with no Koha dependency. They turn the identifier fields of a
MARC record (001, 003, 020, 022) into the rows kept in the lookup table, and
expand a value from a request into every form it may be stored in.

=cut

sub _uniq {
    my %seen;
    return [ grep { !$seen{$_}++ } @_ ];
}

sub _isbn10_valid {
    my ($s) = @_;
    return 0 unless $s =~ /^\d{9}[\dX]$/;
    my $sum = 0;
    my $w   = 10;
    for my $c ( split //, $s ) {
        $sum += ( $c eq 'X' ? 10 : $c ) * $w--;
    }
    return $sum % 11 == 0;
}

sub _isbn13_check {
    my ($twelve) = @_;
    my $sum      = 0;
    my $i        = 0;
    for my $c ( split //, $twelve ) {
        $sum += $c * ( $i++ % 2 ? 3 : 1 );
    }
    return ( 10 - $sum % 10 ) % 10;
}

sub _isbn10_to_13 {
    my ($ten) = @_;
    my $twelve = '978' . substr( $ten, 0, 9 );
    return $twelve . _isbn13_check($twelve);
}

sub _isbn13_to_10 {
    my ($thirteen) = @_;
    my $nine       = substr( $thirteen, 3, 9 );
    my $sum        = 0;
    my $w          = 10;
    $sum += $_ * $w-- for split //, $nine;
    my $check = ( 11 - $sum % 11 ) % 11;
    return $nine . ( $check == 10 ? 'X' : $check );
}

=head2 isbn_forms

    my $forms = isbn_forms('0-306-40615-2 (pbk.)');   # ['0306406152', '9780306406157']

Every stored form of one ISBN string, digits only (upper-case C<X>). A valid
ISBN-10, or a valid 978 ISBN-13, gives both forms. Anything else gives the
cleaned string alone. No digits gives an empty list.

=cut

sub isbn_forms {
    my ($raw) = @_;
    return [] unless defined $raw;
    my ($first) = $raw =~ /(\d[\d\- ]*[\dXx])/;
    return [] unless defined $first;
    ( my $s = uc $first ) =~ s/[^0-9X]//g;
    return [] unless $s   =~ /\d/;

    if ( length $s == 10 && _isbn10_valid($s) ) {
        return _uniq( $s, _isbn10_to_13($s) );
    }
    if ( length $s == 13 && $s =~ /^978\d{10}$/ && _isbn13_check( substr $s, 0, 12 ) == substr( $s, 12, 1 ) ) {
        return _uniq( $s, _isbn13_to_10($s) );
    }
    return [$s];
}

=head2 issn_forms

    my $forms = issn_forms('12345679');   # ['1234-5679', '12345679']

With and without the hyphen. Not eight characters gives an empty list.

=cut

sub issn_forms {
    my ($raw) = @_;
    return [] unless defined $raw;
    my ($first) = $raw =~ /(\d{4}-?\d{3}[\dXx])/;
    return [] unless defined $first;
    ( my $s = uc $first ) =~ s/-//g;
    return [ substr( $s, 0, 4 ) . '-' . substr( $s, 4 ), $s ];
}

=head2 control_kind

    my $row = control_kind($f001, $f003);   # ['bibid', '12345'] or undef

003 C<SELIBR> or C<SE-LIBR> makes 001 a C<bibid>; C<LIBRIS> makes it a
C<libris99>. Anything else, or an empty 001, gives undef.

=cut

sub control_kind {
    my ( $f001, $f003 ) = @_;
    return undef unless defined $f001 && defined $f003;
    my ( $id, $src ) = map { s/^\s+|\s+$//gr } ( $f001, $f003 );
    return undef unless length $id;
    $src = uc $src;    # the old SQL compared 003 under the database's case-insensitive collation
    return [ 'bibid',    $id ] if $src eq 'SELIBR' || $src eq 'SE-LIBR';
    return [ 'libris99', $id ] if $src eq 'LIBRIS';
    return undef;
}

=head2 rows_from_fields

    my $rows = rows_from_fields({ f001 => '1', f003 => 'LIBRIS', f020 => [...], f022 => [...] });

Distinct C<< { kind => ..., value => ... } >> rows: bibid or libris99 first,
then ISBNs, then ISSNs.

=cut

sub rows_from_fields {
    my ($f) = @_;
    my @rows;
    if ( my $ck = control_kind( $f->{f001}, $f->{f003} ) ) {
        push @rows, { kind => $ck->[0], value => $ck->[1] };
    }
    for my $isbn ( @{ $f->{f020} // [] } ) {
        push @rows, { kind => 'isbn', value => $_ } for @{ isbn_forms($isbn) };
    }
    for my $issn ( @{ $f->{f022} // [] } ) {
        push @rows, { kind => 'issn', value => $_ } for @{ issn_forms($issn) };
    }
    my %seen;
    return [ grep { !$seen{"$_->{kind}\0$_->{value}"}++ } @rows ];
}

1;
