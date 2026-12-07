[English](README.md) · **Svenska**

# Koha Libris-tjänster

Besvarar de förfrågningar som Libris ställer till ett biblioteks Koha: **lånestatus** för en post, och de två omdirigeringarna till postens sida och till dess reservationssida i OPAC. Det ersätter de Plack-appar från KohaServices (`/loan-status`, `/redirect-bibitem`, `/redirect-reserve`) som tidigare uppsättningar monterade i Koha, så att ett bibliotek inte längre behöver en egen Koha-gren för detta.

Libris är Sveriges nationella samkatalog. Den frågar varje bibliotek efter status för dess exemplar genom att anropa en adress med en identifierare för posten; XML-formatet är definierat av Kungliga biblioteket. Det här pluginet hittar posten i Koha, läser dess exemplar och svarar i det formatet.

![Konfigurationssidan för Libris-tjänster i Kohas personalgränssnitt: adresserna att ange i Libris, Apache-omskrivningsraderna för de gamla adresserna, inställningarna för exemplar och identifierarindexet](docs/configure-page.png)

## Varför ett plugin

KohaServices-apparna som detta ersätter behövde kopplas in i själva Koha: de monterades i `plack.psgi`, vilket innebar att köra en anpassad Koha-gren; de krävde extra Perl-moduler installerade på servern; och de byggde på tabeller, triggers och en funktion som skapats för hand i bibliotekets databas.

Det här pluginet behöver inget av det. Det är **beroendefritt** och **installeras som ett vanligt Koha-plugin** på en standard-Koha:

- inga ändringar i Kohas egna filer, alltså ingen anpassad Koha-gren och inget att bära med sig genom uppgraderingar
- inga extra Perl-moduler: det använder bara det Koha redan levererar
- inga handgjorda databasobjekt: pluginet skapar och sköter sin egen tabell, och tar bort den om det avinstalleras
- installation, uppgradering och borttagning sker på plugin-sidorna

## Krav

- Koha 25.11 eller senare, med plugin aktiverade (`enable_plugins` i `koha-conf.xml`)
- En körande bakgrundsjobbsprocess: identifierarindexet byggs av ett bakgrundsjobb
- Adresserna under `/api/v1/contrib/librisservices/` måste kunna nås från Libris, på den OPAC-adress som Libris är inställt på. De kräver ingen inloggning, eftersom Libris inte kan logga in.
- Poster som identifieras på det sätt Libris förväntar sig: Libris-id i fält 001 med källa `SELIBR` eller `SE-LIBR` i 003 (eller `LIBRIS` för ett Libris 99-nummer), och/eller ISBN i 020, ISSN i 022

## Installation

1. Hämta den senaste `.kpz` från sidan med utgåvor och ladda upp den under *Administration > Hantera plugin*, och aktivera den.
2. Öppna pluginets konfigurationssida och tryck på **Bygg om index**. Vänta tills bakgrundsjobbet är klart (sidan länkar till det). Tills den första ombyggnaden är klar svarar alla tre adresserna **503** med en `Retry-After`-rubrik, vilket säger åt Libris att försöka igen senare i stället för att posten inte finns.
3. Ge Libris de nya adresserna. Konfigurationssidan visar dem, färdiga att kopiera, i en blå ruta överst (byggda på er `OPACBaseURL`): en för lånestatus och en var för länken till posten och länken för att reservera. Om Libris i stället ska fortsätta använda sina gamla adresser, lägg till omskrivningsraderna som visas i den gula rutan under den i OPAC:s virtuella värd och ladda om Apache:

   ```apache
   RewriteEngine On
   RewriteRule ^/loan-status$ /api/v1/app.pl/api/v1/contrib/librisservices/loan-status [PT]
   RewriteRule ^/redirect-bibitem$ /api/v1/app.pl/api/v1/contrib/librisservices/redirect-bibitem [PT]
   RewriteRule ^/redirect-reserve$ /api/v1/app.pl/api/v1/contrib/librisservices/redirect-reserve [PT]
   ```

Målet börjar med `/api/v1/app.pl` eftersom Kohas egen regel för `/api` inte körs efter dessa (`PT` avslutar omskrivningen), och Plack serverar API:et bara under den sökvägen.

Att byta från de gamla tjänsterna: installera pluginet först och låt de gamla tjänsterna fortsätta svara, jämför svaren för ett urval verkliga förfrågningar och byt sedan. `DEVELOPMENT.md` (på engelska) beskriver hur, och innehåller ett jämförelseskript.

## Adresserna

Alla tre är `GET`, öppna, och tar samma frågeparametrar (alla valfria, men minst en identifierare behövs):

| Parameter | Betydelse |
| --- | --- |
| `bibid` (eller `libris_bibid`) | Libris-id: fält 001 när 003 är `SELIBR` eller `SE-LIBR` |
| `libris_99` | Libris 99-nummer: fält 001 när 003 är `LIBRIS` |
| `isbn` | ISBN, i valfri vanlig form (10 eller 13 siffror, med eller utan bindestreck) |
| `issn` | ISSN, med eller utan bindestreck |
| `branchcode` | Visa bara exemplar som finns på dessa bibliotek (kommaseparerade) |
| `categorycode` | Låntagarkategorier att ta hänsyn till för lånetiden (kommaseparerade) |
| `policy` | `itemtype` för att visa dokumenttypen som lånevillkor |

