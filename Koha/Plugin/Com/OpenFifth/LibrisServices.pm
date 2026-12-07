# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Copyright 2026 Open Fifth
#
# This program is free software: you can redistribute it and/or modify it
# under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or (at your
# option) any later version.
#
# This program is distributed in the hope that it will be useful, but WITHOUT
# ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
# FITNESS FOR A PARTICULAR PURPOSE. See the GNU Affero General Public License
# for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with this program. If not, see <https://www.gnu.org/licenses/>.

package Koha::Plugin::Com::OpenFifth::LibrisServices;

use Modern::Perl;

use base qw(Koha::Plugins::Base);

use C4::Context;
use Koha::DateUtils;

use Koha::Plugin::Com::OpenFifth::LibrisServices::Index;

our $VERSION         = '0.0.0';
our $MINIMUM_VERSION = "25.11.00.000";

our $metadata = {
    name            => 'Libris Services',
    author          => 'OpenFifth',
    # Koha's plugin management screen only renders the fields above and below,
    # not 'license', so the licence is also stated in the description.
    description     => 'Answers Libris loan-status requests and redirects from an identifier index kept by the plugin. Licensed under AGPL-3.0-or-later.',
    date_authored   => '2026-12-07',
    date_updated    => '2026-12-07',
    minimum_version => $MINIMUM_VERSION,
    maximum_version => undef,
    version         => $VERSION,
    license         => 'AGPL-3.0-or-later',
    license_url     => 'https://www.gnu.org/licenses/agpl-3.0.html',
};

sub new {
    my ( $class, $args ) = @_;

    $args->{'metadata'} = $metadata;
    $args->{'metadata'}->{'class'} = $class;

    my $self = $class->SUPER::new($args);

    return $self;
}

sub install {
    my ( $self, $args ) = @_;
    return Koha::Plugin::Com::OpenFifth::LibrisServices::Index->create_table;
}

sub upgrade {
    my ( $self, $args ) = @_;

    # Table changes in later versions go here, guarded by the plugin's stored version.
    return Koha::Plugin::Com::OpenFifth::LibrisServices::Index->create_table;
}

sub uninstall {
    my ( $self, $args ) = @_;
    return Koha::Plugin::Com::OpenFifth::LibrisServices::Index->drop_table;
}

1;

__END__

=head1 NAME

Koha::Plugin::Com::OpenFifth::LibrisServices - Libris Services

=head1 LICENSE

Copyright 2026 Open Fifth

This program is free software: you can redistribute it and/or modify it under
the terms of the GNU Affero General Public License as published by the Free
Software Foundation, either version 3 of the License, or (at your option) any
later version. See the F<LICENSE> file for the full text.

=cut
