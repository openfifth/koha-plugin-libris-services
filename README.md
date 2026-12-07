**English** · [Svenska](README.sv.md)

# Koha Libris Services

Answers the requests Libris makes to a library's Koha: the **loan status** of a record, and the two
redirects to a record's page and to its hold page in the OPAC. It replaces the KohaServices Plack apps
(`/loan-status`, `/redirect-bibitem`, `/redirect-reserve`) that earlier setups mounted into Koha, so a library
no longer needs a custom Koha branch for this.

Libris is the Swedish national union catalogue. It asks each library for the status of its copies by calling
an address with an identifier for the record; the XML format is defined by the National Library of Sweden.
This plugin finds the record in Koha, reads its items, and answers in that format.

![The Libris Services configuration page in the Koha staff interface: the addresses to give to Libris, the Apache rewrite lines for the old addresses, the item settings and the identifier index](docs/configure-page.png)

## Why a plugin

The KohaServices apps this replaces had to be wired into Koha itself: they were mounted in `plack.psgi`, which meant
running a customised Koha branch; they needed extra Perl modules installed on the server; and they relied on tables,
triggers and a function created by hand in the library's database.

This plugin needs none of that. It is **dependency free** and **installs as an ordinary Koha plugin** on a stock Koha:

- no changes to Koha's own files, so no custom Koha branch and nothing to carry through upgrades
- no extra Perl modules: it uses only what Koha already ships
- no hand-made database objects: the plugin creates and maintains its own table, and removes it if uninstalled
- installing, upgrading and removing it all happen on the plugin pages

## Requirements

- Koha 25.11 or later, with plugins enabled (`enable_plugins` in `koha-conf.xml`)
- A running background job worker: the identifier index is built by a background job
- The `/api/v1/contrib/librisservices/` addresses must be reachable from Libris, on the OPAC address Libris is configured with. They need no login, because Libris cannot log in.
- Records identified the way Libris expects: the Libris id in field 001 with source `SELIBR` or `SE-LIBR` in 003 (or `LIBRIS` for a Libris 99 number), and/or ISBN in 020, ISSN in 022

## Installing

1. Download the latest `.kpz` from the releases page and upload it under *Administration > Manage plugins*, then enable it.
2. Open the plugin's configuration page and press **Rebuild index**. Wait for the background job to finish
   (the page links to it). Until the first rebuild has completed, all three addresses answer **503** with a
   `Retry-After` header, which tells Libris to try again later rather than that the record does not exist.
3. Give Libris the new addresses. The configuration page shows them, ready to copy, in a blue box at the top
   (built from your `OPACBaseURL`): one for the loan status and one each for the link to the record and the link
   to place a hold. If Libris is to keep using its old addresses instead, add the rewrite lines shown in the yellow
   box below it to the OPAC virtual host, and reload Apache:

   ```apache
   RewriteEngine On
   RewriteRule ^/loan-status$ /api/v1/app.pl/api/v1/contrib/librisservices/loan-status [PT]
   RewriteRule ^/redirect-bibitem$ /api/v1/app.pl/api/v1/contrib/librisservices/redirect-bibitem [PT]
   RewriteRule ^/redirect-reserve$ /api/v1/app.pl/api/v1/contrib/librisservices/redirect-reserve [PT]
   ```

The target starts with `/api/v1/app.pl` because Koha's own rule for `/api` does not run after these (`PT` ends rewriting), and Plack serves the API only under that path.

Moving from the old services: install the plugin first and leave the old services serving, compare the answers
for a sample of real requests, then switch. `DEVELOPMENT.md` describes how (and includes a comparison script).

## The addresses

All three are `GET`, open, and take the same query parameters (all optional, but at least one identifier is needed):

| Parameter | Meaning |
| --- | --- |
| `bibid` (or `libris_bibid`) | Libris id: field 001 when 003 is `SELIBR` or `SE-LIBR` |
| `libris_99` | Libris 99 number: field 001 when 003 is `LIBRIS` |
| `isbn` | ISBN, in any common form (10 or 13 digits, with or without hyphens) |
| `issn` | ISSN, with or without the hyphen |
| `branchcode` | Only list items held at these branches (comma separated) |
| `categorycode` | Patron categories to consider for the loan length (comma separated) |
| `policy` | `itemtype` to show the item type as the loan policy |