`libris_isbn` och `libris_issn` accepteras och ignoreras, som tidigare.

- `loan-status` svarar med ett `Item_Information`-XML-dokument (UTF-8), ett `Item` per exemplar.
- `redirect-bibitem` svarar 301 till posten i OPAC, `redirect-reserve` 301 till dess reservationssida. När `OPACBaseURL` är angiven går omdirigeringen dit.
- Ingen identifierare: 400. Ingen träff: 404. Indexet är inte byggt än: 503.

Identifierarna prövas i den här ordningen och den första som ger träff gäller: `bibid`, `libris_99`, `isbn`, `issn`. Om flera poster har samma identifierare används den med lägst postnummer.

## Vad Libris får veta om varje exemplar

`Status` är den första av dessa som gäller (formuleringarna är desamma som de tidigare tjänsterna använde):

1. utlånat: `Utlånad` (med ` reserverad med N på kö.` om posten har reservationer), med förfallodatum
2. ej för utlåning: beskrivningen för värdet i *Ej för utlåning*
3. förlorat: beskrivningen för *Förlorad*, med datumet då det blev förlorat
4. skadat: beskrivningen för *Skadad*
5. reservationer på posten: ` reserverad med N på kö.`
6. annars `Tillgänglig`

Beskrivningar använder OPAC-beskrivningen när det finns en. `Location` är det bibliotek där exemplaret finns, sedan beskrivningen för `LOC`. `Loan_Policy` är beskrivningen för ej för utlåning eller begränsad om det finns någon; annars, med `policy=itemtype`, dokumenttypens beskrivning; annars lånetiden från cirkulationsreglerna (`28 dagar`, `1 dag`, `12 timmar`, eller `14 dagar eller 28 dagar` när det finns flera); annars `Lånas ut`. Utan `categorycode` beaktas lånetiderna för alla låntagarkategorier, så ett bibliotek som lånar ut olika länge till olika kategorier ser flera tider listade.

## Inställningar

På konfigurationssidan:

- **Ta med exemplar som är dolda i OPAC** (av som standard): exemplar som döljs av `OpacHiddenItems`, och poster som är undertryckta i OPAC, utelämnas ur lånestatusen om inte detta är på.
- **Ta med utgallrade exemplar** (av som standard).

Om alla exemplar utelämnas är svaret ändå ett giltigt, tomt `Item_Information`.

## Hur det skiljer sig från den tidigare KohaServices-uppsättningen

- Exemplar som är dolda i OPAC och utgallrade exemplar rapporteras inte längre (inställningarna ger tillbaka dem).
- `Loan_Policy` visar lånetiden. De tidigare tjänsterna var tänkta att göra det, men föll alltid tillbaka på `Lånas ut`.
- Poster hittas via ett index som pluginet själv håller uppdaterat när poster ändras, så inga databastriggers eller funktioner behövs. ISBN matchar i både 10- och 13-siffrig form och ISSN med och utan bindestreck.
- När identifierare går isär är svaret förutsägbart (se ordningen ovan). `branchcode` filtrerar bara exemplaren, och påverkar inte längre vilken post som hittas.
- XML-svaret är UTF-8, där de tidigare tjänsterna svarade i ISO-8859-1.
- Exemplar som saknar hemmabibliotek listas.

## Felsökning

- **503 från alla adresser**: indexet är inte byggt, eller bakgrundsjobbsprocessen körs inte. Öppna konfigurationssidan och bygg om.
- **404 för en post som Libris säger att ni har**: kontrollera dess fält 001 och 003 (eller 020/022). En post vars 003 inte är `SELIBR`, `SE-LIBR` eller `LIBRIS` kan inte hittas med `bibid` eller `libris_99`.
- **400 för förfrågningar som fungerade förut**: Koha nekar alla frågeparametrar som en adress inte deklarerar, och ett plugin kan inte ändra det, medan de gamla tjänsterna ignorerade dem. Parametrarna i tabellen ovan (och `libris_isbn`, `libris_issn`) är deklarerade. Om adressen som är registrerad i Libris har några andra parametrar misslyckas förfrågan med 400: kontrollera den registrerade adressen, och se `DEVELOPMENT.md` (på engelska) för hur ni jämför verkliga förfrågningar innan ni byter.
- **Poster som lagts till utanför Koha** (till exempel direkta databasimporter) indexeras inte förrän ni bygger om.
- **Adresserna svarar på personaladressen men inte på OPAC-adressen**: er OPAC-värd begränsar `/api`. Tillåt `/api/v1/contrib/librisservices/`.
- Fel skrivs till Kohas vanliga logg (`Koha::Logger`).

## Utveckling

Se [DEVELOPMENT.md](DEVELOPMENT.md) (på engelska).

## Licens

`AGPL-3.0-or-later`; se `LICENSE`. AGPL-3.0 är förenlig med Kohas GPL-3.0-or-later (AGPL-3.0 avsnitt 13), men den som kör en ändrad version som nättjänst måste erbjuda sina användare motsvarande källkod.

<!-- Translated from README.md at v0.1.0. When README.md changes, update this file to match and bump the version in this comment. -->
