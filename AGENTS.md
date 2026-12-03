# SnelWachtwoord

- Kopiëren van een favoriet gebruikt uitsluitend lokale gegevens, ook als de kopie ontbreekt of verouderd is.
- Start 1Password alleen vanuit een actie die expliciet om koppelen, laden, synchroniseren of herstellen via 1Password vraagt. Voeg pas automatische 1Password-sync toe als de gebruikte API garandeert dat de aanvraag zonder toestemmingsvenster stopt zodra toegang ontbreekt.
- Toon herstelacties bij de betreffende favoriet. Houd ze beschikbaar na het sluiten en opnieuw openen van de favorietenlijst, onafhankelijk van statusmeldingen.
- Houd het verversen van de Apple-zoeklijst gescheiden van het opslaan van wachtwoorden. Lees bij gewoon zoeken alleen beschikbare metadata en laat het Apple Passwords-venster ongemoeid.
- Lees bij het toevoegen van een Apple-favoriet direct die ene login. Bij het synchroniseren mag één leesfout de andere lokale kopieën niet blokkeren of wissen.
- Werk Apple-kopieën alleen stil bij vanuit een al ontgrendelde, verborgen Passwords-app als de login eenduidig is. Open of ontgrendel Passwords daarbij nooit, gebruik geen klembord en vraag niets via de sleutelhanger. Bewaar de lokale kopie als stil verversen niet lukt.
- Zet bij een nieuwe favoriet pas de ster nadat de lokale kopie is opgeslagen. Maak het bij toevoegen uit 1Password zichtbaar dat de gekozen actie 1Password opent.
- Toon na het toevoegen van een Apple-favoriet de bevestiging in hetzelfde zoekpaneel met dezelfde zoekterm. Vraag vóór het verwijderen van een favoriet om bevestiging. Bij annuleren blijven de ster en de lokale kopie behouden.
- De app (Tauri 2, React, Rust) staat in `tauri/`; bouwen, testen en installeren: `tauri/README.md`. De Swift-app is op 2026-12-02 verwijderd en staat nog in de git-historie.

## Project Memory

- Apple Passwords kan dezelfde titel plus gebruikersnaam meerdere keren bevatten. Een lijst met `keyOf` als React-key laat dan oude rijen staan en lijkt vast te lopen; `results()` ontdubbelt daarom (2026-12-02).
- Na de overstap naar bundle ID `nl.webwerf.snelwachtwoord` (zelfde certificaat als de oude Swift-app) bleef de toegangsbalk staan nadat Toegankelijkheid was aangezet. Herstart plus `tccutil reset Accessibility nl.webwerf.snelwachtwoord` en opnieuw toegang geven loste het op; welke van de twee nodig was is niet vastgesteld.
- De oude Swift-sleutelhangeritems (service `nl.webwerf.snelwachtwoord`, account `favorite-passwords`) en die van de proef (service `nl.webwerf.snelwachtwoord.proef`) staan er nog; de app gebruikt account `favorites` en raakt ze niet aan.
- Werkt Enter wel en sluit het snelpaneel meteen bij links klikken (`click away: None`), controleer dan `report_click`. De globale macOS-muismonitor kan ook een klik op het eigen paneel zien. Vergelijk het vensternummer op het klikpunt voordat je de klik via Toegankelijkheid beoordeelt (2026-12-03).
