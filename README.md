# WhisperLocal für iPhone

WhisperLocal diktiert in Deutsch oder Englisch und fügt den Text über eine iOS-Tastatur ins aktuelle Feld ein. Die App verwendet WhisperKit lokal. Für Korrektur und Kurzfassung nutzt sie das Sprachmodell von Apple auf dem Gerät.

Dieses Projekt ist ein eigenständiger, stark reduzierter Fork von [VivaDicta](https://github.com/n0an/VivaDicta/tree/e729685f97922fb55749f579543a662e9b177771). Die Sprachverarbeitung, der Geräuschfilter und die Anredeprüfung stammen aus [WhisperLocal für Mac](https://github.com/kaspizzo/WhisperLocal/tree/b3b92d3). Änderungen am Mac-Projekt werden nicht automatisch übernommen.

## Einrichten

1. Öffne [WhisperLocal.xcodeproj](WhisperLocal.xcodeproj) in Xcode mit dem iOS-26-SDK oder neuer. Wähle das Schema **WhisperLocal**. Für ein Gerät brauchst du iOS 26 oder neuer und ein Entwicklungsteam mit App-Groups-Unterstützung.
2. Wähle unter **Signing & Capabilities** dasselbe Team für WhisperLocal, WhisperKeyboard und WhisperActivity. Registriere für App und Tastatur die gemeinsame Gruppe `group.io.github.kaspizzo.WhisperLocalIOS`. Für eigene Kennungen ändere die Projekteinstellung `BASE_ID`. Die Gruppe ist `group.$(BASE_ID)`.
3. Installiere die App über Xcode. Tippe auf **Modell laden**. WhisperKit lädt einmalig das mehrsprachige Modell `large-v3-v20240930_626MB` und den Tokenizer von Hugging Face. Die erste Vorbereitung kann einige Minuten dauern. Lass die App geöffnet, bis „Bereit“ erscheint. Starte das erste Diktat in der App, um das Mikrofon freizugeben.
4. Tippe unter **In anderen Apps diktieren** auf **Einstellungen öffnen**. Aktiviere WhisperLocal unter **Tastaturen**. Über das Fragezeichen kannst du die Einstellungen später erneut öffnen. Falls der Eintrag fehlt, wähle **Einstellungen › Allgemein › Tastatur › Tastaturen › Tastatur hinzufügen › WhisperLocal**. Die Erweiterung fordert keinen Vollzugriff an.
5. Lege optional **Diktat starten oder stoppen** in Kurzbefehle auf die Aktionstaste oder ins Kontrollzentrum. Für den Start per Kurzbefehl benötigt die App Live-Aktivitäten und ein entsperrtes Gerät.

## Diktieren

Wähle **Wörtlich**, **Korrektur** oder **Kurzfassung**. Deutsch ist voreingestellt. Englisch und automatische Spracherkennung sind ebenfalls verfügbar.

- Starte über die App oder den Kurzbefehl. Die Haupt-App übernimmt das Mikrofon. Du kannst während der Aufnahme zur Ziel-App wechseln. Wenn iOS den Hintergrundstart verweigert, starte direkt in WhisperLocal.
- Wechsle im Textfeld über die Globustaste zu WhisperLocal. Du siehst eine vorläufige Vorschau der letzten zehn Sekunden. **Nach Stopp einfügen** merkt das aktuelle Feld vor. Ein Feld- oder Auswahlwechsel hebt die Vormerkung auf. Alternativ tippst du beim fertigen Text auf **Einfügen**.
- Beende mit **Fertig**, der Live-Aktivität oder erneut mit dem Kurzbefehl. Die App wartet anfangs 20 Sekunden und nach Sprachbeginn sechs Sekunden auf weitere Sprache. Nach fünf Minuten endet die Aufnahme.
- Whisper verarbeitet zum Schluss das ganze Diktat. Erst dann erfolgt die optionale Textbearbeitung. Wenn Apple Intelligence fehlt, zu lange braucht oder die Anredeprüfung anschlägt, bleibt das Original erhalten. Mit **Original** lässt sich eine Bearbeitung zurücknehmen.

iOS kann eigene Tastaturen in einzelnen Apps oder Feldern sperren. Als Ausweichmöglichkeit kopiert **Kopieren** den Text für 60 Sekunden in die lokale Zwischenablage. Es gibt keinen automatischen Versand.

## Datenschutz

- Die App hält Audio nur im Arbeitsspeicher. Sie führt keinen Diktatverlauf und verwendet weder Cloud-KI noch Anmeldungen, Telemetrie oder externe Update-Dienste.
- Die Tastatur liest nur den aktuellen Übergabestand der App Group. Zum Einfügen nutzt sie den Textkontext für Leerzeichen. Sie schreibt keine Tastenanschläge in den gemeinsamen Speicher.
- Die App überschreibt eine einzelne, mit iOS-Dateischutz versehene Cache-Datei für Vorschau und Ergebnis. Die Tastatur verwirft Einträge nach 60 Sekunden. Wenn iOS die Haupt-App anhält, wird die Datei gegebenenfalls erst beim nächsten Aktivieren gelöscht. **Löschen** entfernt das Ergebnis in der App und der gemeinsamen Ablage.
- Die Live-Aktivität zeigt Aufnahmezeit und Stoppknopf. Diktattext erscheint dort nicht.

## Prüfen

Mit Xcode 27.2 im Simulator getestet. Für Mikrofonrouting, Wechsel zwischen realen Apps, Live-Aktivitäten, Laufzeit im Hintergrund und Apple Intelligence ist ein Test auf einem iPhone erforderlich.

```sh
xcodebuild -scheme WhisperLocal -destination 'platform=iOS Simulator,name=iPhone 17' -parallel-testing-enabled NO test
xcodebuild -scheme WhisperLocal -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

Der optionale Sprachtest benötigt im Simulator das lokal geladene Modell und eine Datei `Documents/fixture.wav` mit dem Satz „Kannst du mir morgen bitte die Unterlagen schicken?“ als Mono-PCM mit 16 kHz. Ohne diese lokalen Testdaten überspringt XCTest den Sprachtest.

## Lizenz

Die ursprünglichen MIT-Hinweise bleiben in [LICENSE](LICENSE) und [LICENSE-WhisperLocal](LICENSE-WhisperLocal) enthalten. Die App integriert [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift/tree/1.1.1) über Swift Package Manager. Modellgewichte sind nicht Teil des Git-Repositorys.
