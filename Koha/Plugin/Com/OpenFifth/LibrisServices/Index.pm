# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Copyright 2026 Open Fifth
#
# This program is free software: you can redistribute it and/or modify it
# under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or (at your
# option) any later version. See the LICENSE file for the full text.

package Koha::Plugin::Com::OpenFifth::LibrisServices::Index;

use Modern::Perl;

use C4::Context;
use Koha::Biblios;
use Koha::Database;
use Koha::Logger;
use Time::HiRes qw( usleep );
use Try::Tiny;

use Koha::Plugin::Com::OpenFifth::LibrisServices::Identifiers qw( isbn_forms issn_forms rows_from_fields );
use Koha::Plugin::Com::OpenFifth::LibrisServices::Settings;

use constant TABLE => 'koha_plugin_com_openfifth_librisservices_ids';

# Longer than this cannot be matched and would not fit the column
use constant MAX_VALUE => 64;

# How many biblios one rebuild step handles. A package variable so tests can shrink it.
our $BATCH_SIZE = 500;

# A rebuild runs next to librarians saving records, so a biblio can hit a lock conflict
our $ATTEMPTS = 3;

=head1 NAME

Koha::Plugin::Com::OpenFifth::LibrisServices::Index - the identifier lookup table

=head1 DESCRIPTION

One plugin-owned table maps a biblio to the identifiers Libris asks about
(C<bibid>, C<libris99>, C<isbn>, C<issn>). Deleting a biblio removes its rows
through the foreign key.

=cut

sub table_name { return TABLE }

sub _table_exists {
    my ($class) = @_;
    my ($found) = C4::Context->dbh->selectrow_array(
        'SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name = ?',
        undef, TABLE
    );
    return $found ? 1 : 0;
}

