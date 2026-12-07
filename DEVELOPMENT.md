# Development

Setup, testing, translations, version management and the release workflow for this
plugin (created from `koha-plugin-template`). For what it does, see `README.md`.

## Layout

```
Koha/Plugin/Com/OpenFifth/LibrisServices.pm   plugin class: install/upgrade, hooks, configure page, background task, routes
Koha/Plugin/Com/OpenFifth/LibrisServices/
  Identifiers.pm   pure: ISBN/ISSN forms, 001/003 classification, the rows kept for a record
  LoanPolicy.pm    pure: loan-length text from circulation rules ("14 dagar eller 28 dagar")
  Status.pm        pure: status texts and the Loan_Policy label (all Swedish wording, byte-compatible with KohaServices)
  Xml.pm           pure: the Item_Information document (XML::LibXML, UTF-8)
  Index.pm         the identifier table: update one biblio, rebuild, find a biblionumber
  Items.pm         builds plain item hashes for a biblio, applying the filters; reads Koha objects
  Settings.pm      the two item filters and the "index ready" flag (plugin data)
  Controllers/Services.pm   the three routes; thin
  BackgroundJob/Rebuild.pm  the rebuild job (registered through the plugin's background_tasks)
  api/openapi.json          routes (open: no x-koha-authorization, Libris cannot log in)
  templates/configure.tt  I18N.pm  locale/sv.json
t/                 host tests for the pure modules and the specs (plain perl)
t/db_dependent/    tests that need Koha and the database
misc/compare-with-old.sh   compare answers with the old KohaServices apps
```

The pure modules have no Koha dependency, so their tests run on a stock perl. Everything that
reads or writes Koha is in `Index.pm`, `Items.pm`, `Settings.pm` and the controller.

## Tests

The host tests need only a stock `perl` with Mojolicious and XML::LibXML:

```bash
prove t/Libris-*.t
```

Everything, including the database tests, runs inside KTD (this is what CI does):

```bash
kd up libris_services --plugin "$PWD"      # from the koha workspace
ktd --name libris_services --shell --run '
  cd /kohadevbox/plugins/koha-plugin-libris-services &&
  export KOHA_PLUGIN_DIR=$(pwd) PERL5LIB=$PERL5LIB:. &&
  prove -r t/'
```

`kd up --plugin` mounts the plugin but may not add it to `pluginsdir` or install it. To try the
routes by hand, add `<pluginsdir>/kohadevbox/plugins/koha-plugin-libris-services</pluginsdir>` to
`/etc/koha/sites/kohadev/koha-conf.xml`, run `perl misc/devel/install_plugins.pl`, enable the plugin,
`restart_all`, and rebuild the index from the configuration page. Run the installer again whenever you add a
plugin hook: Koha records hooks at install time.

Things that are easy to trip over in the database tests:

- **KTD runs real background job workers.** A job committed by a test is run by a worker in the
  middle of another test. Instantiating a plugin that is not installed yet installs it, and install
  queues the first rebuild, so the tests mock `_queue_first_rebuild` (and count `rebuild_enqueue`)
  rather than queue real jobs. The job itself is exercised inside a transaction.
- **Any DDL commits the open transaction**, even `CREATE TABLE IF NOT EXISTS`. `Index->create_table`
  does nothing when the table exists for that reason.
- **Rendering a plugin template makes Koha switch the handle to autocommit**, so a rollback is
  ineffective afterwards. `t/db_dependent/Plugin.t` uses no transaction and cleans up after itself.
- `t/db_dependent/Parity.t` pins the status texts to the old services' rules. Its expectations are written
  from the old code, not from the plugin's modules. Change it only when the wording is meant to change.

## Translations

The configuration page is available in English and Swedish. Koha's gettext domain can't be extended by
plugins, so the plugin keeps a small catalogue of its own, as the Navet and Libris catalogue import
plugins do: `locale/sv.json` maps the English text to Swedish, with English as the source and the fallback.
`I18N.pm` (pure) provides `translator($lang_tag)`; the language comes from `C4::Languages::getlanguage`.

- Templates call `lt('English text')` (the translator is passed to the template as `lt`); Perl calls
  `$t->('English text')`. Write message ids as single-quoted literals on one line, or
  `t/Libris-Translations.t` cannot see them. That test fails if a string used is missing from `sv.json`,
  if `sv.json` has a string nothing uses, or if a translation changes the placeholders.
- Template Toolkit in Koha is 2.x. `SET x = BLOCK` is a syntax error there: write `x = BLOCK`.
  `t/Libris-Templates.t` parses every template.
- `README.sv.md` is the Swedish translation of `README.md`. When `README.md` changes, update it to match
  and bump the version in the comment at its bottom. `CHANGELOG.md` and this file stay in English.
  The XML the plugin answers with is not translated: its Swedish wording is the contract with Libris.

## Formatting

Perl is formatted with Koha's `misc/devel/tidy.pl`, which reads Koha's perltidy configuration by file
location. Copy the files into the Koha tree inside KTD, tidy them there, and copy them back.

## Prerequisites

- Node.js and npm (for local development and version management)

## Setup

1. Clone this repository
2. Update the plugin metadata in your .pm file:
   ```perl
   our $metadata = {
       name            => 'Your Plugin Name',
       author          => 'Your Name',
       description     => 'Description of your plugin',
       date_authored   => 'YYYY-MM-DD',
       date_updated    => 'YYYY-MM-DD',
       minimum_version => $MINIMUM_VERSION,
       maximum_version => undef,
       version         => $VERSION,
   };
   ```
