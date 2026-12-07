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
use C4::Languages;
use Koha::BackgroundJobs;
use Koha::DateUtils;
use Koha::Logger;
use JSON qw( decode_json );
use Try::Tiny;

use Koha::Plugin::Com::OpenFifth::LibrisServices::I18N qw( translator );
use Koha::Plugin::Com::OpenFifth::LibrisServices::Index;
use Koha::Plugin::Com::OpenFifth::LibrisServices::Settings;

our $VERSION         = '0.1.1';
our $MINIMUM_VERSION = "25.11.00.000";

our $metadata = {
    name      => 'Libris Services',
    namespace => 'librisservices',
    author    => 'OpenFifth',

    # Koha's plugin management screen only renders the fields above and below,
    # not 'license', so the licence is also stated in the description.
    description =>
        'Answers Libris loan-status requests and redirects from an identifier index kept by the plugin. Licensed under AGPL-3.0-or-later.',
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

sub api_namespace { return 'librisservices' }

=head2 configure

Item filters, the identifier index (count and a rebuild button) and the Apache
rewrite lines for the old addresses.

The forms POST an C<op> of C<cud-save> or C<cud-rebuild>. Koha's CSRF middleware
requires a token on a POST whose C<op> starts with C<cud->, but it only looks at
POSTs, so this method acts on nothing else: a GET (a link, an image tag on some
other page) must not be able to change the settings or queue a job.

=cut

sub configure {
    my ( $self, $args ) = @_;
    my $cgi      = $self->{cgi};
    my $settings = Koha::Plugin::Com::OpenFifth::LibrisServices::Settings->new($self);

    my $op = ( $cgi->request_method // '' ) eq 'POST' ? ( $cgi->param('op') // '' ) : '';

    my ( $saved, $job_id );
    if ( $op eq 'cud-save' ) {
        $settings->set(
            include_hidden    => scalar $cgi->param('include_hidden'),
            include_withdrawn => scalar $cgi->param('include_withdrawn'),
        );
        $saved = 1;
    }
    $job_id = $self->rebuild_enqueue if $op eq 'cud-rebuild';

    # The addresses to give Libris are built from OPACBaseURL; with it unset the page shows a placeholder
    my $opac_base_url = C4::Context->preference('OPACBaseURL') // '';
    $opac_base_url =~ s{/+$}{};
    my $libris_host = 'https://your-opac-address';

    my $template = $self->get_template( { file => 'templates/configure.tt' } );
    $template->param(
        lt                => $self->_translator,
        opac_base_url     => $opac_base_url,
        libris_host       => $libris_host,
        libris_base       => ( $opac_base_url || $libris_host ) . '/api/v1/contrib/' . $self->api_namespace,
        include_hidden    => $settings->include_hidden,
        include_withdrawn => $settings->include_withdrawn,
        index_ready       => $settings->index_ready,
        indexed_count     => Koha::Plugin::Com::OpenFifth::LibrisServices::Index->count,
        saved             => $saved,
        job_id            => $job_id,
    );
    $self->output_html( $template->output() );
    return;
}

sub api_routes {
    my ($self) = @_;
    return decode_json( $self->mbf_read('api/openapi.json') );
}

sub background_tasks {
    return { rebuild => 'Koha::Plugin::Com::OpenFifth::LibrisServices::BackgroundJob::Rebuild' };
}

=head2 after_biblio_action

Keeps the identifier index current. A failure is logged and never reaches the
cataloguing action that triggered it.

=cut

sub after_biblio_action {
    my ( $self, $params ) = @_;
    my $index = 'Koha::Plugin::Com::OpenFifth::LibrisServices::Index';
    try {
        my $id = $params->{payload}->{biblio_id};
        if ( ( $params->{action} // '' ) eq 'delete' ) {
            $index->delete_for_biblio($id);
        } else {
            $index->reindex_biblio($id);
        }
    } catch {
        Koha::Logger->get->error("LibrisServices: could not update the identifier index: $_");
    };
    return;
}

# The staff user's language, for the configuration page
sub _translator {
    my ($self) = @_;
    return translator( C4::Languages::getlanguage( $self->{cgi} ) );
}

=head2 rebuild_enqueue

Queues a full rebuild of the identifier index and returns the job id. A rebuild
that is already waiting, or started within the last day, is reused.

=cut

sub rebuild_enqueue {
    my ($self) = @_;

    # A worker restarted mid-rebuild leaves its job in 'started' for good, so a job that
    # started more than a day ago is not waited for.
    my $pending = Koha::BackgroundJobs->search(
        {
            type => 'plugin_librisservices_rebuild',
            -or => [ { status => 'new' }, { status => 'started', started_on => { '>' => \'NOW() - INTERVAL 1 DAY' } } ],
        },
        { order_by => { -asc => 'id' }, rows => 1 }
    )->next;
    return $pending->id if $pending;
    require Koha::Plugin::Com::OpenFifth::LibrisServices::BackgroundJob::Rebuild;
    return Koha::Plugin::Com::OpenFifth::LibrisServices::BackgroundJob::Rebuild->new->enqueue( {} );
}

sub install {
    my ( $self, $args ) = @_;
    Koha::Plugin::Com::OpenFifth::LibrisServices::Index->create_table;
    $self->_queue_first_rebuild;
    return 1;
}

sub upgrade {
    my ( $self, $args ) = @_;

    # Table changes in later versions go here, guarded by the plugin's stored version.
    Koha::Plugin::Com::OpenFifth::LibrisServices::Index->create_table;
    $self->_queue_first_rebuild;
    return 1;
}

# Until the first rebuild has completed the routes answer 503, so make sure one is on its way.
# A failure to queue it must not stop the plugin installing: the configure page has a button.
sub _queue_first_rebuild {
    my ($self) = @_;
    try {
        $self->rebuild_enqueue
            unless Koha::Plugin::Com::OpenFifth::LibrisServices::Settings->new($self)->index_ready;
    } catch {
        Koha::Logger->get->error("LibrisServices: could not queue the first rebuild: $_");
    };
    return;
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