# Does nothing when the table exists: any DDL commits the open transaction, and Koha
# runs install whenever it first loads the plugin, which may be in the middle of one.
sub create_table {
    my ($class) = @_;
    return 1 if $class->_table_exists;
    C4::Context->dbh->do( sprintf <<'SQL', TABLE );
CREATE TABLE IF NOT EXISTS `%s` (
    `biblionumber` INT(11) NOT NULL,
    `kind` ENUM('bibid','libris99','isbn','issn') NOT NULL,
    `value` VARCHAR(64) NOT NULL,
    KEY `kind_value` (`kind`, `value`),
    KEY `biblionumber` (`biblionumber`),
    CONSTRAINT `librisservices_ids_biblio` FOREIGN KEY (`biblionumber`)
        REFERENCES `biblio` (`biblionumber`) ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
SQL
    return 1;
}

sub drop_table {
    my ($class) = @_;
    C4::Context->dbh->do( sprintf 'DROP TABLE IF EXISTS `%s`', TABLE );
    return 1;
}

sub count {
    my ($class) = @_;
    my ($n)     = C4::Context->dbh->selectrow_array( sprintf 'SELECT COUNT(*) FROM `%s`', TABLE );
    return $n;
}

sub delete_for_biblio {
    my ( $class, $biblionumber ) = @_;
    C4::Context->dbh->do( sprintf( 'DELETE FROM `%s` WHERE biblionumber = ?', TABLE ), undef, $biblionumber );
    return;
}

sub replace_for_biblio {
    my ( $class, $biblionumber, $rows ) = @_;
    my $dbh = C4::Context->dbh;
    Koha::Database->new->schema->txn_do(
        sub {
            $class->delete_for_biblio($biblionumber);
            my $sth = $dbh->prepare( sprintf 'INSERT INTO `%s` (biblionumber, kind, value) VALUES (?, ?, ?)', TABLE );
            for my $row ( @{$rows} ) {
                next if length( $row->{value} ) > MAX_VALUE;
                $sth->execute( $biblionumber, $row->{kind}, $row->{value} );
            }
        }
    );
    return;
}

=head2 reindex_biblio

    Index->reindex_biblio($biblionumber);

Reads the record and replaces its rows, in one transaction that first locks the
C<biblio> row. Every writer (the cataloguing hook and the rebuild) takes the
biblio row before the index rows, which is the order Koha's own transactions
take them in (an import holds the biblio row and then runs the hook), so the
two cannot deadlock; and because the record is read only once the lock is held, a
rebuild cannot overwrite a newer save with rows from an older version of the record.

=cut

sub reindex_biblio {
    my ( $class, $biblionumber ) = @_;
    Koha::Database->new->schema->txn_do(
        sub {
            C4::Context->dbh->selectrow_array(
                'SELECT biblionumber FROM biblio WHERE biblionumber = ? FOR UPDATE',
                undef, $biblionumber
            );
            $class->replace_for_biblio( $biblionumber, $class->rows_for_biblio($biblionumber) );
        }
    );
    return;
}

=head2 rows_for_biblio

    my $rows = Index->rows_for_biblio($biblionumber);

Reads the record's 001, 003, 020 C<$a> and C<$z>, and 022 C<$a>. Empty when the
biblio or its record cannot be read.

=cut

sub rows_for_biblio {
    my ( $class, $biblionumber ) = @_;
    my $biblio = Koha::Biblios->find($biblionumber) or return [];
    my $record = try { $biblio->metadata->record }  or return [];

    my $data = sub { my $f = $record->field( $_[0] ); return $f ? $f->data : undef };
    my @f020 = map {
        my $f = $_;
        map { $_->[1] } grep { $_->[0] =~ /^[az]$/ } $f->subfields
    } $record->field('020');
    my @f022 = map { $_->subfield('a') // () } $record->field('022');

    return rows_from_fields( { f001 => $data->('001'), f003 => $data->('003'), f020 => \@f020, f022 => \@f022 } );
}

=head2 find

    my $biblionumber = Index->find({ bibid => ..., libris_99 => ..., isbn => ..., issn => ... });

Tries the identifiers in that order and returns the lowest matching
biblionumber for the first kind that matches, or undef. ISBN and ISSN values
are expanded to every stored form first.

=cut

sub find {
    my ( $class, $params ) = @_;
    my $trim  = sub { defined $_[0] ? $_[0] =~ s/^\s+|\s+$//gr : undef };
    my @tries = (
        [ bibid    => [ grep { defined && length } $trim->( $params->{bibid} ) ] ],
        [ libris99 => [ grep { defined && length } $trim->( $params->{libris_99} ) ] ],
        [ isbn     => isbn_forms( $params->{isbn} ) ],
        [ issn     => issn_forms( $params->{issn} ) ],
    );
    my $dbh = C4::Context->dbh;
    for my $try (@tries) {
        my ( $kind, $values ) = @{$try};
        next unless @{$values};
        my $placeholders = join ',', ('?') x @{$values};
        my ($n) = $dbh->selectrow_array(
            sprintf( 'SELECT MIN(biblionumber) FROM `%s` WHERE kind = ? AND value IN (%s)', TABLE, $placeholders ),
            undef, $kind, @{$values}
        );
        return $n if defined $n;
    }
    return undef;
}

=head2 biblio_count

The number of biblios, used as the size of a rebuild job.

=cut

sub biblio_count {
    my ($class) = @_;
    my ($n)     = C4::Context->dbh->selectrow_array('SELECT COUNT(*) FROM biblio');
    return $n;
}

=head2 rebuild_all

    my $result = Index->rebuild_all(sub { my ($done, $total) = @_; ... });
    # { indexed => 446, failed => [ 1234 ] }

Re-reads every biblio in batches of C<$BATCH_SIZE>, calling the progress
callback after each batch, and finally marks the index ready (not when nothing at all
could be indexed). It runs next to
librarians saving records, so a biblio that hits a lock conflict (deadlock or
lock wait timeout) is retried up to C<$ATTEMPTS> times, and one that still
fails, or fails any other way, is logged and listed in C<failed>: one record
must not stop the rest being indexed.

=cut

sub _reindex_biblio {
    my ( $class, $biblionumber ) = @_;
    for my $attempt ( 1 .. $ATTEMPTS ) {
        my $error;
        try {
            $class->reindex_biblio($biblionumber);
        } catch {
            $error = $_;
        };
        return 1 unless defined $error;

        my $retry = $attempt < $ATTEMPTS && $error =~ /deadlock|lock wait timeout/i;
        Koha::Logger->get->error("LibrisServices: could not index biblio $biblionumber (attempt $attempt): $error")
            unless $retry;
        return 0 unless $retry;
        usleep( 200_000 * $attempt );
    }
    return 0;
}

sub rebuild_all {
    my ( $class, $progress ) = @_;
    $progress //= sub { };
    my $dbh   = C4::Context->dbh;
    my $total = $class->biblio_count;
    my $done  = 0;
    my $last  = 0;
    my @failed;

    while (1) {
        my $ids = $dbh->selectcol_arrayref(
            'SELECT biblionumber FROM biblio WHERE biblionumber > ? ORDER BY biblionumber LIMIT ?', undef, $last,
            $BATCH_SIZE
        );
        last unless @{$ids};
        $class->_reindex_biblio($_) or push @failed, $_ for @{$ids};
        $last = $ids->[-1];
        $done += @{$ids};
        $total = $done if $done > $total;
        $progress->( $done, $total );
    }

    require Koha::Plugin::Com::OpenFifth::LibrisServices;

    # If every biblio failed (the table is missing, no permission) the index is empty, and
    # calling it ready would turn every request into a 404, which Libris reads as "no such record".
    my $indexed = $done - @failed;
    Koha::Plugin::Com::OpenFifth::LibrisServices::Settings->new( Koha::Plugin::Com::OpenFifth::LibrisServices->new )
        ->mark_index_ready(1)
        unless @failed && !$indexed;
    return { indexed => $indexed, failed => \@failed };
}

1;
