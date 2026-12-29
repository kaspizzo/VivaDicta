# WhisperLocal für iPhone

WhisperLocal diktiert in Deutsch oder Englisch und kopiert den Text für 60 Sekunden in die lokale Zwischenablage. Du kannst die Apple-Tastatur weiterverwenden. Die App verwendet WhisperKit lokal. Für Korrektur und Kurzfassung nutzt sie das Sprachmodell von Apple auf dem Gerät.

Dieses Projekt ist ein eigenständiger, stark reduzierter Fork von [VivaDicta](https://github.com/n0an/VivaDicta/tree/e729685f97922fb55749f579543a662e9b177771). Die Sprachverarbeitung, der Geräuschfilter und die Anredeprüfung stammen aus [WhisperLocal für Mac](https://github.com/kaspizzo/WhisperLocal/tree/b3b92d3). Änderungen am Mac-Projekt werden nicht automatisch übernommen.

## Einrichten

1. Öffne [WhisperLocal.xcodeproj](WhisperLocal.xcodeproj) in Xcode mit dem iOS-26-SDK oder neuer. Wähle das Schema **WhisperLocal**. Für ein Gerät brauchst du iOS 26 oder neuer und ein Entwicklungsteam mit App-Groups-Unterstützung.
2. Wähle unter **Signing & Capabilities** dasselbe Team für WhisperLocal, WhisperKeyboard und WhisperActivity. Registriere für App und Tastatur die gemeinsame Gruppe `group.io.github.kaspizzo.WhisperLocalIOS`. Für eigene Kennungen ändere die Projekteinstellung `BASE_ID`. Die Gruppe ist `group.$(BASE_ID)`.
3. Installiere die App über Xcode. Tippe auf **Modell laden**. WhisperKit lädt einmalig das mehrsprachige Modell `large-v3-v20240930_626MB` und den Tokenizer von Hugging Face. Die erste Vorbereitung kann einige Minuten dauern. Lass die App geöffnet, bis „Bereit“ erscheint. Starte das erste Diktat in der App, um das Mikrofon freizugeben.
4. Tippe auf **Kurzbefehle einrichten** oder auf das Fragezeichen. Die App stellt **Diktat mit Korrektur** und **Diktat als Kurzfassung** bereit. Für den Start per Kurzbefehl brauchst du Live-Aktivitäten und ein entsperrtes iPhone.
5. Öffne **Einstellungen › Bedienungshilfen › Tippen › Auf Rückseite tippen**. Wähle für **Doppeltippen** die Korrektur und für **Dreimal tippen** die Kurzfassung. Die Aktionstaste bleibt frei. Fehlt ein Eintrag, öffne über die Einrichtung die App-Kurzbefehle, tippe beim gewünschten Eintrag auf **… › In neuem Kurzbefehl verwenden** und speichere ihn. Wähle ihn dann in den Einstellungen aus.

## Modell nach Updates

Die App verschiebt das vorhandene Modell einschließlich Tokenizer einmalig in den gemeinsamen Application-Support-Ordner. Dieser Ordner bleibt von Backups ausgeschlossen. Beim Öffnen lädt die App ein bereits eingerichtetes Modell lokal auf der CPU. Der gleichbleibende Pfad und die gleichbleibende Konfiguration erlauben Core ML, seine Optimierungen wiederzuverwenden. iOS kann diesen Cache bei Bedarf leeren. Lösche die App nicht vor einem Update.

## Diktieren

- Öffne ein Textfeld. Tippe hinten zweimal für Korrektur oder dreimal für eine Kurzfassung. WhisperLocal gibt iOS nach dem Anfordern der Live-Aktivität 300 ms Zeit. Bei einem Fehler versucht die App nach 450 ms den Start per Audio Queue. Eine bereits aktive Audiositzung bleibt dabei unverändert. Hat iOS deren Aktivierung abgelehnt, verwendet die App eine mit anderen Apps mischbare Sitzung im Messmodus. Da dieser zweite Versuch keine Bluetooth-Freisprechverbindung anfordert, kann das iPhone sein eingebautes Mikrofon verwenden. Erst nach zwei Fehlversuchen fragt der Kurzbefehl, ob du zum Diktieren zu WhisperLocal wechseln möchtest. Brich ab, um in der aktuellen App zu bleiben. Sprich, sobald der Timer läuft. Du kannst dann wieder zur Ziel-App wechseln. Die Geste legt den Modus für diese Aufnahme fest. Für Aufnahmen in der App kannst du auch **Wörtlich** auswählen.
- Die kompakte Dynamic Island zeigt die letzten Wörter von links nach rechts auf beiden Seiten der Kamera. Die neuesten Wörter sind türkis hervorgehoben. Halte die Insel für eine längere Vorschau mit Aufnahmezeit gedrückt. Bei fest eingestellter Sprache nutzt die Vorschau ein bereits installiertes lokales Apple-Sprachmodell, sofern vorhanden. Andernfalls verwendet sie Whisper. Solange noch kein Wort vorliegt, siehst du die Aufnahmezeit und ein Wellensymbol. Tippe auf **Stopp** oder **Verwerfen**. Du kannst auch erneut die Geste verwenden. Sobald das Mikrofon stoppt, wechselt die Anzeige zu **Text**. Die Analyse der letzten Vorschau kann dann noch laufen. Ein erneuter Kurzbefehl während der Verarbeitung startet keine neue Aufnahme. Nach 20 Sekunden ohne Sprache, sechs Sekunden Sprechpause oder fünf Minuten Gesamtdauer endet die Aufnahme automatisch.
- Whisper verarbeitet zum Schluss das ganze Diktat. Erst dann erfolgt die optionale Textbearbeitung. Wenn Apple Intelligence fehlt, zu lange braucht oder die Anredeprüfung anschlägt, bleibt das Original erhalten. Mit **Original** lässt sich eine Bearbeitung zurücknehmen.
- **Grün mit Haken** bedeutet, dass iOS eine Änderung der Zwischenablage bestätigt hat. Du kannst den Text 60 Sekunden lang einsetzen. Falls die Apple-Tastatur keinen Vorschlag zeigt, tippe in Notizen auf den Cursor und dann auf **Einsetzen**.
- **Kopieren** bedeutet, dass noch keine Bestätigung vorliegt. Halte die Dynamic Island gedrückt und tippe auf **Text kopieren**. Damit fordert die App die Kopie erneut im Hintergrund an. Bei einer erneuten Blockade erscheint **In der App kopieren**. Ein kurzer Tipp auf die kompakte Kopiertaste öffnet direkt WhisperLocal und kopiert dort. Der Countdown gilt für den aktuell verfügbaren Text. Die WhisperLocal-Tastatur bietet unabhängig von der Zwischenablage **Einfügen** an.

### Automatisch zur vorherigen App zurückkehren

Falls iOS einen Wechsel erzwingt, kannst du im persönlichen Kurzbefehl vor die Diktataktion **Aktuelle App abrufen** und dahinter **App öffnen** setzen. Wähle als Ziel der letzten Aktion die App aus dem ersten Schritt. Dabei kann WhisperLocal kurz sichtbar werden. Ob der Cursor im Textfeld bleibt, hängt von der Ziel-App ab.

### Optionale Tastatur

Aktiviere die Erweiterung über die Einrichtung in der App oder über **Einstellungen › Allgemein › Tastatur › Tastaturen › Tastatur hinzufügen › WhisperLocal**. Sie benötigt keinen Vollzugriff. Wechsle im Textfeld mit der Globustaste zu WhisperLocal. Tippe auf **Diktieren**, um WhisperLocal zu öffnen und das Diktat zu starten. Fehlt bei der ersten Verwendung der lokale Schlüssel, fragt die App vor der Aufnahme einmal nach. Die Tastatur selbst nimmt kein Audio auf. Kehre zum Textfeld zurück. Die Stopptaste der Tastatur öffnet die App ebenfalls. Um im Feld zu bleiben, stoppe per Dynamic Island oder Geste. Du siehst eine vorläufige Vorschau der letzten Wörter. **Nach Stopp einfügen** merkt das aktuelle Feld vor. Ein Feld- oder Auswahlwechsel hebt die Vormerkung auf. Alternativ tippst du beim fertigen Text auf **Einfügen**. Einzelne Apps oder Felder können eigene Tastaturen sperren.

## Datenschutz

- Nur die letzten zwei Diktatversuche bleiben lokal als technische Diagnose erhalten. Jeder Eintrag enthält eine zufällige Aufnahme-ID, Startweg, Status, gegebenenfalls Audioprofil und Fehlercode, Stoppgrund, Vorschauquelle, Verarbeitungszeiten und Tastaturübergabe. Für jeden Kopierweg (automatisch, Dynamic Island, App-Link, manuelle Kopie oder Original) zählt die letzte Bestätigung der Zwischenablage einschließlich App-Zustand. So überschreibt manuelles Kopieren keinen vorherigen Hintergrundversuch. Die Bestätigung belegt kein Einfügen in der Ziel-App. Die Diagnose enthält weder Text, Audio, Zeitstempel noch den Namen der Ziel-App.
- Unabhängig davon speichert die App das letzte Kurzbefehlssignal und für den Modellstart den letzten lokalen Pfad, Pfadvergleich, Ladeschritt und Dauer.
- Die App hält Audio nur im Arbeitsspeicher. Sie führt keinen Diktatverlauf und verwendet weder Cloud-KI noch Anmeldungen, Telemetrie oder externe Update-Dienste.
- Die Tastatur liest den aktuellen Übergabestand und einen lokalen Schlüssel für Start und Stopp. Die App akzeptiert automatische Aufnahmestarts nur über authentifizierte Tastaturlinks für maximal zehn Sekunden und wechselt den Schlüssel nach jeder Annahme. Zum Einfügen nutzt sie den Textkontext für Leerzeichen. Sie schreibt keine Tastenanschläge in den gemeinsamen Speicher.
- Die App überschreibt eine einzelne, mit iOS-Dateischutz versehene Cache-Datei für Vorschau und Ergebnis. Die Tastatur verwirft Einträge nach 60 Sekunden. Wenn iOS die Haupt-App anhält, wird die Datei gegebenenfalls erst beim nächsten Aktivieren gelöscht. **Löschen** entfernt das Ergebnis in der App und der gemeinsamen Ablage.
- Die erweiterte Dynamic Island zeigt während der Aufnahme je nach verfügbarem Platz bis zu 84 Zeichen der Vorschau. Die Sperrbildschirmansicht enthält keinen Diktattext.
- Ein fertiges Diktat ersetzt den bisherigen Inhalt der Zwischenablage. Die Kopie ist auf dieses Gerät beschränkt und läuft nach 60 Sekunden ab. Andere Apps können sie beim Einsetzen erhalten. **Löschen** in der App entfernt die separate Kopie in der Zwischenablage nicht. Abgebrochene und leere Diktate werden nicht kopiert.

## Prüfen

Mit Xcode 27.2 im Simulator getestet. Für Mikrofonrouting, Wechsel zwischen realen Apps, Live-Aktivitäten, Laufzeit im Hintergrund und Apple Intelligence ist ein Test auf einem iPhone erforderlich.

```sh
xcodebuild -scheme WhisperLocal -destination 'platform=iOS Simulator,name=iPhone 17' -parallel-testing-enabled NO test
xcodebuild -scheme WhisperLocal -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

Der optionale Sprachtest benötigt im Simulator das lokal geladene Modell und eine Datei `Documents/fixture.wav` mit dem Satz „Kannst du mir morgen bitte die Unterlagen schicken?“ als Mono-PCM mit 16 kHz. Ohne diese lokalen Testdaten überspringt XCTest den Sprachtest.

## Lizenz

Die ursprünglichen MIT-Hinweise bleiben in [LICENSE](LICENSE) und [LICENSE-WhisperLocal](LICENSE-WhisperLocal) enthalten. Die App integriert [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift/tree/1.1.1) über Swift Package Manager. Modellgewichte sind nicht Teil des Git-Repositorys.