3. Update the `package.json` file with your plugin's information:
   ```json
   {
       "plugin": {
           "module": "Koha::Plugin::Com::YourOrg::YourPlugin",
           "pm_path": "Koha/Plugin/Com/YourOrg/YourPlugin.pm"
       },
       "version": "1.0.0",
       "previous_version": "0.0.0"
   }
   ```
4. Update the placeholder repository URL in `CHANGELOG.md` (the `[Unreleased]` link at the bottom currently points at `YOUR_ORG/YOUR_REPO`)
5. Install dependencies:
   ```bash
   npm install
   ```

   The template ships with an empty `package.json`/`package-lock.json` (no
   dependencies) — that's expected, since most plugins add their own tooling
   later. CI installs with `npm ci`, which requires the lockfile to stay in
   sync with `package.json`; whenever you add a dependency, run
   `npm install <pkg>` (not just edit `package.json` by hand) so
   `package-lock.json` is regenerated and committed alongside it.

## Usage

### Version Management

The template includes a version management system that automatically increments versions. To update the version:

```bash
# For a patch version bump (1.0.0 -> 1.0.1)
npm run version:patch

# For a minor version bump (1.0.0 -> 1.1.0)
npm run version:minor

# For a major version bump (1.0.0 -> 2.0.0)
npm run version:major
```

This will:
1. Increment the version number
2. Update both version and previous_version in package.json
3. Update the version in your plugin's .pm file
4. Promote the `[Unreleased]` section in `CHANGELOG.md` to a dated `[X.Y.Z]` section, insert a fresh empty `[Unreleased]` heading, and refresh the comparison links (skipped if `CHANGELOG.md` does not exist)

### Creating Releases

To create a release:

```bash
# For a patch release
npm run release:patch

# For a minor release
npm run release:minor

# For a major release
npm run release:major
```

Before touching any files, the script checks that you're on `main`, the
working tree is clean, and local `main` is up to date with `origin/main` —
it aborts before bumping anything if any of those isn't true, so a failed
push never leaves a stray local commit/tag behind.

This will then:
1. Bump the version
2. Create a git commit
3. Create a git tag
4. Push to GitHub

The GitHub Actions workflow will then:
1. Run tests against multiple Koha versions
2. Create a KPZ file for your plugin
3. Create a GitHub release with the KPZ file and CHANGELOG.md

### Perl dependencies

If the plugin needs CPAN modules that are not part of a stock Koha install, list them in a `cpanfile` at the repository root (`requires 'Some::Module';`). The CI workflow installs it with `cpanm --installdeps` before running the tests.

### Testing

The workflow runs tests against three Koha versions:
- main (development)
- stable (current stable release)
- oldstable (previous stable release)

Tests are run using koha-testing-docker in the GitHub Actions environment.

## Comparing with the old services

The plugin replaces the KohaServices Plack apps (`/loan-status`, `/redirect-bibitem`,
`/redirect-reserve`). `t/db_dependent/Parity.t` pins the status texts to what the old code
answered. Before moving a customer, also compare the two against their real catalogue, in this order:

1. Install the plugin on the customer's existing branch, with the old mounts still serving. The plugin
   needs `enable_plugins` and a `pluginsdir` in `koha-conf.xml`, and a background job worker running.
2. On the plugin's configuration page press **Rebuild index** and wait for the job to finish (the
   page warns until the first rebuild has completed; until then the routes answer 503).
3. Collect a sample of real requests, one query string per line (`bibid=...`, `libris_99=...`,
   `isbn=...`, `issn=...`, with `branchcode=...` if the customer uses it). The web server's access log
   for the old `/loan-status` path is a good source.
   Use the query strings exactly as Libris sends them, extra parameters included: Koha answers 400 to
   a parameter the plugin does not declare (the old services ignored them), and only a real request shows it.
4. Compare:

   ```bash
   misc/compare-with-old.sh https://opac.example.org \
       https://opac.example.org/api/v1/contrib/librisservices queries.txt
   ```

   It prints a diff of the pretty-printed XML for every request that differs. The XML declaration is
   ignored: the plugin answers in UTF-8, the old service in ISO-8859-1.
5. Switch the paths: add the rewrite lines shown on the configuration page to the OPAC virtual
   host (or change the address in Libris), and reload Apache.
6. Only then move the customer to `25.11.o5th`.

The plugin does not fall back to the old `k_` tables: depending on them is what this plugin removes.

### Differences that are expected

Anything else is worth looking into.

- `Loan_Policy` shows the loan length ("28 dagar") where the old code always fell through to
  "Lånas ut". Libraries with several lengths for different patron categories see them all listed.
- Items hidden in the OPAC (`OpacHiddenItems`, `OpacSuppression`) and withdrawn items are left out
  unless the corresponding settings are on.
- When identifiers disagree, the plugin picks the record deterministically (bibid, then libris_99,
  then ISBN, then ISSN; the lowest biblionumber on a tie) where the old code returned whichever row the
  database produced first. `branchcode` only filters the items listed.
- ISBNs match in both their 10 and 13 digit forms, and ISSNs with and without the hyphen.
- Items with no holding branch are listed (the old query dropped them).

## Customization

You can customize the workflow by:

1. Modifying the test matrix in `.github/workflows/main.yml`
2. Adding additional test steps
3. Customizing the release process
4. Modifying the version increment logic in `increment_version.js`

## Maintenance

The `release` job pins `bywatersolutions/github-action-koha-plugin-create-kpz`
to a specific tagged release (currently `@v3`) rather than a floating branch,
so a release build only picks up a new version of that action when you
deliberately bump the pin. Check
[its releases](https://github.com/bywatersolutions/github-action-koha-plugin-create-kpz/releases)
occasionally and update the `uses:` line in `.github/workflows/main.yml` when
a new major version ships.
