# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Copyright 2026 Open Fifth
#
# This program is free software: you can redistribute it and/or modify it
# under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or (at your
# option) any later version. See the LICENSE file for the full text.

package Koha::Plugin::Com::OpenFifth::LibrisServices::Xml;

use Modern::Perl;

use XML::LibXML;

use Exporter 'import';
our @EXPORT_OK = qw( render );

use constant XSI        => 'http://www.w3.org/2001/XMLSchema-instance';
use constant SCHEMA_URL => 'http://appl.libris.kb.se/LIBRISItem.xsd';

my @FIELDS = qw( Call_No Location UniqueItemId Status Status_Date_Description Status_Date Loan_Policy );

=head1 NAME

Koha::Plugin::Com::OpenFifth::LibrisServices::Xml - the Libris Item_Information document

=head2 render

    my $bytes = render(\@items);

Each item is a hash with the keys C<Call_No>, C<Location>, C<UniqueItemId>,
C<Status>, C<Status_Date_Description>, C<Status_Date> and C<Loan_Policy>.
C<Item_No> is assigned here, from 1. An undefined value gives an empty
element. Returns UTF-8 B<bytes> (what C<toString> gives), already carrying the
UTF-8 declaration: the caller must not encode it again.

=cut

sub render {
    my ($items) = @_;

    my $doc  = XML::LibXML::Document->new( '1.0', 'UTF-8' );
    my $root = $doc->createElement('Item_Information');
    $root->setNamespace( XSI, 'xsi', 0 );
    $root->setAttributeNS( XSI, 'noNamespaceSchemaLocation', SCHEMA_URL );
    $doc->setDocumentElement($root);

    my $n = 1;
    for my $item ( @{$items} ) {
        my $el = $root->appendChild( $doc->createElement('Item') );
        for my $name ( 'Item_No', @FIELDS ) {
            my $value = $name eq 'Item_No' ? $n : $item->{$name};
            my $child = $el->appendChild( $doc->createElement($name) );
            my $text  = $value // '';

            # XML 1.0 cannot carry most control characters: one in a call number would make the
            # whole document unparseable for Libris, so they are dropped
            $text =~ s/[^\x09\x0A\x0D\x20-\x{D7FF}\x{E000}-\x{FFFD}\x{10000}-\x{10FFFF}]//g;
            $child->appendText($text);
        }
        $n++;
    }
    return $doc->toString;
}

1;
