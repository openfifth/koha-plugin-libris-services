# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Copyright 2026 Open Fifth
#
# This program is free software: you can redistribute it and/or modify it
# under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or (at your
# option) any later version. See the LICENSE file for the full text.

package Koha::Plugin::Com::OpenFifth::LibrisServices::Status;

use Modern::Perl;
use utf8;

use Exporter 'import';
our @EXPORT_OK = qw( status loan_policy );

=head1 NAME

Koha::Plugin::Com::OpenFifth::LibrisServices::Status - Libris status texts

=head1 DESCRIPTION

Pure functions, no Koha dependency. The Swedish wording is byte-identical to
the KohaServices code this plugin replaces, including its leading space before
"reserverad": Libris may parse these texts, and the spec does not say it does
not. Keep every string here.

An item is a plain hash: C<date_due>, C<n_reservations>, C<notforloan>,
C<notloan_label>, C<itemlost>, C<lost_label>, C<itemlost_on>, C<damaged>,
C<damaged_label>, C<restricted>, C<restricted_label>, C<itemtype_description>.

=cut

use constant {
    ON_LOAN     => 'Utlånad',
    RETURN_DATE => 'Åter: ',
    LOST_DATE   => 'Förlorad den: ',
    AVAILABLE   => 'Tillgänglig',
    FALLBACK    => 'Lånas ut',
};

sub _reserved {
    my ($item) = @_;
    my $n = $item->{n_reservations} // 0;
    return $n > 0 ? " reserverad med $n på kö." : '';
}

sub _date { return substr( $_[0], 0, 10 ) }

=head2 status

    my ($status, $date_description, $date) = status($item);

=cut

sub status {
    my ($item) = @_;
    my $reserved = _reserved($item);

    return ( ON_LOAN . $reserved,    RETURN_DATE, _date( $item->{date_due} ) ) if defined $item->{date_due};
    return ( $item->{notloan_label}, '',          '' ) if $item->{notforloan} && defined $item->{notloan_label};
    if ( $item->{itemlost} && defined $item->{lost_label} ) {
        return ( $item->{lost_label}, LOST_DATE, _date( $item->{itemlost_on} ) ) if defined $item->{itemlost_on};
        return ( $item->{lost_label}, '',        '' );
    }
    return ( $item->{damaged_label}, '', '' ) if $item->{damaged} && defined $item->{damaged_label};
    return ( $reserved,              '', '' ) if $reserved ne '';
    return ( AVAILABLE,              '', '' );
}

=head2 loan_policy

    my $text = loan_policy($item, { policy => 'itemtype', loan_text => '28 dagar' });

=cut

sub loan_policy {
    my ( $item, $opts ) = @_;
    $opts //= {};

    return $item->{notloan_label}    if $item->{notforloan} && defined $item->{notloan_label};
    return $item->{restricted_label} if $item->{restricted} && defined $item->{restricted_label};
    return $item->{itemtype_description}
        if defined $opts->{policy} && $opts->{policy} eq 'itemtype' && defined $item->{itemtype_description};
    return $opts->{loan_text} if defined $opts->{loan_text};
    return FALLBACK;
}

1;
