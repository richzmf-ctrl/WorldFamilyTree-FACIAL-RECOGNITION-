# Implementation status report — V0.3.0

Legend: ✅ implemented & built in CI · 🧪 covered by automated tests · ⚠️ partial / limited · ❌ not implemented (with reason)

## Delivery
| Deliverable | Status |
|---|---|
| Complete SwiftUI source code | ✅ `App/`, `Core/` |
| Functional Xcode project | ✅ generated from `project.yml` by XcodeGen in CI (no `.xcodeproj` is committed) |
| Nine working internal apps | ✅ |
| Local AI integration | ✅ Vision detection, Vision feature-print / installable Core ML embeddings, on-device speech, local intent engine |
| Encrypted persistent database | ✅ 🧪 SQLite + AES-256-GCM, Keychain key |
| GEDCOM importer & exporter | ✅ 🧪 5.5.1 incl. PEDI/adoption, CONT/CONC, MAP coordinates, sources, living privatization |
| Face Memory manager | ✅ |
| JARVIS research assistant | ✅ |
| Earth observation dashboard | ✅ |
| Five-minute foreground refresh engine | ✅ 🧪 |
| Open-source license | ✅ MIT |
| Build documentation | ✅ `docs/BUILD.md` |
| Automated tests | ✅ Core package tests (`swift test`) + app tests on the iOS simulator, both run in CI |
| IPA | ✅ unsigned IPA artifact from GitHub Actions (sign with Signulous) |

## Previous versions
The repository contained no V0.1.0 / V0.2.0 source code (only a README), so there was nothing to migrate. All features described for 0.3.0 are implemented from scratch here.

## Feature matrix
| Area | Feature | Status | Notes |
|---|---|---|---|
| OS | Home screen, folders, dock (4), widgets, search | ✅ | Search covers apps, people, and hands free text to JARVIS |
| OS | Lock screen + Face ID owner auth | ✅ | Falls back to device passcode; on devices with no passcode the vault is still encrypted |
| OS | Notification center, control center, app switcher | ✅ | Pull down top-left / top-right; long swipe up on the virtual home bar |
| OS | Animated wallpapers & transitions | ✅ | Web Grid, Starfield, Aurora; reduce-motion option |
| GPS | 2D/3D maps & satellite overlays | ✅ | MapKit realistic elevation + imagery/hybrid |
| GPS | Check-ins with verification timestamps, 6 statuses | ✅ 🧪 | Status logic in `SafetyStatusPolicy` |
| GPS | Weather & hazards, cameras, historical places | ✅ | USGS, NASA EONET (mapped); NWS alerts (listed, US only) |
| GPS | 300 s refresh & countdown | ✅ 🧪 | |
| GPS | Fictional simulation | ✅ 🧪 | Deterministic synthetic agents, permanent disclaimer |
| JARVIS | Voice assistant | ✅ | On-device recognition only; British voice synthesis |
| JARVIS | 11-step autonomous research | ✅ 🧪 | Steps visible live; living people never searched online |
| JARVIS | Online sources | ⚠️ | WikiTree, Internet Archive, LoC via APIs. FamilySearch, Find a Grave, NARA, UK TNA, Ancestry open in browser (no public API / ToS) |
| JARVIS | General conversational LLM | ❌ | Not bundled: a capable on-device LLM is several GB. JARVIS uses a deterministic intent engine. A future version can add an installable Core ML LLM |
| Face Memory | Capture/import photos & videos, detect, crop, assign, albums, export, delete | ✅ | Video: up to 8 frames sampled for faces |
| Face Memory | Profile fields incl. verification history & permissions | ✅ | |
| Face Memory | 1:1 verification at private stations | ✅ 🧪 | Math & consent gating unit-tested; camera path needs a device |
| Face Memory | Dedicated face-recognition weights | ⚠️ | Default embedding is Apple Vision feature print (generic, lower accuracy). Install a converted OpenFace/dlib/ArcFace Core ML model for production accuracy — see `docs/FACE_MODELS.md` |
| Live Cameras | HLS/JPEG/MJPEG, reconnection, diagnostics, motion, redaction, multi-view, map, favorites | ✅ 🧪 | Motion & backoff unit-tested |
| Live Cameras | Global catalog of public feeds | ⚠️ | Not bundled (URLs could not be verified as authorized/live). Add feeds or import a JSON catalog (`samples/camera-catalog.example.json`). An Apple HLS test stream is included for diagnostics |
| Satellites | NASA GIBS/Worldview layers, dates, resolution, archive back to 2015 | ✅ 🧪 | Tile URL template tested |
| Satellites | NOAA GOES imagery with timestamps | ✅ | Server `Last-Modified` shown |
| Satellites | Storms/wildfires/hazards | ✅ 🧪 | EONET parser tested |
| WorldTreeDNA | GEDCOM, tree, branches, calculator, common ancestors, duplicates, conflicts, DNA, sources, timeline | ✅ 🧪 | |
| WorldTreeDNA | Famous/royal research in the 12 priority categories | ⚠️ | Produces ranked research *leads* and links to sourced public trees; never asserts a connection. No celebrity genealogy database is bundled |
| Family Files | All nine archive sections + memorial timeline | ✅ 🧪 | Timeline builder unit-tested |
| Safety Center | Voluntary check-ins, requests, station, consent, emergency info | ✅ 🧪 | |
| Observatory | Battery/thermal/offline policy, honest logs, local notifications | ✅ 🧪 | |
| Observatory | Guaranteed 5-min background execution | ❌ | Not possible on iOS; documented in `docs/OBSERVATORY.md` |
| Observatory | Private always-on server | ⚠️ | Documented design only; not included in the IPA |

