# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Copyright 2026 Open Fifth
#
# This program is free software: you can redistribute it and/or modify it
# under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or (at your
# option) any later version. See the LICENSE file for the full text.

package Koha::Plugin::Com::OpenFifth::LibrisServices::BackgroundJob::Rebuild;

use Modern::Perl;

use Koha::Logger;
use Try::Tiny;

use Koha::Plugin::Com::OpenFifth::LibrisServices::Index;

use base 'Koha::BackgroundJob';

=head1 NAME

Koha::Plugin::Com::OpenFifth::LibrisServices::BackgroundJob::Rebuild - rebuild the identifier index

=head2 job_type

The key Koha derives from the plugin's C<background_tasks>: C<plugin_librisservices_rebuild>.

=cut

sub job_type { return 'plugin_librisservices_rebuild' }

sub enqueue {
    my ($self) = @_;
    return $self->SUPER::enqueue(
        {
            job_size  => Koha::Plugin::Com::OpenFifth::LibrisServices::Index->biblio_count,
            job_args  => {},
            job_queue => 'long_tasks',
        }
    );
}

sub process {
    my ( $self, $args ) = @_;
    return if $self->status eq 'cancelled';
    $self->start;

    my $size = $self->size;
    try {
        my $indexed = Koha::Plugin::Com::OpenFifth::LibrisServices::Index->rebuild_all(
            sub {
                my ($done) = @_;
                $self->progress( $done > $size ? $size : $done )->store;
            }
        );
        $self->finish( { indexed => $indexed } );
    } catch {
        Koha::Logger->get->error("LibrisServices: rebuild failed: $_");
        $self->status('failed')->store;
        $self->finish( { error => "$_" } );
    };
    return;
}

1;
