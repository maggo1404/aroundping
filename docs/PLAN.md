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

### core stellt bereit (alles `public`)

```swift
enum DeviceClassifier { static func identify(_ o: DeviceObservation) -> DeviceIdentity }
enum VendorDatabase { static func vendor(for mac: MACAddress) -> String? }          // IEEE-Liste als kompakte Ressource, lazy
enum PortCatalog {
  static func serviceName(for port: UInt16) -> String?                              // technische Namen wie "SSH"
  static let quick: [UInt16]                                                        // ~25 Ports für die Geräteerkennung
  static let common: [UInt16]                                                       // ~200 übliche Ports
  static func parse(_ text: String) -> [UInt16]?                                    // "22,80,8000-8100"; nil bei Fehler
}
struct DNSMessage {                                                                 // auch für mDNS genutzt
  static func query(id: UInt16, name: String, type: DNSRecordType, unicastResponse: Bool = false) -> [UInt8]?
  init?(parsing bytes: [UInt8]); var id: UInt16; var isResponse: Bool; var isTruncated: Bool; var responseCode: Int
  var answers: [DNSRecord]; var additionals: [DNSRecord]
  static func reverseName(for address: String) -> String?                           // IPv4 und IPv6
}
struct PingStatistics: Sendable { init(); mutating func add(_ r: PingReply)
  var sent, received: Int; var loss: Double /*0...1*/; var minimum, average, maximum, jitter: TimeInterval? }
enum SecurityAssessor {
  static func assess(devices: [Device], audit: RouterAudit?) -> [SecurityFinding]   // schwerste zuerst
  static func isPossibleCamera(_ d: Device) -> Bool }
enum DeviceExport { static func csv(_ d: [Device]) -> String; static func json(_ d: [Device]) throws -> Data }
actor DataStore {                                                                   // JSON-Dateien, atomar geschrieben
  init(directory: URL)                                                              // defekte Datei: beiseitelegen, leer starten
  func networks() -> [NetworkProfile]
  func devices(in network: UUID) -> [Device]
  func events(in network: UUID) -> [NetworkEvent]                                   // neueste zuerst, höchstens 1000 je Netz
  func speedTests() -> [SpeedTestResult]                                            // neueste zuerst, höchstens 500
  func openNetwork(_ info: NetworkInfo, at: Date) throws -> NetworkProfile          // erkennt an Subnetz + Gateway wieder
  func record(_ o: DeviceObservation, in network: UUID, at: Date) throws -> Device  // zusammenführen, Nutzerwerte bleiben
  func finishScan(in network: UUID, seen: Set<IPv4>, at: Date) throws -> [NetworkEvent]
  func save(_ device: Device) throws; func deleteDevice(_ id: UUID) throws
  func renameNetwork(_ id: UUID, to: String?) throws; func deleteNetwork(_ id: UUID) throws
  func add(_ r: SpeedTestResult) throws; func deleteSpeedTest(_ id: UUID) throws; func eraseAll() throws
}
extension NetworkServices { static var demo: NetworkServices }                      // glaubwürdiges Heimnetz, deterministisch, ~3 s Scan
```

Wiedererkennung eines Geräts: MAC, sonst eindeutiger mDNS-/NetBIOS-/UPnP-Name, sonst IP. Der allererste Scan eines Netzes erzeugt keine
`newDevice`-Ereignisse und markiert alle Geräte als bekannt; ein einzelner verpasster Scan macht ein Gerät noch nicht offline (erst der zweite).

### net stellt bereit

```swift
struct SystemNetworkInfo: NetworkInfoProviding; struct ICMPPinger: Pinging; struct ICMPTracer: Tracerouting
struct TCPPortScanner: PortScanning; struct DNSClient: DNSResolving; struct WakeOnLANSender: WakeOnLANSending   // je public init()
enum TCPProbe { static func connect(ip: IPv4, port: UInt16, timeout: TimeInterval) async -> TCPProbe.Outcome }  // open(latency), refused(latency), noAnswer
enum UDPProbe { static func exchange(ip: IPv4, port: UInt16, payload: [UInt8], timeout: TimeInterval) async -> [UInt8]? }
extension ICMPPinger { func sweep(_ hosts: [IPv4], timeout: TimeInterval) -> AsyncStream<(IPv4, TimeInterval)> } // ein Socket, gedrosselt
```

### discovery stellt bereit

`LANScanner: NetworkScanning`, `InternetProbe: InternetChecking`, `CloudflareSpeedTest: SpeedTesting`, `UPnPRouterAuditor: RouterAuditing`
und `extension NetworkServices { public static var live: NetworkServices }`.

### app stellt bereit

```swift
@Observable final class AppModel {
  let services: NetworkServices; let store: DataStore
  private(set) var network: NetworkInfo?; private(set) var profile: NetworkProfile?
  private(set) var devices: [Device]; private(set) var events: [NetworkEvent]
  enum ScanState: Equatable { case idle, scanning(Double), failed(NetworkToolError) }
  private(set) var scanState: ScanState; private(set) var lastScan: Date?
  func startScan(); func stopScan(); func reload() async; func save(_ d: Device) async; func delete(_ d: Device) async
  var toolTarget: String?; var selectedTab: AppTab       // Gerät → Werkzeug mit vorausgefülltem Ziel
}
enum AppTab: Hashable { case devices, internet, security, tools }
extension DeviceType { var symbol: String; var title: LocalizedStringResource }
extension NetworkToolError { var title: LocalizedStringResource; var advice: LocalizedStringResource }
```

`AppModel` kommt über `@Environment(AppModel.self)`. Startargument `-demo` nutzt Demo-Dienste und einen leeren temporären Speicher;
`-tab internet|security|tools|devices` wählt den Start-Tab (UI-Tests).

### tools-ui stellt bereit

```swift
struct InternetView: View { init() }; struct SecurityView: View { init() }; struct ToolsView: View { init() }   // je eigener NavigationStack
struct PingView: View { init(host: String = "") }; struct TracerouteView: View { init(host: String = "") }
struct PortScanView: View { init(host: String = "") }; struct WakeOnLANView: View { init(device: Device? = nil) }
struct DNSLookupView: View { init(name: String = "") }
```

`app` öffnet die Werkzeug-Ansichten aus den Gerätedetails per Navigation.

## Gestaltungsidee

Eine Aufgabe je Bildschirm. Kennzeichen der App ist die Umlaufbahn oben im Geräte-Tab: das iPhone in der Mitte, Geräte auf Ringen nach Antwortzeit,
wie im Icon. Alles andere bleibt ruhig und nutzt Systemlisten.
