# AroundPing: Plan und Schnittstellen

Netzwerk-Scanner für iPhone (iOS 26, SwiftUI, Swift 6), Funktionsumfang angelehnt an Fing, mit eigener Identität.
Installation ohne bezahlten Developer-Account: GitHub Actions baut eine unsignierte IPA für AltStore/Sideloadly.

## Was iOS ohne bezahlten Account nicht zulässt

| Fing-Funktion | Lage | Lösung hier |
| --- | --- | --- |
| MAC-Adressen fremder Geräte | iOS verbirgt sie seit iOS 11 | Aus NetBIOS/Bonjour/UPnP, sonst von Hand eintragbar |
| WLAN-Name, Signal | Entitlement fehlt | Nutzer benennt das Netz selbst |
| SSDP-Multicast, WoL-Broadcast | Multicast-Entitlement fehlt | SSDP per Unicast an jede IP; WoL versucht Broadcast, sonst Unicast mit ehrlichem Hinweis |
| Dauerüberwachung | iOS weckt Apps nur gelegentlich | Scan im Vordergrund, zusätzlich `BGAppRefreshTask` |
| Geräte sperren, Kindersicherung | braucht Fing-Hardware | nicht enthalten |
| Ausfallkarte der Provider, Cloud-Konto | braucht Fing-Server | eigene Verbindungsdiagnose; alle Daten bleiben auf dem Gerät |

## Regeln für alle Pakete

- Verträge liegen in `Packages/AroundPingKit/Sources/AroundPingCore/Contracts/`. Nicht ändern; bei Bedarf dem Lead melden.
- Jedes Paket schreibt nur in seine eigenen Pfade. Nicht committen, das macht der Lead.
- Paket-Code lokal prüfen: `scripts/kit.sh <paketname> build` bzw. `test`. UI-Code kompiliert nur in der CI, also besonders sorgfältig
  arbeiten und nur APIs verwenden, die es in iOS 26 sicher gibt.
- Swift 6, strikte Nebenläufigkeit, kein `@unchecked Sendable` ohne begründenden Kommentar, keine Force-Unwraps außer bei Literalen,
  keine Fremdbibliotheken. Code und Kommentare auf Englisch, Kommentare nur für das Warum.
- Eingaben aus dem Netz sind nicht vertrauenswürdig: Parser prüfen Längen, dürfen nie abstürzen und begrenzen Größe und Rekursion.
- UI-Texte als englische Literale; deutsche Übersetzung in `App/L10n/<paket>.json` (Format siehe `scripts/build_strings.py`).
  `python3 scripts/build_strings.py --check` muss ohne Fehler laufen. Du-Form.
- Design nach dem Skill apple-design: System-Komponenten, Liquid Glass nur auf Leisten und schwebenden Bedienelementen, Dynamic Type bis zu den
  Bedienungshilfen-Größen, 44-pt-Ziele, VoiceOver-Labels, Reduce Motion, nichts nur über Farbe, helles und dunkles Erscheinungsbild.

## Arbeitspakete

| Paket | Inhalt | Pfade |
| --- | --- | --- |
| lead | Verträge, Projekt, CI, Icon, Übersetzungs-Skript, Integration | Rest |
| core | Reine Logik, Datenbanken, Speicher, Demo-Dienste | `Sources/AroundPingCore/` (ohne Contracts), `Tests/AroundPingCoreTests/` |
| net | Sockets: Netzinfo, Ping, Traceroute, Portscan, DNS, WoL | `Sources/AroundPingNet/{Sockets,Tools}/`, `Tests/AroundPingNetTests/Tools/` |
| discovery | Scanner, Bonjour, NetBIOS, UPnP, HTTP-Kennung, Router-Prüfung, Speedtest, öffentliche IP | `Sources/AroundPingNet/{Discovery,Internet}/`, `Live.swift`, `Tests/AroundPingNetTests/Discovery/` |
| app | App-Rahmen, AppModel, Geräte, Verlauf, Einstellungen, Hintergrund, Mitteilungen | `App/{Shell,Shared}/`, `App/Features/{Devices,Settings}/`, `App/L10n/app.json` |
| tools-ui | Internet, Sicherheit, Werkzeuge, UI-Tests | `App/Features/{Internet,Security,Tools}/`, `App/L10n/tools.json`, `AppUITests/` |

Ablauf: Programmieren (parallel) → unabhängige Prüfung je Paket → Fehler zurück an denselben Programmierer → Nachprüfung → CI-Build.

## Schnittstellen zwischen den Paketen

Maßgeblich ist der Code; hier steht nur, wo was liegt und was sich nicht von selbst erklärt.

- **Verträge** (`Contracts/`): Modelle und Protokolle, gegen die alle Pakete arbeiten. `NetworkServices` bündelt sie; es gibt eine echte
  (`Live.swift`) und eine Demo-Fassung.
- **Offene Ports:** `DeviceObservation.probedPorts` nennt, was geprüft wurde. Nur diese Ports darf eine Beobachtung schließen.
  Ergebnisse des Portscans gehen über `DataStore.recordPorts`, nicht über `save`.
- **Wiedererkennung:** iOS liefert keine MAC fremder Geräte. `DataStore.record` erkennt Geräte an Adresse, eindeutigem Namen und selbst
  gemeldeter MAC. Eine von Hand eingetragene MAC kann ein Gerät finden, aber nie ausschließen. UPnP-Namen sind oft Werksnamen und
  wiegen eine abweichende MAC nicht auf.
- **Speichern:** `DataStore.save` gibt `false` zurück, wenn es das Gerät nicht mehr gibt; `AppModel.save` meldet das dem Nutzer.
- **Speedtest:** `SpeedTestResult.upload == nil` heißt „nicht gemessen“, nicht „0“.
- **Datenschutz:** Private Namen (`.local`, `.fritz.box`, einteilige Namen …) werden nie an öffentliche DNS-Server geschickt.
- **Startargumente:** `-demo` nutzt Demo-Dienste und einen leeren temporären Speicher, `-tab internet|security|tools|devices` wählt den
  Start-Tab, `-dark` erzwingt in der Demo das dunkle Erscheinungsbild (UI-Tests).

## Gestaltungsidee

Eine Aufgabe je Bildschirm. Kennzeichen der App ist die Umlaufbahn oben im Geräte-Tab: das iPhone in der Mitte, Geräte auf Ringen nach Antwortzeit,
wie im Icon. Alles andere bleibt ruhig und nutzt Systemlisten.
