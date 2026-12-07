# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

Add user-visible changes under the `[Unreleased]` heading below as you work.
On the next `npm run release:*`, `increment_version.js` promotes `[Unreleased]`
to a dated `[X.Y.Z]` section and inserts a fresh empty `[Unreleased]` above it
along with the comparison links — do not edit the heading or the links by hand.

## [Unreleased]

## [0.1.1] - 2026-12-07

## [0.1.0] - 2026-12-07

### Added

- Loan-status, redirect-to-record and redirect-to-hold routes for Libris under `/api/v1/contrib/librisservices/`, replacing the KohaServices Plack apps.
- An identifier index kept by the plugin (Libris id and Libris 99 number from fields 001/003, ISBN in both forms, ISSN with and without the hyphen), updated when records change and rebuilt by a background job. The routes answer 503 until the first rebuild has completed.
- Loan lengths from circulation rules in `Loan_Policy` ("28 dagar", "14 dagar eller 28 dagar").
- Settings to include items hidden in the OPAC and withdrawn items, both off by default.
- A configuration page, in English and Swedish, with a rebuild button and the Apache rewrite lines for the old addresses.
- `misc/compare-with-old.sh` and a parity test, for moving from the old services.
- English and Swedish READMEs.

[Unreleased]: https://github.com/openfifth/koha-plugin-libris-services/compare/v0.1.1...HEAD
[0.1.1]: https://github.com/openfifth/koha-plugin-libris-services/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/openfifth/koha-plugin-libris-services/compare/v0.0.0...v0.1.0