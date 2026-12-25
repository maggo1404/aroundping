# AroundPing

Netzwerk-Scanner für iPhone ab iOS 26: Geräte finden und benennen, Ping, Traceroute, Portscan, DNS, Wake-on-LAN,
Speedtest, Verbindungsdiagnose und Sicherheitsprüfung. Deutsch und Englisch. Alle Daten bleiben auf dem Gerät.

## Installieren

1. In GitHub unter **Actions → CI** den letzten grünen Lauf öffnen und das Artefakt **AroundPing-ipa** laden (oder die IPA aus einem Release).
2. ZIP entpacken und `AroundPing.ipa` mit [AltStore](https://altstore.io) oder [Sideloadly](https://sideloadly.io) installieren.
3. Beim ersten Start den Zugriff auf das **lokale Netzwerk** erlauben.

Mit einer kostenlosen Apple-ID läuft die Signatur nach 7 Tagen ab. AltStore erneuert sie automatisch, wenn es seinen Server im WLAN erreicht.

### Als Source hinzufügen

In AltStore, SideStore oder SideInstaller unter **Sources** diese Adresse eintragen, dann erscheinen neue Versionen von selbst:

```
https://raw.githubusercontent.com/maggo1404/aroundping/altstore/apps.json
```

## Entwickeln

- `scripts/kit.sh dev test` testet die Logik in Docker auf Linux.
- `python3 scripts/build_strings.py && xcodegen generate` erzeugt das Xcode-Projekt auf einem Mac.
- Jeder Pull Request und jeder Merge nach `main` baut die IPA. Gemergt werden soll nur, wenn die Prüfung **CI passed** grün ist. Simulator-Tests mit Bildschirmfotos laufen im öffentlichen Repo automatisch, im privaten nur mit `[ui]` in der Commit-Nachricht.
- Release: auf GitHub unter **Releases → Draft a new release** einen neuen Tag wie `v1.0.0` auf `main` anlegen und veröffentlichen.
  GitHub Actions baut die IPA und hängt sie nach einigen Minuten an. Ein gepushter Tag erzeugt das Release selbst.
  Der Tag bestimmt die Versionsnummer der App und muss die Form `v1.2.3` haben.
- Danach erneuert der Workflow **Source** die `apps.json` auf dem Branch `altstore` mit [AltGen](https://github.com/bebound/AltGen) (`altstore/altgen.toml`).

Aufbau und Einschränkungen: [docs/PLAN.md](docs/PLAN.md).
