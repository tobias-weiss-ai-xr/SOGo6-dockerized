# Privacy Notice (Art. 13 GDPR) — Template

> **Status: TEMPLATE — NOT YET VALID / NOT SHIPPED.**
> This is a skeleton for the responsible university data-protection officer (DSB)
> to complete. German legal wording must replace all placeholders, and the final
> text has to be published on the service (imprint + privacy page) before the
> service can process personal data of end users at scale. See
> `docs/GDPR-COMPLIANCE.md` § 2 (G4) and § 7.

---

## Datenschutzerklärung für den SOGo6-Gruppenarbeitsplatz (Template)

**Verantwortliche Stelle**: [Universität / Organisation], [Anschrift], E-Mail [datenschutz@…]

**Aufsichtsbehörde**: Der Hessische Beauftragte für Datenschutz und Informationsfreiheit (HBDI), Gustav-Stresemann-Ring 1, 65189 Wiesbaden.

### 1. Verarbeitete Daten
- E-Mail-Kommunikation (Inhalt, Kopfzeilen, Anhänge) über den E-Mail-Server;
- Kalender-, Kontakt- und Aufgaben-Daten;
- Benutzerkennung, Anzeigename, E-Mail-Adresse und Gruppenzugehörigkeit aus dem Hochschulverzeichnis (LDAP);
- technische Daten zur Absicherung: IP-Adresse, Sitzungs- und API-Token-Hashes, Audit-Log-Einträge.

### 2. Zwecke und Rechtsgrundlagen (Art. 6 DSGVO)
- Organisation der Kommunikation und Zusammenarbeit: Art. 6 Abs. 1 lit. b (Vertrag) und lit. e (Aufgabe in öffentlichem Interesse / Hochschulgesetz);
- IT-Sicherheit (Protokolle, Ratenbegrenzung, Sicherheitskopien): Art. 6 Abs. 1 lit. f bzw. Art. 32 DSGVO;
- optionaler KI-Assistent (Zusammenfassungen, Suchvorschläge): [NUR mit Einwilligung Art. 6 Abs. 1 lit. a — lokal verarbeitet, keine Weitergabe].

### 3. Empfänger
- Hosting und Betrieb durch das Hochschulrechenzentrum (AV-Vertrag, Art. 28 DSGVO);
- [Ausgehende E-Mail über Smarthost: Name/Anschrift des Betreibers + AV-Vertrag]  ← **ist noch nachzutragen (G3)**
- Keine Weitergabe an Drittländer.

### 4. Speicherdauer
- E-Mail-Konten: bis zur Löschung des Accounts;
- Sitzungen/Tokens: TTL-gebunden (Stunden/Tage);
- Audit-Log: `SOGO_AUDIT_RETENTION_DAYS` (Standard 365 Tage);
- Sicherungskopien: [retention_days] Tage, **verschlüsselt** (AES-256-GCM, Schlüssel lokal).

### 5. Ihre Rechte
Auskunft (Art. 15), Berichtigung (Art. 16), Löschung (Art. 17), Einschränkung (Art. 18), Datenübertragbarkeit (Art. 20), Widerspruch (Art. 21), Beschwerde bei der Aufsichtsbehörde (Art. 77).

### 6. Sicherheit (Art. 32 DSGVO)
TLS-Verschlüsselung in der Übertragung, verschlüsselte Sicherungskopien, gehashte/verschlüsselte Zugangsdaten, manipulationssichere Audit-Log-Kette, Ratenbegrenzung, [Host-Disk-Verschlüsselung ausstehend — G1].

### 7. Stand
[Datum / Version]
