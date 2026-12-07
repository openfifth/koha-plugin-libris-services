# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Copyright 2026 Open Fifth
#
# This program is free software: you can redistribute it and/or modify it
# under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or (at your
# option) any later version. See the LICENSE file for the full text.

package Koha::Plugin::Com::OpenFifth::LibrisServices::LoanPolicy;

use Modern::Perl;
use utf8;

use Exporter 'import';
our @EXPORT_OK = qw( loan_text );

=head1 NAME

Koha::Plugin::Com::OpenFifth::LibrisServices::LoanPolicy - the loan-length text shown to Libris

=head1 DESCRIPTION

Pure function, no Koha dependency. Builds text such as C<28 dagar> or
C<14 dagar eller 28 dagar> from circulation rules.

=head2 loan_text

    my $text = loan_text(\@rules, { itemtype => 'BK', branchcodes => ['A'], categorycodes => ['ST'] });

Each rule is C<< { branchcode, categorycode, itemtype, issuelength, lengthunit } >>
where C<*> means any. Returns undef when no rule applies.

=cut

sub _any_of {
    my ( $value, $wanted ) = @_;
    return 1 if $value eq '*';
    return scalar grep { $_ eq $value } @{$wanted};
}

# Koha treats a rule with no unit as days (C4::Circulation), so only an explicit 'hours' is hours
sub _hours_unit { return ( $_[0]->{lengthunit} // '' ) eq 'hours' }

sub _hours {
    my ($rule) = @_;
    return $rule->{issuelength} * ( _hours_unit($rule) ? 1 : 24 );
}

sub _label {
    my ($rule) = @_;
    my $n      = $rule->{issuelength};
    my $plural = $n != 1;
    return "$n "
        . (
        _hours_unit($rule) ? ( $plural ? 'timmar' : 'timma' ) : ( $plural ? 'dagar' : 'dag' ) );
}

sub loan_text {
    my ( $rules, $opts ) = @_;
    $opts //= {};
    my $itemtype = $opts->{itemtype};
    my $branches = $opts->{branchcodes};
    my $cats     = $opts->{categorycodes};

    my @r = grep { $_->{issuelength} } @{$rules};
    @r = grep { defined $itemtype ? _any_of( $_->{itemtype}, [$itemtype] ) : 1 } @r;
    @r = grep { _any_of( $_->{categorycode} // '*', $cats ) } @r     if $cats     && @{$cats};
    @r = grep { _any_of( $_->{branchcode}   // '*', $branches ) } @r if $branches && @{$branches};

    @r = grep { ( $_->{itemtype} // '*' ) ne '*' } @r if grep { ( $_->{itemtype} // '*' ) ne '*' } @r;
    if ( $branches && @{$branches} ) {
        @r = grep { ( $_->{branchcode} // '*' ) ne '*' } @r if grep { ( $_->{branchcode} // '*' ) ne '*' } @r;
    }

    my %by_label;
    $by_label{ _label($_) } //= _hours($_) for @r;
    my @labels = sort { $by_label{$a} <=> $by_label{$b} or $a cmp $b } keys %by_label;
    return undef unless @labels;
    return $labels[0] if @labels == 1;
    my $last = pop @labels;
    return join( ', ', @labels ) . ' eller ' . $last;
}

1;
