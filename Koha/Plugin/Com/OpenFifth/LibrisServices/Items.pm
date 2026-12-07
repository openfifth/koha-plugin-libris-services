# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Copyright 2026 Open Fifth
#
# This program is free software: you can redistribute it and/or modify it
# under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or (at your
# option) any later version. See the LICENSE file for the full text.

package Koha::Plugin::Com::OpenFifth::LibrisServices::Items;

use Modern::Perl;

use C4::Context;
use Koha::AuthorisedValues;
use Koha::Biblios;
use Koha::CirculationRules;
use Koha::Checkouts;
use Koha::Holds;
use Koha::ItemTypes;
use Koha::Items;
use Koha::Libraries;

use Koha::Plugin::Com::OpenFifth::LibrisServices::LoanPolicy;
use Koha::Plugin::Com::OpenFifth::LibrisServices::Status;

=head1 NAME

Koha::Plugin::Com::OpenFifth::LibrisServices::Items - the items of a biblio as Libris sees them

=head2 new

    my $items = Items->new($settings);

C<$settings> is a L<Koha::Plugin::Com::OpenFifth::LibrisServices::Settings>.

=head2 item_hashes

    my $list = $items->item_hashes($biblionumber, { branchcode => 'A,B', categorycode => 'ST', policy => 'itemtype' });

One plain hash per listed item, with the keys the XML builder wants. Withdrawn
items and items hidden in the OPAC are left out unless the settings include them.

=cut

sub new {
    my ( $class, $settings ) = @_;
    return bless { settings => $settings }, $class;
}

sub _split {
    return grep { length } split /,/, $_[0] // '';
}

# category => value => label (the OPAC description when there is one)
sub _labels {
    my ( $class, $category ) = @_;
    my %label;
    for my $av ( Koha::AuthorisedValues->search( { category => $category } )->as_list ) {
        my $opac = $av->lib_opac;
        $label{ $av->authorised_value } = ( defined $opac && length $opac ) ? $opac : $av->lib;
    }
    return \%label;
}

sub _rules_for {
    my ( $class, $itemtype ) = @_;
    my $rows = Koha::CirculationRules->search(
        {
            rule_name => [ 'issuelength',             'lengthunit' ],
            -or       => [ { itemtype => $itemtype }, { itemtype => undef } ],
        }
    );
    my %by_key;
    for my $row ( $rows->as_list ) {
        my %key  = map { $_ => $row->$_ // '*' } qw( branchcode categorycode itemtype );
        my $rule = $by_key{ join "\0", @key{qw( branchcode categorycode itemtype )} } //= {%key};
        $rule->{ $row->rule_name } = $row->rule_value;
    }
    return [ values %by_key ];
}

sub item_hashes {
    my ( $self, $biblionumber, $params ) = @_;
    $params //= {};
    my $settings = $self->{settings};

    my $biblio = Koha::Biblios->find($biblionumber) or return [];
    return []
        if !$settings->include_hidden
        && C4::Context->preference('OpacSuppression')
        && $biblio->opac_suppressed;

    my @branches   = _split( $params->{branchcode} );
    my @categories = _split( $params->{categorycode} );

    my $items = Koha::Items->search( { biblionumber => $biblionumber } );
    $items = $items->search( { holdingbranch => \@branches } ) if @branches;
    $items = $items->search( { withdrawn     => 0 } ) unless $settings->include_withdrawn;
    $items = $items->filter_by_visible_in_opac unless $settings->include_hidden;
    $items = $items->search( {}, { order_by => 'itemnumber' } );

    # A few keyed reads for the whole list, not queries per item: this route is open to the
    # world and a serial can have thousands of items.
    my @list = $items->as_list;
    my @ids  = map { $_->itemnumber } @list;
    my %due =
        @ids ? map { $_->itemnumber => $_->date_due } Koha::Checkouts->search( { itemnumber => \@ids } )->as_list : ();
    my %branch_name      = map { $_->branchcode => $_->branchname } Koha::Libraries->search->as_list;
    my %type_description = map { $_->itemtype   => $_->description } Koha::ItemTypes->search->as_list;
    my %labels           = map { $_             => $self->_labels($_) } qw( LOC LOST DAMAGED NOT_LOAN RESTRICTED );
    my $n_holds          = Koha::Holds->search( { biblionumber => $biblionumber } )->count;
    my $item_level       = C4::Context->preference('item-level_itypes');
    my $biblio_itemtype  = $biblio->biblioitem->itemtype;
    my %rules;

    my @result;
    for my $item (@list) {

        # What Koha::Item::effective_itemtype gives, without its query and its warning per item
        my $itype     = $item->itype;
        my $effective = $item_level && defined $itype && length $itype ? $itype : $biblio_itemtype;
        my $loan_text;
        if ( defined $effective ) {
            $rules{$effective} //= $self->_rules_for($effective);
            $loan_text = Koha::Plugin::Com::OpenFifth::LibrisServices::LoanPolicy::loan_text(
                $rules{$effective},
                { itemtype => $effective, branchcodes => \@branches, categorycodes => \@categories }
            );
        }

        my $plain = {
            date_due             => $due{ $item->itemnumber },
            n_reservations       => $n_holds,
            notforloan           => $item->notforloan,
            notloan_label        => $labels{NOT_LOAN}{ $item->notforloan // '' },
            itemlost             => $item->itemlost,
            lost_label           => $labels{LOST}{ $item->itemlost // '' },
            itemlost_on          => $item->itemlost_on,
            damaged              => $item->damaged,
            damaged_label        => $labels{DAMAGED}{ $item->damaged // '' },
            restricted           => $item->restricted,
            restricted_label     => $labels{RESTRICTED}{ $item->restricted // '' },
            itemtype_description => defined $effective ? $type_description{$effective} : undef,
        };

        my ( $status, $date_description, $date ) = Koha::Plugin::Com::OpenFifth::LibrisServices::Status::status($plain);

        # The column, not Koha::Item::holding_branch: that croaks when holdingbranch is NULL
        my $holding = $item->get_column('holdingbranch');
        my $branch  = defined $holding ? $branch_name{$holding} // '' : '';
        my $loc     = $labels{LOC}{ $item->location // '' }     // '';

        push @result, {
            Call_No                 => $item->itemcallnumber // '',
            Location                => $branch . ( $branch ne '' && $loc ne '' ? ', ' : '' ) . $loc,
            UniqueItemId            => $item->itemnumber,
            Status                  => $status,
            Status_Date_Description => $date_description,
            Status_Date             => $date,
            Loan_Policy             => Koha::Plugin::Com::OpenFifth::LibrisServices::Status::loan_policy(
                $plain, { policy => $params->{policy}, loan_text => $loan_text }
            ),
        };
    }
    return \@result;
}

1;
