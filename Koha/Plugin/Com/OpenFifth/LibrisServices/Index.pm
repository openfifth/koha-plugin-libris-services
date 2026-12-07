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
use Koha::Database;

use constant TABLE => 'koha_plugin_com_openfifth_librisservices_ids';

# Longer than this cannot be matched and would not fit the column
use constant MAX_VALUE => 64;

=head1 NAME

Koha::Plugin::Com::OpenFifth::LibrisServices::Index - the identifier lookup table

=head1 DESCRIPTION

One plugin-owned table maps a biblio to the identifiers Libris asks about
(C<bibid>, C<libris99>, C<isbn>, C<issn>). Deleting a biblio removes its rows
through the foreign key.

=cut

sub table_name { return TABLE }

sub create_table {
    my ($class) = @_;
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
    my ($n) = C4::Context->dbh->selectrow_array( sprintf 'SELECT COUNT(*) FROM `%s`', TABLE );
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

1;