`libris_isbn` and `libris_issn` are accepted and ignored, as they were before.

- `loan-status` answers with an `Item_Information` XML document (UTF-8), one `Item` per item.
- `redirect-bibitem` answers 301 to the record in the OPAC, `redirect-reserve` 301 to its hold page.
  When `OPACBaseURL` is set the redirect goes there.
- No identifier: 400. No matching record: 404. Index not built yet: 503.

The identifiers are tried in this order and the first that matches wins: `bibid`, `libris_99`, `isbn`,
`issn`. If several records share an identifier the one with the lowest record number is used.

## What Libris is told about each item

`Status` is the first of these that applies (the wording is the same as the earlier services used):

1. checked out: `Utlånad` (with ` reserverad med N på kö.` if the record has holds), with the due date
2. not for loan: the *Not for loan* authorised value's description
3. lost: the *Lost* description, with the date it was lost
4. damaged: the *Damaged* description
5. holds on the record: ` reserverad med N på kö.`
6. otherwise `Tillgänglig`

Descriptions use the OPAC description when there is one. `Location` is the holding branch, then the `LOC`
description. `Loan_Policy` is the not-for-loan or restricted description if there is one; otherwise, with
`policy=itemtype`, the item type's description; otherwise the loan length from the circulation rules
(`28 dagar`, `1 dag`, `12 timmar`, or `14 dagar eller 28 dagar` when there are several); otherwise `Lånas ut`.
Without a `categorycode`, the loan lengths of all patron categories are considered, so a library that
lends for different times to different categories will see several lengths listed.

## Settings

On the configuration page:

- **Include items hidden in the OPAC** (off by default): items hidden by `OpacHiddenItems`, and records
  suppressed in the OPAC, are left out of the loan status unless this is on.
- **Include withdrawn items** (off by default).

If every item is left out the answer is still a valid, empty `Item_Information`.

## How it differs from the earlier KohaServices setup

- Items hidden in the OPAC and withdrawn items are no longer reported (settings bring them back).
- `Loan_Policy` shows the loan length. The earlier services were meant to, but always fell through to `Lånas ut`.
- Records are found through an index the plugin keeps itself, kept up to date when records change, so
  no database triggers or functions are needed. ISBNs match in their 10 and 13 digit forms and ISSNs with
  and without the hyphen.
- When identifiers disagree the answer is deterministic (see the order above). `branchcode` only
  filters the items, it no longer affects which record is found.
- The XML is UTF-8, where the earlier services answered in ISO-8859-1.
- Items that have no holding branch are listed.

## Troubleshooting

- **503 from every address**: the index has not been built, or the background job worker is not running. Open the configuration page and rebuild.
- **404 for a record Libris says you have**: check its fields 001 and 003 (or 020/022). A record whose 003 is not `SELIBR`, `SE-LIBR` or `LIBRIS` cannot be found by `bibid` or `libris_99`.
- **400 for requests that worked before**: Koha refuses any query parameter a route does not declare, and a plugin cannot change that, whereas the old services ignored them. The parameters in the table above (and `libris_isbn`, `libris_issn`) are declared. If the address registered in Libris carries any other parameter, the request fails with 400: check the registered address, and see `DEVELOPMENT.md` for how to compare real requests before switching.
- **Records added outside Koha** (direct database imports, for instance) are not indexed until you rebuild.
- **The addresses answer on the staff address but not on the OPAC address**: your OPAC virtual host restricts `/api`. Allow `/api/v1/contrib/librisservices/`.
- Errors are written to Koha's normal log (`Koha::Logger`).

## Development

See [DEVELOPMENT.md](DEVELOPMENT.md).

## Licence

`AGPL-3.0-or-later`; see `LICENSE`. AGPL-3.0 is compatible with Koha's GPL-3.0-or-later licence (AGPL-3.0 section 13),
but anyone running a modified version as a network service must offer their users the corresponding source.
