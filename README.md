# Maturitor – příprava na maturitu s AI

Aplikace pro **Android a Windows** (Flutter). Učí jen z tvých zdrojů (PDF, fotky poznámek, text), tvoří otázky přes Google Gemini, hlídá denní plán do data maturity a obtížnost se přizpůsobuje tvým výsledkům.

## Co umí
- **Předměty**: Čeština, Angličtina, IoT, ESO a další, které si přidáš.
- **Zdroje**: import PDF a obrázků, které AI přepíše na text, `.txt` a `.md` soubory, nebo vložený text. AI ze zdrojů vytáhne maturitní témata.
- **Vstupní test**: 8 otázek od lehkých po těžké určí počáteční obtížnost 1–10. Ručně jde upravit v detailu předmětu. Pak se mění automaticky (cílem je zhruba 70% úspěšnost). Lze ji i zamknout.
- **Procvičování**: otázky s výběrem, otevřené otázky s hodnocením a zpětnou vazbou od AI, a kartičky. U každé otázky je citace ze zdroje.
- **Tutor**: odpovídá jen ze zdrojů. Po zapnutí *Hledat i mimo zdroje* použije Google vyhledávání a takové odpovědi označí 🌐.
- **Plán**: denně X minut na každý předmět (výchozí 10). Témata se střídají podle priority: nejdřív neprobraná, pak nejslabší. Poslední týden před maturitou je opakování nejslabších témat.
- **Připomínky**: denní notifikace v nastavený čas a večerní popohnání ve 20:30, pokud ještě nemáš splněno.
- **Historie**: kalendář splněných, částečných a vynechaných dnů, série 🔥, minuty, skóre, statistiky po předmětech a tématech.
- **Synchronizace** Windows ↔ Android přes tvůj bezplatný Supabase.

## Co potřebuješ
1. **Gemini API klíč** (zdarma): https://aistudio.google.com/apikey. Vlož ho v aplikaci do *Nastavení → AI*. Při zapnuté synchronizaci se přenese i na druhé zařízení.
2. **Supabase**, jen pro synchronizaci: návod je přímo v aplikaci v *Nastavení → Synchronizace → Jak to nastavit*.
   - Na https://supabase.com založ projekt Free.
   - V SQL Editoru spusť SQL z aplikace (tlačítko *Kopírovat SQL*).
   - V *Authentication → Sign In / Providers → Email* vypni *Confirm email*.
   - Z *Project Settings → API* zkopíruj Project URL a anon (publishable) key.
   - V aplikaci vyplň URL, klíč, e-mail a heslo a dej *Vytvořit účet*. Na druhém zařízení zadej stejné údaje a dej *Přihlásit*.

## Instalace
### Nejjednodušší: sestavení na GitHubu (Android i Windows)
1. Nahraj tuto složku do nového soukromého repozitáře na GitHubu, například `gh repo create maturitor --private --source . --push`.
2. Na GitHubu otevři **Actions → Sestavení (Android + Windows)**. Po zhruba 10 minutách stáhni artefakty:
   - **Maturitor-Android**: soubor `app-release.apk` zkopíruj do telefonu a nainstaluj. Povol instalaci z neznámých zdrojů.
   - **Maturitor-Windows**: rozbal a spusť `maturitor.exe`.

### Windows: sestavení na vlastním PC
1. Nainstaluj Flutter: https://docs.flutter.dev/get-started/install/windows/desktop.
2. Nainstaluj Visual Studio 2022 s úlohou *Desktop development with C++*.
3. Spusť v PowerShellu: `./postav_windows.ps1`. Výsledek je ve složce `build\windows\x64\runner\Release\maturitor.exe`.

### Android: sestavení na vlastním PC
S nainstalovaným Flutterem a Android Studiem (SDK) spusť `flutter build apk --release`. APK je ve složce `build/app/outputs/flutter-apk/`.

## Struktura kódu
- `lib/models.dart`: datové třídy (předmět, zdroj, téma, lekce, nastavení)
- `lib/store.dart`: lokální úložiště (JSON) a slučování dat při synchronizaci
- `lib/sync.dart`: Supabase REST (přihlášení, stažení, nahrání)
- `lib/gemini.dart`: Gemini API (témata, otázky, hodnocení, tutor, převod PDF a obrázků na text)
- `lib/planner.dart`: plán, série, stav dnů, adaptivní obtížnost
- `lib/notifications.dart`: připomínky
- `lib/screens/`: obrazovky
