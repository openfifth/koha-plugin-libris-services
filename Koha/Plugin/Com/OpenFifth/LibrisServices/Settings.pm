# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Copyright 2026 Open Fifth
#
# This program is free software: you can redistribute it and/or modify it
# under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or (at your
# option) any later version. See the LICENSE file for the full text.

package Koha::Plugin::Com::OpenFifth::LibrisServices::Settings;

use Modern::Perl;

=head1 NAME

Koha::Plugin::Com::OpenFifth::LibrisServices::Settings - the plugin's stored settings

=head1 DESCRIPTION

A thin wrapper over the plugin's C<store_data> and C<retrieve_data>. Both item
filters default to off; C<index_ready> says whether the first full rebuild of
the identifier index has completed.

=cut

sub new {
    my ( $class, $plugin ) = @_;
    return bless { plugin => $plugin }, $class;
}

sub _get {
    my ( $self, $key ) = @_;
    return $self->{plugin}->retrieve_data($key) ? 1 : 0;
}

sub _put {
    my ( $self, %values ) = @_;
    $self->{plugin}->store_data( { map { $_ => ( $values{$_} ? 1 : 0 ) } keys %values } );
    return;
}

sub include_hidden    { return $_[0]->_get('include_hidden') }
sub include_withdrawn { return $_[0]->_get('include_withdrawn') }
sub index_ready       { return $_[0]->_get('index_ready') }

sub set {
    my ( $self, %args ) = @_;
    $self->_put( map { $_ => $args{$_} } grep { exists $args{$_} } qw( include_hidden include_withdrawn ) );
    return;
}

sub mark_index_ready {
    my ( $self, $ready ) = @_;
    $self->_put( index_ready => $ready );
    return;
}

1;