## Verified vs. unverified
* **Latest CI result:** 44/44 core engine tests and 7/7 app tests on the iPhone simulator passed, zero compiler warnings, unsigned Release IPA archived (`EarthwatchOS-0.3.0-3-unsigned.ipa`, ~1.7 MB).
* **Verified automatically in CI:** compilation for iOS device and simulator, core engine tests, app tests (persistence round-trip, encryption at rest, consent revocation deleting templates, GEDCOM-driven JARVIS suggestions, Vision on a blank image, honest offline refresh logging).
* **Not verifiable in CI (needs a physical iPhone):** Face ID, camera capture, real-world face verification accuracy, speech recognition, background task scheduling frequency, live network feeds (CI runners do not exercise the app's network calls). Please test these on device after signing.

## Update: tree connection finder

| Feature | Status |
|---|---|
| `ConnectionSearch` (Core): climbs both lines one generation at a time, relative's side first, until they meet at a common ancestor | Done – unit tested with a mock source |
| WikiTree source (`searchPerson` + `getRelatives`), skipping living and private profiles | Done – parser tested; live calls depend on WikiTree availability |
| Safeguards: no online search of living people, ambiguity guard, conflict guard, deduplication of meeting ancestors (same key, or score ≥ 93% with birth years within 2) | Done – tested |
| JARVIS: "How am I related to Jane Doe?", "connect our trees with …" | Done |
| JARVIS ▸ Connect tab: entry form for what the relative shared, starting from a DNA match, live log, questions to ask, continue research, both paths, evidence chain, DNA consistency check, approve or discard | Done – not tested on a device |
| Other record sources (FamilySearch and similar, which need an OAuth login) | Not started – the `GenealogySource` protocol lets them be added later |

## Update: smarter search and evidence from your own browsing

| Feature | Status |
|---|---|
| WikiTree multi-strategy search: birth or death year ±2 (`dateSpread`), maiden and married surnames, nicknames (Bill↔William, Polly↔Mary …), birthplace, and an estimated birth window from relatives when no dates are known | Done – query building is unit tested; checked by hand against the live API (an exact-year search returned 0 results for a 1-year typo, `dateSpread=2` found the person) |
| Family confirmation: the top candidates' parents, children and spouses are compared with your tree, which separates people who share a common name | Done – tested |
| Near-miss candidates listed per stuck person with **This is them** | Done – tested |
| Research browser (WKWebView) with site search shortcuts, Paste link from Safari, and **"… is on this page"** | Done – not tested on a device |
| "It's on the website I was on" (JARVIS): reads the page you viewed last (schema.org JSON-LD, Find a Grave style labels and family lists, "son/daughter of … and …" prose, title years), scores how well it fits, and lets you edit and approve | Done – extractor tested on Find a Grave, WikiTree, JSON-LD and obituary samples. Real sites change their layout, so you always review what was read |
| Share extension (send a page from Safari straight into the app) | Not started – use Paste link for now |
