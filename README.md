# AroundPing

Netzwerk-Scanner für iPhone ab iOS 26: Geräte finden und benennen, Ping, Traceroute, Portscan, DNS, Wake-on-LAN,
Speedtest, Verbindungsdiagnose und Sicherheitsprüfung. Deutsch und Englisch. Alle Daten bleiben auf dem Gerät.

## Installieren

1. In GitHub unter **Actions → CI** den letzten grünen Lauf öffnen und das Artefakt **AroundPing-ipa** laden (oder die IPA aus einem Release).
2. ZIP entpacken und `AroundPing.ipa` mit [AltStore](https://altstore.io) oder [Sideloadly](https://sideloadly.io) installieren.
3. Beim ersten Start den Zugriff auf das **lokale Netzwerk** erlauben.

Mit einer kostenlosen Apple-ID läuft die Signatur nach 7 Tagen ab. AltStore erneuert sie automatisch, wenn es seinen Server im WLAN erreicht.

## Entwickeln

- `scripts/kit.sh dev test` testet die Logik in Docker auf Linux.
- `python3 scripts/build_strings.py && xcodegen generate` erzeugt das Xcode-Projekt auf einem Mac.
- Commits mit `[ui]` in der Nachricht starten zusätzlich die Simulator-Tests mit Bildschirmfotos.
- Ein Tag `v1.0.0` erzeugt ein Release mit IPA.

macOS-Minuten zählen in privaten Repos zehnfach, deshalb laufen die Linux-Prüfungen immer zuerst.

Aufbau und Einschränkungen: [docs/PLAN.md](docs/PLAN.md).
