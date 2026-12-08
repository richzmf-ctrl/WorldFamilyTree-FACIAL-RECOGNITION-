# ZMF EARTHWATCH AI — V0.3.0 "Family Intelligence: The Virtual iPhone Update"

A free, open-source (MIT) native **SwiftUI iOS app for iPhone 16 Pro** that runs a virtual "EARTHWATCH OS" dedicated to family intelligence, genealogy, facial memory, Earth observation and family safety. All AI runs **on the device**; all personal data is stored in an **encrypted local database**.

> **No Mac required.** The IPA is compiled, tested and packaged by GitHub Actions on macOS runners. Download the `EarthwatchOS-ipa` artifact and sign it with **Signulous**. See [docs/BUILD.md](docs/BUILD.md).

## The nine built-in apps

| App | What it does |
|---|---|
| **GPS** | 2D/3D satellite & hybrid maps with a red/blue web HUD; last *voluntary* check-ins with verification timestamps; authorized cameras; USGS/NASA/NWS hazards; historical places of deceased relatives; 5-minute countdown; six clearly distinct statuses; fictional simulation mode. |
| **J.A.R.V.I.S.** | On-device voice + text assistant and autonomous 11-step genealogy research workflow (WikiTree, Internet Archive, Library of Congress APIs; FamilySearch/Find a Grave opened in browser), evidence scoring, conflict checks, citations, owner review queue. |
| **Face Memory** | Take/import photos & videos, on-device face detection, manual assignment, consent-gated enrollment, 1:1 verification, albums, export, deletion. |
| **Live Cameras** | Browser/map/multi-view for authorized feeds (HLS, JPEG snapshot, MJPEG), auto-reconnect, diagnostics, anonymous motion detection, automatic face pixelation. |
| **Satellites** | NASA GIBS (Worldview) layers by date with real resolution, fires, night lights, cloud-top; NOAA GOES full-disk images with server timestamps; NASA EONET events; globe view. |
| **WorldTreeDNA** | GEDCOM 5.5.1 import/export, pedigree chart, biological/adoptive/step links, relationship calculator, common ancestors, duplicates & merge, conflict detection, DNA evidence (Shared cM ranges), sources, timeline, famous & royal research leads. |
| **Family Files** | A per-person archive: biography, relationships, photos/videos, documents, records, notes, citations, historical locations, check-ins, memorial timelines for deceased relatives. |
| **Safety Center** | Record/request voluntary check-ins, face-verified private check-in station, emergency info, hazard proximity, consent ledger, honest refresh log. |
| **Settings** | Face ID lock, wallpapers, dock, local Core ML model install, verification thresholds, observatory, deletion controls, licenses, implementation status. |

The OS shell provides a lock screen with Face ID, animated wallpapers, home grid, an *Observatory* folder, widgets, a four-app dock, search, Notification Center (pull down top-left), Control Center (pull down top-right), an app switcher (long swipe up on the home bar) and animated transitions.

## Architecture
```
EarthwatchCore (Swift package, unit-tested)          EarthwatchOS (SwiftUI app)
 ├─ GENEALOGY ENGINE      FamilyTree, GEDCOM,          ├─ OS/        lock, home, dock, widgets, overlays
 │                        RelationshipCalculator       ├─ Apps/      the nine apps
 ├─ RESEARCH VERIFICATION EvidenceScorer, Planner,      └─ Services/
 │                        ProposalApplier                  ├─ AppModel        encrypted store glue
 ├─ FAMILY SAFETY ENGINE  statuses, consent ledger         ├─ Observatory     5-min refresh, BGTask
 ├─ FACE MEMORY ENGINE    templates, 1:1 verifier          ├─ FaceEngine      Vision / Core ML
 ├─ EARTH OBSERVATION     USGS/EONET/NWS/GIBS/GOES         ├─ CameraEngine    HLS/MJPEG/snapshot
 ├─ CAMERA ENGINE         motion, backoff, validation      ├─ ResearchService JARVIS workflow
 ├─ JARVIS CORE           intent parser                    └─ JarvisService   speech in/out
 ├─ DOCUMENT/ARCHIVE      timelines, archives
 └─ Store                 SQLite + AES-GCM
```

## Documentation
* [Build & install (no Mac)](docs/BUILD.md)
* [Implementation status report](docs/IMPLEMENTATION_STATUS.md)
* [Privacy & safety design](docs/PRIVACY.md)
* [Observatory & iOS background limits](docs/OBSERVATORY.md)
* [Face model evaluation & installing Core ML models](docs/FACE_MODELS.md)

## License
MIT — see [LICENSE](LICENSE).

### Find how you're related (tree connection)
Ask JARVIS *"How am I related to Jane Doe?"* or open **J.A.R.V.I.S. ▸ Connect**. Enter what your relative shared with you: their parents and grandparents, or a DNA match. JARVIS then researches the deceased ancestors on both sides bit by bit in public WikiTree records until the two trees meet at a common ancestor. It shows you the relationship, both paths and every source before you approve the merge. See `docs/PRIVACY.md`.
