# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Copyright 2026 Open Fifth
#
# This program is free software: you can redistribute it and/or modify it
# under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or (at your
# option) any later version. See the LICENSE file for the full text.

package Koha::Plugin::Com::OpenFifth::LibrisServices::Controllers::Services;

use Modern::Perl;

use Mojo::Base 'Mojolicious::Controller';

use C4::Context;

use Koha::Plugin::Com::OpenFifth::LibrisServices;
use Koha::Plugin::Com::OpenFifth::LibrisServices::Index;
use Koha::Plugin::Com::OpenFifth::LibrisServices::Items;
use Koha::Plugin::Com::OpenFifth::LibrisServices::Settings;
use Koha::Plugin::Com::OpenFifth::LibrisServices::Xml;

=head1 NAME

Koha::Plugin::Com::OpenFifth::LibrisServices::Controllers::Services - the Libris routes

=head1 DESCRIPTION

Thin: finds the record, then hands over to C<Items> and C<Xml>, or builds a
redirect. All three routes are open, because Libris cannot log in.

=cut

sub _first {
    my @values = grep { defined && length } @_;
    return $values[0];
}

# Returns ($biblionumber, $settings), or renders the error response and returns nothing
sub _find {
    my ($c) = @_;

    my $plugin   = Koha::Plugin::Com::OpenFifth::LibrisServices->new;
    my $settings = Koha::Plugin::Com::OpenFifth::LibrisServices::Settings->new($plugin);

    unless ( $settings->index_ready ) {

        # 503, not 404: Libris reads 404 as "no such record"
        $c->res->headers->header( 'Retry-After' => 300 );
        $c->res->headers->cache_control('no-store');
        $c->render( status => 503, text => 'The identifier index is being built. Try again later.' );
        return;
    }

    my $q   = $c->req->query_params;
    my %ids = (
        bibid     => _first( $q->param('bibid'), $q->param('libris_bibid') ),
        libris_99 => _first( $q->param('libris_99') ),
        isbn      => _first( $q->param('isbn') ),
        issn      => _first( $q->param('issn') ),
    );

    unless ( grep { defined } values %ids ) {
        $c->render( status => 400, text => 'No search parameter' );
        return;
    }

    my $biblionumber = Koha::Plugin::Com::OpenFifth::LibrisServices::Index->find( \%ids );
    unless ( defined $biblionumber ) {
        $c->render( status => 404, text => '' );
        return;
    }
    return ( $biblionumber, $settings );
}

sub _redirect {
    my ( $c, $path ) = @_;
    my $base = C4::Context->preference('OPACBaseURL') // '';
    $base =~ s{/+$}{};
    $c->res->code(301);
    $c->res->headers->location( $base . $path );
    return $c->rendered(301);
}

=head2 loan_status

C<GET /api/v1/contrib/librisservices/loan-status>

=cut

sub loan_status {
    my $c = shift->openapi->valid_input or return;

    my ( $biblionumber, $settings ) = _find($c) or return;

    my $q     = $c->req->query_params;
    my $items = Koha::Plugin::Com::OpenFifth::LibrisServices::Items->new($settings)->item_hashes(
        $biblionumber,
        {
            branchcode => $q->param('branchcode'), categorycode => $q->param('categorycode'),
            policy     => $q->param('policy')
        }
    );

    # render() returns UTF-8 bytes already carrying their declaration
    $c->res->headers->cache_control('no-store');
    $c->res->headers->content_type('application/xml; charset=UTF-8');
    return $c->render( status => 200, data => Koha::Plugin::Com::OpenFifth::LibrisServices::Xml::render($items) );
}

=head2 redirect_bibitem

C<GET /api/v1/contrib/librisservices/redirect-bibitem>

=cut

sub redirect_bibitem {
    my $c              = shift->openapi->valid_input or return;
    my ($biblionumber) = _find($c)                   or return;
    return _redirect( $c, "/bib/$biblionumber" );
}

=head2 redirect_reserve

C<GET /api/v1/contrib/librisservices/redirect-reserve>

=cut

sub redirect_reserve {
    my $c              = shift->openapi->valid_input or return;
    my ($biblionumber) = _find($c)                   or return;
    return _redirect( $c, "/cgi-bin/koha/opac-reserve.pl?biblionumber=$biblionumber" );
}

1;

__END__

=head1 LICENSE

Copyright 2026 Open Fifth. AGPL-3.0-or-later; see the F<LICENSE> file.

=cut
